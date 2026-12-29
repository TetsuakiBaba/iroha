import Combine
import CoreAudio
import Foundation
import IrohaCore

/// 専用デバイスの声を、いろは以外のアプリのマイクとしても使うか（設定 > 入力 > 専用デバイス。開発者モードの節・既定OFF・
/// 同期しない（仮想マイクは Mac ごとに入れる）。2026-12-28）
enum IrohaVirtualMicSettings {
    static let enabledKey = "irohaDeviceVirtualMic"

    static var isEnabled: Bool {
        IrohaDeviceSettings.isEnabled && UserDefaults.standard.bool(forKey: enabledKey)
    }
}

/// いろはの仮想マイク「iroha mic」（オーディオ用プラグイン `driver/IrohaMic`）へ、専用デバイスの声を流す（2026-12-28）。
///
/// プラグインは .app の Contents/Resources に入っていて、設定画面から /Library/Audio/Plug-Ins/HAL に入れる
/// （管理者のパスワードが要る）。入れると、ほかのアプリのマイクの一覧に「iroha mic」が出る。
///
/// - 声は 20ms 届くごとに、装置の独自のプロパティ 'iFed' に書き込む。誰も録音していなければプラグインが捨てる
/// - **どれかのアプリが「iroha mic」で録音している間は、「こえ」モードには声を入れない**（`isTaken` を `VoiceInput` が見る）。
///   同じ声が、会議の相手と入力中の文書の両方に入らないようにするため
/// - オーディオの仕組みへの問い合わせは、coreaudiod が動き直している間は返ってこないので、メインスレッドでは行わない
///   （いろはのメインスレッドが止まると、どのアプリでも入力できなくなる）
final class IrohaVirtualMic: ObservableObject {
    static let shared = IrohaVirtualMic()

    enum Installation: Equatable {
        case none
        case outdated
        case current
    }

    @Published private(set) var installation = Installation.none
    /// macOS のマイクの一覧に出ているか（入れた直後や、読み込みに失敗したときは偽）
    @Published private(set) var isAvailable = false
    /// どれかのアプリが録音しているか
    @Published private(set) var isInUse = false
    @Published private(set) var isChanging = false
    @Published private(set) var errorMessage: String?

    private static let bundleName = "IrohaMic.driver"
    private static let folder = "/Library/Audio/Plug-Ins/HAL"
    static let installedPath = "\(folder)/\(bundleName)"
    private static let deviceUID = "dev.iroha.device.mic"
    private static let feedSelector: AudioObjectPropertySelector = 0x6946_6564 // 'iFed'
    /// 届いた声を、読まれる位置よりどれだけ先に置くか（48kHz の標本。60ms）。Bluetooth の届く間隔の揺れを吸収する。
    /// 短いほど遅れが減り、音が途切れやすくなる
    private static let lead = 2880
    /// 小窓を出すまでの声の長さ（16kHz の標本。0.25 秒）。声のキーを素早く押すクリックでは出さない
    private static let noticeAfter = 4000

    /// オーディオの仕組みに触れるのはこの中だけ
    private let queue = DispatchQueue(label: "dev.iroha.virtual-mic", qos: .userInteractive)
    // ここから queue の中だけで使う
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var upsampler = IrohaMicUpsampler()
    // ここまで
    private var observing = false
    private var sending = false
    private var sentSamples = 0
    private var noticeShown = false

    private init() {}

