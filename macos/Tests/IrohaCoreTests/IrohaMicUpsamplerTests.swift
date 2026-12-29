import XCTest
@testable import IrohaCore

final class IrohaMicUpsamplerTests: XCTestCase {
    private func tone(_ frequency: Double, rate: Double, count: Int) -> [Int16] {
        (0..<count).map { Int16(10_000 * sin(2 * .pi * frequency * Double($0) / rate)) }
    }

    /// ある周波数の成分の大きさ
    private func level(_ samples: [Int16], at frequency: Double, rate: Double) -> Double {
        var re = 0.0, im = 0.0
        for (i, sample) in samples.enumerated() {
            let angle = 2 * .pi * frequency * Double(i) / rate
            re += Double(sample) * cos(angle)
            im += Double(sample) * sin(angle)
        }
        return 2 * (re * re + im * im).squareRoot() / Double(samples.count)
    }

    func testTriplesTheLengthAndKeepsAConstant() {
        var upsampler = IrohaMicUpsampler()
        _ = upsampler.process([Int16](repeating: 1000, count: 320))
        let out = upsampler.process([Int16](repeating: 1000, count: 320))
        XCTAssertEqual(out.count, 960)
        XCTAssertTrue(out.allSatisfy { $0 == 1000 })
    }

    /// 20ms ごとに分けて渡しても、まとめて渡したのと同じ（つなぎ目で音が変わらない）
    func testPacketsJoinWithoutSeams() {
        let input = tone(440, rate: 16_000, count: 3200)
        var whole = IrohaMicUpsampler(), split = IrohaMicUpsampler()
        let parts = stride(from: 0, to: input.count, by: 320).flatMap { split.process(Array(input[$0..<$0 + 320])) }
        XCTAssertEqual(parts, whole.process(input))
    }

    /// 声の範囲はそのままの大きさで通り、元に無かった高い音（16kHz − f）はほとんど出ない
    func testKeepsTheVoiceAndSuppressesImages() {
        for frequency in [200.0, 1000, 3000, 5000] {
            var upsampler = IrohaMicUpsampler()
            let out = Array(upsampler.process(tone(frequency, rate: 16_000, count: 4800)).dropFirst(4800))
            XCTAssertEqual(level(out, at: frequency, rate: 48_000), 10_000, accuracy: 700, "\(frequency)Hz")
            XCTAssertLessThan(level(out, at: 16_000 - frequency, rate: 48_000), 100, "\(frequency)Hz の写り")
        }
    }

    func testLoudInputDoesNotOverflow() {
        var upsampler = IrohaMicUpsampler()
        let square = (0..<320).map { $0 / 8 % 2 == 0 ? Int16.max : Int16.min }
        XCTAssertEqual(upsampler.process(square).count, 960)
    }
}
