import Combine
import CoreBluetooth
import Foundation
import IrohaCore

/// 専用デバイスを使うか（設定 > 入力 > 専用デバイス。開発者モードの節・既定OFF・同期しない（ペアリングは Mac ごと）。2026-12-18）。
/// 接続はこの設定だけで決まる。届いた声を文字にするのは「こえ」モード（`VoiceInputSettings.isEnabled`）が ON のときだけ
enum IrohaDeviceSettings {
    static let enabledKey = "irohaDeviceEnabled"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }
}

/// いろはの専用デバイス（試作の iroha mic・iroha key）のマイクを Bluetooth で受ける（2026-12-18）。
/// 2 つは同じファームウェアで、通知の並びも同じ。どちらかは機器の情報（…952f）で見分けて表示に使うだけで、扱いは変えない。
/// 同時に使うことは考えていない（つながっている最初の 1 台だけを使う）。
///
/// 機器は、声のキーを押している間だけ録音し、20ms ごとに通知で送ってくる。録音の開始・停止をこちらから
/// 命令することはない。受けた音声は `VoiceInput` に渡すだけで、保存しない。
///
/// - 設定（`IrohaDeviceSettings.isEnabled`）が OFF の間は Bluetooth に触れない
/// - **Bluetooth の許可のダイアログを入力の途中で出さない**（`CBCentralManager` を作った時点で出る）。許可がまだなら
///   ここでは何もせず、設定画面から `requestAccess()` を呼んだときにだけ求める
/// - キーボード（HID）としての接続は macOS が持っている。そこへ独自のサービスの UUID で相乗りする（HID のサービスは
///   アプリからは見えない）。機器がつながるのを知らせる仕組みは無いので、つながるまで 5 秒ごとに確かめる
///
/// 通知も状態の変化もメインスレッドで受ける（1 秒に 50 通知、1 通知 172 バイト）
final class IrohaDevice: NSObject, ObservableObject {
    static let shared = IrohaDevice()

    enum State: Equatable {
        case off
        case notAuthorized
        case bluetoothOff
        case searching
        /// つながっている。種類が分からない（機器の情報が無い古いファームウェア）なら nil
        case connected(IrohaDeviceKind?)
    }

    @Published private(set) var state = State.off

    private static let service = CBUUID(string: "75da91a4-213d-4781-9f0f-cc533e64952b")
    private static let audio = CBUUID(string: "75da91a4-213d-4781-9f0f-cc533e64952c")
    private static let control = CBUUID(string: "75da91a4-213d-4781-9f0f-cc533e64952d")
    private static let info = CBUUID(string: "75da91a4-213d-4781-9f0f-cc533e64952f")
    private static let searchInterval = 5.0
    /// 発話の途中でこれだけ音声が届かなければ、そこで終わったとみなす
    private static let silenceTimeout = 1.0

    private var central: CBCentralManager?
    private var device: CBPeripheral?
    /// 機器の情報から読んだ種類（読めるまでは nil）
    private var kind: IrohaDeviceKind?
    private var stream = IrohaDeviceAudioStream()
    private var searchTimer: Timer?
    private var silenceTimer: Timer?

    private override init() { super.init() }

    static var isAuthorized: Bool { CBManager.authorization == .allowedAlways }

    var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    /// つながっている機器の名前（種類が分からなければ「専用デバイス」）
    var connectedName: String? {
        guard case .connected(let kind) = state else { return nil }
        return kind?.name ?? "専用デバイス"
    }

    /// 設定に合わせて始める・止める（起動時と、設定が変わるたび）
    func sync() {
        guard IrohaDeviceSettings.isEnabled else {
            stop()
            return
        }
        guard central == nil else { return }
        guard Self.isAuthorized else {
            setState(.notAuthorized)
            return
        }
        start()
    }

    /// 許可を求めてつなぐ（設定画面から呼ぶ）。前に断られていればダイアログは出ない
    func requestAccess() {
        guard IrohaDeviceSettings.isEnabled, central == nil else { return }
        start()
    }