    /// 専用デバイスの声を、いまほかのアプリが使っているか
    var isTaken: Bool { isInUse && IrohaVirtualMicSettings.isEnabled }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    /// 設定に合わせる（起動時と、設定が変わるたび。`VoiceInput.start` から）。OFF の間はオーディオの仕組みに触れない
    func sync() {
        guard IrohaVirtualMicSettings.isEnabled else {
            if sending { finishSending() }
            return
        }
        guard !observing else { return }
        observing = true
        refreshInstallation()
        queue.async { [self] in
            let changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.findDevice() }
            for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyServiceRestarted] {
                var address = Self.address(selector)
                AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, changed)
            }
            findDevice()
        }
    }

    // MARK: 装置を探す（queue の中）

    private func findDevice() {
        var address = Self.address(kAudioHardwarePropertyTranslateUIDToDevice)
        var uid = Self.deviceUID as CFString
        var found = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &uid) {
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &found)
        }
        if status != noErr { found = AudioObjectID(kAudioObjectUnknown) }
        if found != device {
            device = found
            if found != kAudioObjectUnknown {
                var running = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
                AudioObjectAddPropertyListenerBlock(found, &running, queue) { [weak self] _, _ in self?.readInUse() }
            }
        }
        let available = found != kAudioObjectUnknown
        DispatchQueue.main.async { [self] in
            if isAvailable != available { isAvailable = available }
            refreshInstallation()
        }
        readInUse()
    }

    private func readInUse() {
        var running: UInt32 = 0
        if device != kAudioObjectUnknown {
            var address = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) != noErr { running = 0 }
        }
        let inUse = running != 0
        DispatchQueue.main.async { [self] in
            if isInUse != inUse { isInUse = inUse }
        }
    }

    // MARK: 声を流す

    /// 専用デバイスから届いた声（`IrohaDevice` から、メインスレッドで）
    func deviceEvent(_ event: IrohaDeviceAudioStream.Event) {
        switch event {
        case .started:
            sending = IrohaVirtualMicSettings.isEnabled && isAvailable
            sentSamples = 0
            guard sending else { return }
            queue.async { [self] in upsampler = IrohaMicUpsampler() }
        case .samples(let samples):
            guard sending else { return }
            // 録音しているアプリがあるかはプラグインが見る（F13 で録音を始めるアプリは、声の途中から録音し始める）
            queue.async { [self] in feed(samples) }
            guard isTaken else { return }
            sentSamples += samples.count
            guard !noticeShown, sentSamples >= Self.noticeAfter else { return }
            noticeShown = true
            let name = IrohaDevice.shared.connectedName ?? "専用デバイス"
            TapInputFeedback.shared.show("● ほかのアプリへ送っています（\(name)）", duration: 60)
        case .ended:
            finishSending()
        }
    }

    private func finishSending() {
        sending = false
        guard noticeShown else { return }
        noticeShown = false
        TapInputFeedback.shared.hide()
    }

    private func feed(_ samples: [Int16]) {
        guard device != kAudioObjectUnknown else { return }
        let data = upsampler.process(samples).withUnsafeBytes { Data($0) }
        var value = ["samples": data, "lead": Self.lead] as NSDictionary as CFPropertyList
        var address = Self.address(Self.feedSelector)
        _ = withUnsafePointer(to: &value) {
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<CFPropertyList>.size), $0)
        }
    }

    // MARK: 入れる・取り除く

    private static func version(of path: String) -> Int? {
        let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist")
        return (info?["CFBundleVersion"] as? String).flatMap(Int.init)
    }

    private static var bundledPath: String? {
        Bundle.main.resourceURL.map { $0.appendingPathComponent(bundleName).path }
    }

    static var isInstalled: Bool { version(of: "\(folder)/\(bundleName)") != nil }

    func refreshInstallation() {
        let installed = Self.version(of: "\(Self.folder)/\(Self.bundleName)")
        let bundled = Self.bundledPath.flatMap(Self.version) ?? 0
        let new: Installation = installed.map { $0 < bundled ? .outdated : .current } ?? .none
        if installation != new { installation = new }
    }

    /// 入れる・新しい版に替える。macOS のパスワードのダイアログが出る。オーディオの仕組みを動かし直すので、
    /// 鳴っている音・録音は一度途切れる
    func install() {
        guard let source = Self.bundledPath, Self.version(of: source) != nil else {
            errorMessage = "アプリの中に仮想マイクがありません"
            return
        }
        // 別の場所で組み立てて署名を確かめてから置く（途中の状態のものを macOS に読ませない）
        run(prompt: "いろはの仮想マイク「iroha mic」を入れます。", script: """
            set -e
            work=$(/usr/bin/mktemp -d /private/var/tmp/iroha-mic.XXXXXX)
            trap '/bin/rm -rf "$work"' EXIT
            /usr/bin/ditto --noextattr --noqtn \(Self.shellQuoted(source)) "$work/\(Self.bundleName)"
            /usr/bin/codesign --verify --strict "$work/\(Self.bundleName)"
            /usr/sbin/chown -R root:wheel "$work/\(Self.bundleName)"
            /bin/chmod -R go-w "$work/\(Self.bundleName)"
            /bin/mkdir -p \(Self.folder)
            /bin/rm -rf \(Self.folder)/\(Self.bundleName)
            /bin/mv "$work/\(Self.bundleName)" \(Self.folder)/
            /usr/bin/killall coreaudiod
            """)
    }

    /// 取り除く。取り除けたら「ほかのアプリのマイクとしても使う」も OFF にする（ON のままだと「入っていません」と出続ける）。
    /// `completion` には取り除けたかを渡す（ダイアログでキャンセルしたとき・失敗したときは偽。メインスレッドで呼ぶ）
    func remove(completion: ((Bool) -> Void)? = nil) {
        run(prompt: "いろはの仮想マイク「iroha mic」を取り除きます。", script: """
            set -e
            /bin/rm -rf \(Self.folder)/\(Self.bundleName)
            /usr/bin/killall coreaudiod || true
            """) { succeeded in
                // 先に installation が none になっているので、設定画面は「取り除きますか？」を出さない
                if succeeded { UserDefaults.standard.set(false, forKey: IrohaVirtualMicSettings.enabledKey) }
                completion?(succeeded)
            }
    }

    private static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 管理者として実行する。**パスワードのダイアログもいろはで入力するので、いろは自身のメインスレッドで待たない**
    /// （別のプロセスの osascript に出させ、終わりの知らせを受ける）
    private func run(prompt: String, script: String, completion: ((Bool) -> Void)? = nil) {
        guard !isChanging else {
            completion?(false)
            return
        }
        isChanging = true
        errorMessage = nil
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e", "on run argv",
            "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
            "-e", "end run", script, prompt,
        ]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let status = process.terminationStatus
            DispatchQueue.main.async { self?.finished(status: status, errors: text, completion: completion) }
        }
        do {
            try process.run()
        } catch {
            finished(status: 1, errors: error.localizedDescription, completion: completion)
        }
    }

    private func finished(status: Int32, errors: String, completion: ((Bool) -> Void)?) {
        isChanging = false
        refreshInstallation()
        // -128 はダイアログでキャンセルしたとき
        if status != 0, !errors.contains("-128") {
            errorMessage = "変更できませんでした: " + errors.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        queue.async { [self] in findDevice() }
        completion?(status == 0)
    }
}
