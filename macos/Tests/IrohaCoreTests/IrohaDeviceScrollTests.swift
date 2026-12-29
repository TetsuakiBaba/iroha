import XCTest
@testable import IrohaCore

final class IrohaDeviceScrollTests: XCTestCase {
    /// 一定の速さで 0.3 秒動かして離す。画面の更新 1 回ごとの (時刻, 出したもの) を返す
    private func flick(
        speed: Double, frameRate: Double, delays: [Double] = [0], until: Double = 5, brakeAt: Double? = nil
    ) -> [(time: Double, steps: [IrohaDeviceScroll.Step])] {
        var scroll = IrohaDeviceScroll()
        var packets: [(Double, IrohaDeviceScrollPacket)] = [(0, .init(phase: .begin))]
        for i in 1...20 {
            packets.append((Double(i) * 0.015 + delays[i % delays.count],
                            .init(phase: .move, degrees: speed * 0.015, speed: speed)))
        }
        packets.append((0.301 + delays.max()!, .init(phase: .end, speed: speed)))
        if let brakeAt { packets.append((brakeAt, .init(phase: .brake))) }
        var out: [(Double, [IrohaDeviceScroll.Step])] = []
        var time = 0.0
        while time < until {
            while let next = packets.first, next.0 <= time {
                _ = scroll.receive(next.1, at: next.0)
                packets.removeFirst()
            }
            out.append((time, scroll.frame(at: time)))
            time += 1 / frameRate
        }
        XCTAssertFalse(scroll.isActive)
        return out
    }

    private func total(_ out: [(time: Double, steps: [IrohaDeviceScroll.Step])]) -> Int {
        out.reduce(0) { $0 + $1.steps.reduce(0) { $0 + $1.pixels } }
    }

    func testReadsCenterPacket() {
        var bytes: [UInt8] = [16, 0, 0, 0, 0, 0, 1, 0, 0x10, 0x27, 0, 0]
        XCTAssertEqual(IrohaDeviceCenterPacket(Data(bytes))?.isPressed, true)
        // 音声・スクロールとは取り違えない
        XCTAssertNil(IrohaDeviceAudioPacket(Data(bytes)))
        XCTAssertNil(IrohaDeviceScrollPacket(Data(bytes)))
        bytes[6] = 0
        XCTAssertEqual(IrohaDeviceCenterPacket(Data(bytes))?.isPressed, false)
        bytes[0] = 8
        XCTAssertNil(IrohaDeviceCenterPacket(Data(bytes)))
    }

    func testReadsPacket() {
        // flags 8・番号 3・seq 5・delta −120（−2 度）・phase 2・横・speed 450（45 度/秒）
        let bytes: [UInt8] = [8, 3, 5, 0, 0x88, 0xFF, 2, 0, 0xC2, 0x01, 1, 0]
        XCTAssertEqual(IrohaDeviceScrollPacket(Data(bytes)),
                       IrohaDeviceScrollPacket(phase: .move, isHorizontal: true, degrees: -2, speed: 45))
        XCTAssertNil(IrohaDeviceAudioPacket(Data(bytes)))
        XCTAssertNil(IrohaDeviceScrollPacket(Data([0] + bytes.dropFirst())))
        XCTAssertNil(IrohaDeviceScrollPacket(Data(bytes.dropLast())))
        XCTAssertEqual(IrohaDeviceKind.protocolVersion(deviceInfo: Data([1, 1, 2, 0])), 2)
    }

    /// 終わりぎわに飛ばない: 慣性の 1 回の動きは小さくなり続け、最後は 1 ピクセルずつになり、間も空きすぎない
    func testGlideFadesOutSmoothly() {
        for speed in [30.0, 75, -200] {
            let out = flick(speed: speed, frameRate: 120)
            let glide = out.flatMap { f in f.steps.filter { [.momentumBegan, .momentumChanged].contains($0.phase) }
                .map { (f.time, abs($0.pixels)) } }
            for (a, b) in zip(glide, glide.dropFirst()) { XCTAssertLessThanOrEqual(b.1, a.1 + 1) }
            XCTAssertEqual(glide.last!.1, 1)
            for (a, b) in zip(glide, glide.dropFirst()) { XCTAssertLessThan(b.0 - a.0, 0.2) }
            print("速さ", speed, "慣性", glide.reduce(0) { $0 + $1.1 }, "px", glide.last!.0 - glide.first!.0, "秒")
        }
    }

    /// 離した瞬間に速さが変わらない
    func testNoJumpAtRelease() {
        let out = flick(speed: 75, frameRate: 120)
        func rate(_ from: Double, _ to: Double) -> Double {
            let frames = out.filter { $0.time >= from && $0.time < to }
            return Double(total(frames)) / Double(frames.count) * 120
        }
        let before = rate(0.2, 0.3), after = rate(0.31, 0.36)
        XCTAssertEqual(after, before, accuracy: before * 0.15)
        XCTAssertEqual(before, 75 * IrohaDeviceScroll.pixelsPerDegree(speed: 75), accuracy: 150)
    }

    func testSameDistanceAtAnyFrameRate() {
        let a = total(flick(speed: 75, frameRate: 60)), b = total(flick(speed: 75, frameRate: 120))
        XCTAssertEqual(Double(a), Double(b), accuracy: Double(b) * 0.03)
    }

    /// 通知が 0〜12ms 遅れても、画面の更新ごとの動きのむらは平均の 3 割より小さい
    func testLatePacketsAreEvenedOut() {
        let out = flick(speed: 75, frameRate: 60, delays: [0, 12, 3, 9, 1].map { $0 / 1000 })
        let moves = out.filter { $0.time > 0.1 && $0.time < 0.3 }.map { Double($0.steps.reduce(0) { $0 + $1.pixels }) }
        let mean = moves.reduce(0, +) / Double(moves.count)
        XCTAssertLessThan(moves.map { abs($0 - mean) }.max()!, mean * 0.3)
    }

    func testPhases() {
        let phases = flick(speed: 75, frameRate: 120).flatMap { $0.steps.map(\.phase) }
        XCTAssertEqual(phases.first, .began)
        XCTAssertEqual(phases.filter { $0 == .ended }.count, 1)
        XCTAssertEqual(phases[phases.firstIndex(of: .ended)! + 1], .momentumBegan)
        XCTAssertEqual(phases.last, .momentumEnded)
        // 止めてから離したら続けない
        XCTAssertEqual(flick(speed: 2, frameRate: 120).flatMap { $0.steps.map(\.phase) }.last, .ended)
    }

    func testBrakeStopsGlide() {
        let out = flick(speed: 75, frameRate: 120, brakeAt: 0.5)
        XCTAssertEqual(total(out.filter { $0.time > 0.51 }), 0)
        XCTAssertEqual(out.flatMap { $0.steps }.last?.phase, .momentumEnded)
    }

    /// 離した知らせが届かなくても終わる
    func testEndsWhenPacketsStop() {
        var scroll = IrohaDeviceScroll()
        XCTAssertTrue(scroll.receive(.init(phase: .begin), at: 0))
        _ = scroll.receive(.init(phase: .move, degrees: 1, speed: 50), at: 0.01)
        XCTAssertEqual(scroll.frame(at: 0.02).first?.phase, .began)
        XCTAssertEqual(scroll.frame(at: 0.3).last?.phase, .ended)
        XCTAssertFalse(scroll.isActive)
    }
}
