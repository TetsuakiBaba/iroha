import Foundation

/// 専用デバイスから届くスクロールの 1 通知（2026-12-27）。Enter のキーを押したまま本体を動かしている間、15ms ごとに届く。
/// 音声の通知と同じ特性・同じ見出し（12 バイト）で、flags = 8。
/// 送る側は iroha_device/firmware/src/iroha_audio.c の `iroha_scroll_send`。並びを変えるときは両方を合わせる
public struct IrohaDeviceScrollPacket: Sendable, Equatable {
    public enum Phase: UInt8, Sendable {
        case begin = 1
        case move = 2
        /// Enter を離した。`speed` の速さで慣性を始める
        case end = 3
        /// 慣性の途中でキーを押した
        case brake = 4
    }

    /// 本体が回った角度（度）・速さ（度/秒）。右・下が正
    public let phase: Phase
    public let isHorizontal: Bool
    public let degrees: Double
    public let speed: Double

    public init(phase: Phase, isHorizontal: Bool = false, degrees: Double = 0, speed: Double = 0) {
        self.phase = phase
        self.isHorizontal = isHorizontal
        self.degrees = degrees
        self.speed = speed
    }

    public init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count == 12, bytes[0] == 8, let phase = Phase(rawValue: bytes[6]) else { return nil }
        func int16(_ at: Int) -> Double { Double(Int16(bitPattern: UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8)) }
        self.init(phase: phase, isHorizontal: bytes[10] != 0, degrees: int16(4) / 60, speed: int16(8) / 10)
    }
}

/// 専用デバイスの 2 つのキーを同時に押した・両方を離した知らせ（2026-12-29）。見出し 12 バイトだけで、flags = 16。
/// 送る側は iroha_device/firmware/src/iroha_audio.c の `iroha_center_send`
public struct IrohaDeviceCenterPacket: Sendable, Equatable {
    public let isPressed: Bool

    public init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count == 12, bytes[0] == 16 else { return nil }
        isPressed = bytes[6] != 0
    }
}

/// 専用デバイスの動きを、画面の更新ごとのスクロール量（ピクセル）に直す。トラックパッドと同じように、離したあとは慣性で続け、
/// 1 ピクセルずつまで遅くなってから止める。
///
/// 通知は 15ms ごとで、画面の更新（60〜120Hz）とは間隔が合わず、Bluetooth で遅れることもある。届いた分をそのまま出すと
/// 動きがむらになるので、残りの一定の割合ずつを出すことを 2 段重ねる。2026-12-27 の計算（通知の 1 割が次の回に遅れる）では、
/// 更新ごとの動きのむらは 1 段・0.02 秒の 24〜28% から 10〜14% になり、遅れは約 0.03 秒
public struct IrohaDeviceScroll: Sendable {
    public enum Phase: Sendable, Equatable {
        case began, changed, ended
        case momentumBegan, momentumChanged, momentumEnded
    }

    public struct Step: Sendable, Equatable {
        public let phase: Phase
        /// 本体を動かした向きと同じ符号（右・下が正）
        public let pixels: Int
    }

    private enum State: Equatable {
        case idle
        case dragging
        case ending(speed: Double)
        case gliding(speed: Double)
    }

    /// 届いた動きをならす時間（1 段あたり。秒）
    static let follow = 0.02
    /// 慣性: 速さに比例して遅くなる分（この時間で約 1/3）と、いつも同じだけ遅くなる分（ピクセル/秒²）。
    /// 後ろの分があるので、終わりぎわにいつまでも 1 ピクセルずつ動き続けない
    static let glideTime = 0.4
    static let glideFriction = 80.0
    static let slowestGlide = 60.0
    static let fastestGlide = 8000.0
    /// これだけ通知が来なければ、離した知らせが届かなかったとみなす（秒）
    static let timeout = 0.25

    private var state = State.idle
    public private(set) var isHorizontal = false
    /// まだ出していない分（ピクセル。1 段目・2 段目）と、出すときに切り捨てた端数
    private var pending = 0.0
    private var smoothed = 0.0
    private var fraction = 0.0
    private var lastPacket = 0.0
    private var lastFrame = 0.0

