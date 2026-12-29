import Combine
import CoreBluetooth
import Foundation
import IrohaCore

/// 専用デバイスを使うか（設定 > 入力 > 専用デバイス。既定OFF・同期しない（ペアリングは Mac ごと）。2026-12-18）。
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
/// 命令することはない。受けた音声は `VoiceInput`（「こえ」モード）と `IrohaVirtualMic`（ほかのアプリ）に渡すだけで、保存しない。
///
/// - 設定（`IrohaDeviceSettings.isEnabled`）が OFF の間は Bluetooth に触れない
/// - **Bluetooth の許可のダイアログを入力の途中で出さない**（`CBCentralManager` を作った時点で出る）。許可がまだなら
///   ここでは何もせず、設定画面から `requestAccess()` を呼んだときにだけ求める
/// - キーボード（HID）としての接続は macOS が持っている。そこへ独自のサービスの UUID で相乗りする（HID のサービスは
///   アプリからは見えない）。機器がつながるのを知らせる仕組みは無いので、つながるまで 5 秒ごとに確かめる
///
/// 電池残量は、独自のサービスではなく Bluetooth の標準の電池のサービス（0x180F）から読み、入力メニューに出す
/// （2026-12-25）。機器は使っている間 60 秒ごとに測り、変わったら知らせてくる（浅い眠りの間は測らないので、値は眠る前のもの）。
///
/// Enter のキーを押したまま本体を動かしたときのスクロールも、音声と同じ通知で届く（2026-12-27、`IrohaDeviceScroller`）。
/// こちらがスクロールを出せるかを機器に知らせておき（命令 9）、出せなければ機器が HID のマウスとして回す。
///
/// 2 つのキーを同時に押したときと、両方を離したときも通知が届く（2026-12-29）。ポインタを画面の中央に移す（`IrohaDevicePointer`）。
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
    /// つながっている機器の電池残量（%）。読めるまで・電池のサービスが無ければ nil
    private(set) var batteryLevel: Int?

    private static let service = CBUUID(string: "75da91a4-213d-4781-9f0f-cc533e64952b")
    private static let audio = CBUUID(string: "75da91a4-213d-4781-9f0f-cc533e64952c")
    private static let control = CBUUID(string: "75da91a4-213d-4781-9f0f-cc533e64952d")
    private static let info = CBUUID(string: "75da91a4-213d-4781-9f0f-cc533e64952f")
    private static let batteryService = CBUUID(string: "180F")
    private static let battery = CBUUID(string: "2A19")
    private static let searchInterval = 5.0
    /// 発話の途中でこれだけ音声が届かなければ、そこで終わったとみなす
    private static let silenceTimeout = 1.0

    private var central: CBCentralManager?
    private var device: CBPeripheral?
    /// 機器の情報から読んだ種類（読めるまでは nil）
    private var kind: IrohaDeviceKind?
    private var stream = IrohaDeviceAudioStream()
    private var control: CBCharacteristic?
    /// 機器がスクロールの命令を受けられるか（機器の情報の protocol が 2 以上）
    private var acceptsScroll = false
    private let scroller = IrohaDeviceScroller()
    private var sentScrollHost: UInt8?
    private var searchTimer: Timer?
    private var silenceTimer: Timer?

    private override init() {
        super.init()
        scroller.onGliding = { [weak self] in self?.sendScrollHost(gliding: $0) }
    }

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

    /// 入力メニューに出す電池残量（「iroha mic の電池残量: 67%」）。つながっていない・まだ読めていなければ nil
    var batteryMenuText: String? {
        guard let connectedName, let batteryLevel else { return nil }
        return "\(connectedName) の電池残量: \(batteryLevel)%"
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
        forgetScroll()
        stopSearching()
        if let device { central?.cancelPeripheralConnection(device) }
        device = nil
        kind = nil
        batteryLevel = nil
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
        forgetScroll()
        device = nil
        kind = nil
        batteryLevel = nil
        guard central?.state == .poweredOn else { return }
        setState(.searching)
        // すぐに探すと、使えない機器につなぎ続けることがあるので、次の回まで待つ
        scheduleSearch()
    }

    // MARK: スクロール

    /// スクロールを出せるか（0 = 出せない、1 = 出せる、2 = 慣性が続いている）を機器に知らせる。
    /// 続いている間に機器のキーを押すと、機器は Enter を送らずに、止める通知を送ってくる
    private func sendScrollHost(gliding: Bool = false) {
        guard acceptsScroll, let device, let control, isConnected else { return }
        let host: UInt8 = !IrohaDeviceScroller.isAvailable ? 0 : gliding ? 2 : 1
        guard host != sentScrollHost else { return }
        sentScrollHost = host
        device.writeValue(Data([9, host]), for: control, type: .withResponse)
    }

    private func forgetScroll() {
        scroller.cancel()
        control = nil
        acceptsScroll = false
        sentScrollHost = nil
    }

    // MARK: 音声

    private func receive(_ data: Data) {
        if let packet = IrohaDeviceScrollPacket(data) { return scroller.receive(packet) }
        if IrohaDeviceCenterPacket(data) != nil { return IrohaDevicePointer.moveToCenter() }
        guard let packet = IrohaDeviceAudioPacket(data) else { return }
        for event in stream.receive(packet) { deliver(event) }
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
        if let event = stream.abandon() { deliver(event) }
    }

    /// 仮想マイク（ほかのアプリ）と「こえ」モードの両方に渡す。どちらで使うかは受けた側が決める
    private func deliver(_ event: IrohaDeviceAudioStream.Event) {
        IrohaVirtualMic.shared.deviceEvent(event)
        VoiceInput.shared.deviceEvent(event)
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
            forgetScroll()
            stopSearching()
            device = nil
            batteryLevel = nil
            setState(.bluetoothOff)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.service, Self.batteryService])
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
        // 電池残量は表示に使うだけなので、無くても・読めなくても接続は続ける
        if let battery = peripheral.services?.first(where: { $0.uuid == Self.batteryService }) {
            peripheral.discoverCharacteristics([Self.battery], for: battery)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let found = service.characteristics ?? []
        if service.uuid == Self.batteryService {
            if let battery = found.first(where: { $0.uuid == Self.battery }) {
                peripheral.readValue(for: battery)
                peripheral.setNotifyValue(true, for: battery)
            }
            return
        }
        guard let audio = found.first(where: { $0.uuid == Self.audio }),
              let control = found.first(where: { $0.uuid == Self.control }) else { return giveUp() }
        stream = IrohaDeviceAudioStream()
        kind = nil
        self.control = control
        acceptsScroll = false
        sentScrollHost = nil
        // 機器の種類（無ければ古いファームウェア。音声はそのまま使う）
        if let info = found.first(where: { $0.uuid == Self.info }) { peripheral.readValue(for: info) }
        peripheral.setNotifyValue(true, for: audio)
        // 「停止」の命令。書き込んだ相手を、機器が音声の送り先として覚える
        peripheral.writeValue(Data([0]), for: control, type: .withResponse)
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?
    ) {
        guard characteristic.uuid == Self.audio else { return }
        guard error == nil, characteristic.isNotifying else { return giveUp() }
        setState(.connected(kind))
        sendScrollHost()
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
            acceptsScroll = (IrohaDeviceKind.protocolVersion(deviceInfo: data) ?? 0) >= 2
            if isConnected { setState(.connected(kind)) }
            sendScrollHost()
        case Self.battery:
            batteryLevel = data.first.map { min(Int($0), 100) }
            // アクセシビリティの許可があとから変わったときのために、ときどき確かめる（変わったときだけ書き込む）
            if sentScrollHost != 2 { sendScrollHost() }
        default:
            break
        }
    }

    /// このアプリの接続だけを外す（キーボード（HID）としての接続は macOS が持ち続ける）。外れた知らせで `lost` に進む
    private func giveUp() {
        if let device { central?.cancelPeripheralConnection(device) }
    }
}
