import Foundation

/// いろはの専用デバイス（試作）の種類。iroha mic（マイクとボタン）と iroha key（キーボード）は同じファームウェアで、
/// 音声の通知・命令の並びも同じ。違うのは機器の名前と、機器の情報（…952f）が返す種類だけ（2026-12-18）
public enum IrohaDeviceKind: Sendable, Equatable {
    case mic
    case key

    /// 機器の情報（format u8・kind u8・protocol u16）を読む。知らない形式・種類なら nil
    public init?(deviceInfo data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 2, bytes[0] == 1 else { return nil }
        switch bytes[1] {
        case 1: self = .mic
        case 2: self = .key
        default: return nil
        }
    }

    /// 機器の情報の protocol（2 からスクロールの命令がある）
    public static func protocolVersion(deviceInfo data: Data) -> Int? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 1 else { return nil }
        return Int(bytes[2]) | Int(bytes[3]) << 8
    }

    public var name: String {
        switch self {
        case .mic: return "iroha mic"
        case .key: return "iroha key"
        }
    }
}

/// 専用デバイスのマイクから届く音声の 1 通知。16kHz・モノラルの 20ms ぶん（320 標本）を
/// IMA ADPCM（1 標本 4 ビット）にしたもの。先頭 12 バイトが見出しで、復号の状態（予測値・刻みの番号）を
/// 通知ごとに持つので、前の通知が欠けてもその通知だけで復号できる。
/// 送る側は iroha_device/firmware/src/iroha_audio.c の `struct packet`。並びを変えるときは両方を合わせる
public struct IrohaDeviceAudioPacket: Sendable, Equatable {
    public static let sampleRate = 16_000
    public static let samplesPerPacket = 320
    static let headerSize = 12

    /// 発話の番号（キーを押すたびに 1 進む。255 の次は 0）
    public let utterance: UInt8
    /// 発話の中の何番目の 20ms か。終わりの印では、送った数
    public let sequence: Int
    public let isEnd: Bool
    let predictor: Int16
    let stepIndex: Int
    let payload: [UInt8]

    /// 音声でない通知（試験用のデータ・キーの時刻）と、大きさの合わないものは nil
    public init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= Self.headerSize else { return nil }
        let flags = bytes[0]
        // 1 = 決まった並びのデータ、2 = 終わりの印、4 = キーの時刻（1 と 4 は試験用）、8 = スクロール（IrohaDeviceScrollPacket）、
        // 16 = 2 つのキーを同時に押した（IrohaDeviceCenterPacket）
        guard flags & ~2 == 0 else { return nil }
        isEnd = flags & 2 != 0
        utterance = bytes[1]
        sequence = Int(bytes[2]) | Int(bytes[3]) << 8
        predictor = Int16(bitPattern: UInt16(bytes[4]) | UInt16(bytes[5]) << 8)
        stepIndex = min(88, Int(bytes[6]))
        payload = Array(bytes[Self.headerSize...])
        guard isEnd || payload.count == Self.samplesPerPacket / 2 else { return nil }
    }

    /// 16 ビットの標本に戻す（終わりの印なら空）
    public func decoded() -> [Int16] {
        guard !isEnd else { return [] }
        var value = Int(predictor), index = stepIndex
        var samples: [Int16] = []
        samples.reserveCapacity(Self.samplesPerPacket)
        for byte in payload {
            for code in [Int(byte & 15), Int(byte >> 4)] {
                let step = Self.steps[index]
                var delta = step >> 3
                if code & 4 != 0 { delta += step }
                if code & 2 != 0 { delta += step >> 1 }
                if code & 1 != 0 { delta += step >> 2 }
                value = max(-32768, min(32767, code & 8 != 0 ? value - delta : value + delta))
                index = max(0, min(88, index + Self.indexChange[code & 7]))
                samples.append(Int16(value))
            }
        }
        return samples
    }

    private static let steps = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107,
        118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876,
        963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358,
        5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086,
        29794, 32767,
    ]
    private static let indexChange = [-1, -1, -1, -1, 2, 4, 6, 8]
}

/// 届いた通知を発話ごとに並べる。欠けた 20ms は同じ長さの無音で埋める（後ろの音声の位置をずらさないため）
public struct IrohaDeviceAudioStream: Sendable {
    public enum Event: Sendable, Equatable {
        /// 新しい発話が始まった（キーを押した）
        case started
        case samples([Int16])
        /// 発話が終わった（キーを離した）。`duration` は押していた長さ（秒）、`missing` は欠けた 20ms の数
        case ended(duration: Double, missing: Int)
    }

    /// 受けている途中の発話の番号（nil なら受けていない）
    private var current: UInt8?
    /// 最後に受け終えた（または捨てた）発話の番号。遅れて届いた残りで、同じ発話をもう一度始めないため
    private var finished: UInt8?
    private var next = 0
    private var missing = 0

    /// 発話の最初の通知がこれより後ろなら、途中からつながったとみなしてその発話を使わない（0.5 秒）
    static let latestStart = 25
    /// 無音で埋める長さの上限（5 秒。壊れた番号で大きな配列を作らないため）
    static let longestSilence = 250

    public init() {}

    public var isReceiving: Bool { current != nil }

    public mutating func receive(_ packet: IrohaDeviceAudioPacket) -> [Event] {
        var events: [Event] = []
        if packet.utterance != current {
            // 前の発話の終わりの印が届かないまま次の発話が来た
            if current != nil { events.append(finish()) }
            guard packet.utterance != finished else { return events }
            guard !packet.isEnd, packet.sequence <= Self.latestStart else {
                finished = packet.utterance
                return events
            }
            current = packet.utterance
            next = 0
            missing = 0
            events.append(.started)
        }
        // 同じ通知がもう一度来た・順が戻った
        guard packet.sequence >= next else { return events }
        let gap = packet.sequence - next
        missing += gap
        let silence = [Int16](repeating: 0, count: min(gap, Self.longestSilence) * IrohaDeviceAudioPacket.samplesPerPacket)
        next = packet.sequence
        if packet.isEnd {
            if gap > 0 { events.append(.samples(silence)) }
            events.append(finish())
        } else {
            next += 1
            events.append(.samples(silence + packet.decoded()))
        }
        return events
    }

    /// 終わりの印を待つのをやめる（音声が途切れた・切断された）。受けている途中でなければ nil
    public mutating func abandon() -> Event? {
        current == nil ? nil : finish()
    }

    private mutating func finish() -> Event {
        finished = current
        current = nil
        return .ended(
            duration: Double(next * IrohaDeviceAudioPacket.samplesPerPacket) / Double(IrohaDeviceAudioPacket.sampleRate),
            missing: missing)
    }
}