    public init() {}

    public var isActive: Bool { state != .idle }

    public var isGliding: Bool {
        switch state {
        case .ending(let speed): return speed != 0
        case .gliding: return true
        default: return false
        }
    }

    /// 1 度あたりのピクセル数。ゆっくりなら細かく、速ければ遠くまで動かす
    static func pixelsPerDegree(speed: Double) -> Double { min(10 + 0.35 * abs(speed), 45) }

    /// 始まりの通知なら true（画面の更新に合わせて `frame` を呼び始める）
    public mutating func receive(_ packet: IrohaDeviceScrollPacket, at time: Double) -> Bool {
        lastPacket = time
        switch packet.phase {
        case .begin:
            self = IrohaDeviceScroll()
            state = .dragging
            isHorizontal = packet.isHorizontal
            lastPacket = time
            lastFrame = time
            return true
        case .move:
            guard state == .dragging else { return false }
            pending += packet.degrees * Self.pixelsPerDegree(speed: packet.speed)
        case .end:
            guard state == .dragging else { return false }
            let speed = packet.speed * Self.pixelsPerDegree(speed: packet.speed)
            state = .ending(speed: abs(speed) < Self.slowestGlide
                ? 0 : max(-Self.fastestGlide, min(Self.fastestGlide, speed)))
        case .brake:
            if isGliding { state = .ending(speed: 0) }
        }
        return false
    }

    /// 画面の更新ごとに呼ぶ
    public mutating func frame(at time: Double) -> [Step] {
        let elapsed = max(0, min(time - lastFrame, 0.05))
        lastFrame = time
        switch state {
        case .idle:
            return []
        case .dragging:
            guard time - lastPacket < Self.timeout else {
                state = .ending(speed: 0)
                return frame(at: time)
            }
            let share = 1 - exp(-elapsed / Self.follow)
            smoothed += pending * share
            pending -= pending * share
            let moved = smoothed * share
            smoothed -= moved
            let pixels = whole(moved)
            guard pixels != 0 else { return [] }
            defer { hasBegun = true }
            return [Step(phase: hasBegun ? .changed : .began, pixels: pixels)]
        case .ending(let speed):
            // 残りは捨てて、離したときの速さから続ける（残りも足すと、離した瞬間に速くなる）
            (pending, smoothed) = (0, 0)
            var steps: [Step] = []
            if hasBegun { steps.append(Step(phase: hasGlided ? .momentumEnded : .ended, pixels: 0)) }
            guard speed != 0 else {
                state = .idle
                return steps
            }
            state = .gliding(speed: speed)
            return steps + glide(speed, elapsed)
        case .gliding(let speed):
            return glide(speed, elapsed)
        }
    }

    /// `began` / 慣性の始まりを出したか（出していなければ、終わりも出さない）
    private var hasBegun = false
    private var hasGlided = false

    private mutating func glide(_ speed: Double, _ elapsed: Double) -> [Step] {
        // dv/dt = −v / glideTime − glideFriction を解いたもの（画面の更新の間隔によらず同じ距離になる）
        let drag = Self.glideFriction * Self.glideTime, size = abs(speed)
        let stop = Self.glideTime * log((size + drag) / drag)
        let time = min(elapsed, stop)
        let next = max(0, (size + drag) * exp(-time / Self.glideTime) - drag)
        let moved = Self.glideTime * (size - next) - drag * time
        let pixels = whole(speed < 0 ? -moved : moved)
        guard elapsed < stop else {
            state = .idle
            return hasGlided ? [Step(phase: .momentumEnded, pixels: pixels)] : []
        }
        state = .gliding(speed: speed < 0 ? -next : next)
        guard pixels != 0 else { return [] }
        defer { (hasGlided, hasBegun) = (true, true) }
        return [Step(phase: hasGlided ? .momentumChanged : .momentumBegan, pixels: pixels)]
    }

    /// 整数のピクセルにして、端数を次へ回す
    private mutating func whole(_ value: Double) -> Int {
        fraction += value
        let pixels = fraction.rounded(.towardZero)
        fraction -= pixels
        return Int(pixels)
    }
}