    private func start() {
        setState(.searching)
        central = CBCentralManager(
            delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    private func stop() {
        guard central != nil || state != .off else { return }
        endUtterance()
        stopSearching()
        if let device { central?.cancelPeripheralConnection(device) }
        device = nil
        central?.delegate = nil
        central = nil
        setState(.off)
    }

    private func setState(_ new: State) {
        if state != new { state = new }
    }

    // MARK: 探す

    private func startSearching() {
        setState(.searching)
        search()
        if device == nil { scheduleSearch() }
    }

    private func scheduleSearch() {
        guard searchTimer == nil else { return }
        let timer = Timer(timeInterval: Self.searchInterval, repeats: true) { [weak self] _ in self?.search() }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        searchTimer = timer
    }

    private func stopSearching() {
        searchTimer?.invalidate()
        searchTimer = nil
    }

    private func search() {
        guard let central, central.state == .poweredOn, device == nil,
              let found = central.retrieveConnectedPeripherals(withServices: [Self.service]).first else { return }
        stopSearching()
        device = found
        found.delegate = self
        central.connect(found)
    }

    /// つながらなかった・切れた・サービスが使えなかった。しばらくしてから探し直す
    private func lost() {
        endUtterance()
        device = nil
        kind = nil
        guard central?.state == .poweredOn else { return }
        setState(.searching)
        // すぐに探すと、使えない機器につなぎ続けることがあるので、次の回まで待つ
        scheduleSearch()
    }

    // MARK: 音声

    private func receive(_ data: Data) {
        guard let packet = IrohaDeviceAudioPacket(data) else { return }
        for event in stream.receive(packet) { VoiceInput.shared.deviceEvent(event) }
        silenceTimer?.invalidate()
        silenceTimer = nil
        guard stream.isReceiving else { return }
        let timer = Timer(timeInterval: Self.silenceTimeout, repeats: false) { [weak self] _ in self?.endUtterance() }
        RunLoop.main.add(timer, forMode: .common)
        silenceTimer = timer
    }

    private func endUtterance() {
        silenceTimer?.invalidate()
        silenceTimer = nil
        if let event = stream.abandon() { VoiceInput.shared.deviceEvent(event) }
    }
}

extension IrohaDevice: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            startSearching()
        case .unauthorized:
            stopSearching()
            self.central = nil
            setState(.notAuthorized)
        default:
            endUtterance()
            stopSearching()
            device = nil
            setState(.bluetoothOff)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if peripheral === device { lost() }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if peripheral === device { lost() }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else { return giveUp() }
        peripheral.discoverCharacteristics([Self.audio, Self.control, Self.info], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let found = service.characteristics ?? []
        guard let audio = found.first(where: { $0.uuid == Self.audio }),
              let control = found.first(where: { $0.uuid == Self.control }) else { return giveUp() }
        stream = IrohaDeviceAudioStream()
        kind = nil
        // 機器の種類（無ければ古いファームウェア。音声はそのまま使う）
        if let info = found.first(where: { $0.uuid == Self.info }) { peripheral.readValue(for: info) }
        peripheral.setNotifyValue(true, for: audio)
        // 「停止」の命令。書き込んだ相手を、機器が音声の送り先として覚える
        peripheral.writeValue(Data([0]), for: control, type: .withResponse)
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?
    ) {
        guard error == nil, characteristic.isNotifying else { return giveUp() }
        setState(.connected(kind))
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if error != nil { giveUp() }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        switch characteristic.uuid {
        case Self.audio:
            receive(data)
        case Self.info:
            kind = IrohaDeviceKind(deviceInfo: data)
            if isConnected { setState(.connected(kind)) }
        default:
            break
        }
    }

    /// このアプリの接続だけを外す（キーボード（HID）としての接続は macOS が持ち続ける）。外れた知らせで `lost` に進む
    private func giveUp() {
        if let device { central?.cancelPeripheralConnection(device) }
    }
}
