import Foundation

/// 専用デバイスの声（16kHz）を、仮想マイクの 48kHz にする（2026-12-28）。20ms ごとに届く分をつなぎ目なく変換するため、
/// 前の分の終わりを持っている。遅れは 16kHz で 8 標本（0.5ms）
public struct IrohaMicUpsampler: Sendable {
    public static let factor = 3
    /// 出力の 1 標本に使う入力の標本の数
    static let taps = 16

    private var tail = [Float](repeating: 0, count: taps - 1)

    public init() {}

    public mutating func process(_ samples: [Int16]) -> [Int16] {
        let input = tail + samples.map(Float.init)
        tail = Array(input.suffix(Self.taps - 1))
        var output: [Int16] = []
        output.reserveCapacity(samples.count * Self.factor)
        for start in samples.indices {
            for phase in Self.phases {
                var sum: Float = 0
                for i in 0..<Self.taps { sum += input[start + i] * phase[i] }
                output.append(Int16(max(-32768, min(32767, sum.rounded()))))
            }
        }
        return output
    }

    /// 元の標本の間を埋める重み（8kHz より上に出る写りを抑える窓つき sinc）。位相ごとの和を 1 にして、一定の値を保つ
    private static let phases: [[Float]] = (0..<factor).map { phase in
        let cutoff = 0.92 // 16kHz の標本の上限（8kHz）に対する通す範囲
        let weights = (0..<taps).map { i -> Double in
            let x = Double(i - (taps / 2 - 1)) - Double(phase) / Double(factor)
            let t = x * .pi * cutoff
            let sinc = abs(t) < 1e-9 ? 1 : sin(t) / t
            let w = x / Double(taps / 2)
            return abs(w) >= 1 ? 0 : sinc * (0.42 + 0.5 * cos(.pi * w) + 0.08 * cos(2 * .pi * w))
        }
        let sum = weights.reduce(0, +)
        return weights.map { Float($0 / sum) }
    }
}
