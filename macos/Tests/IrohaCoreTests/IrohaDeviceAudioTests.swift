import XCTest
@testable import IrohaCore

final class IrohaDeviceAudioTests: XCTestCase {

    /// 音声の通知（中身は 0）。終わりの印は見出しだけ
    private func packet(_ sequence: Int, utterance: UInt8 = 1, flags: UInt8 = 0) -> IrohaDeviceAudioPacket {
        var bytes: [UInt8] = [flags, utterance, UInt8(sequence & 255), UInt8(sequence >> 8), 0, 0, 0, 0, 0, 0, 0, 0]
        if flags & 2 == 0 { bytes += [UInt8](repeating: 0, count: 160) }
        return IrohaDeviceAudioPacket(Data(bytes))!
    }

    private func sampleCount(_ events: [IrohaDeviceAudioStream.Event]) -> Int {
        events.reduce(0) { if case .samples(let s) = $1 { return $0 + s.count } else { return $0 } }
    }

    func testDecodesLikeTheReferenceEncoder() {
        // experiments/keyboard/make_audio.py（ファームウェアと同じ出力になることを確かめた実装）で作った 1 通知
        let hex = "00072700910631000c030000fb8c12a8ab209109810b46819a521499411231221855130838459119231802ca3081d9ad20d89ca99aaacd"
            + "9c89cabca9b9cd9acaaacaad9abbccbbbbebbbbcbb2e77e139048801181318049b4491990822c88aa81a81dd9b21b0ad89019098bb61"
            + "14990a62128080512401883137018811531298084123b99c0012c8be9b00b8cfaa9989ebcb9a99c9bdaaaabacdcbaabadbbcbbbccacb"
            + "bcda7017a921103481"
        var data = Data()
        var rest = Substring(hex)
        while !rest.isEmpty { data.append(UInt8(rest.prefix(2), radix: 16)!); rest = rest.dropFirst(2) }
        XCTAssertEqual(data.count, 172)
        let packet = IrohaDeviceAudioPacket(data)
        let samples = packet?.decoded() ?? []
        XCTAssertEqual(packet?.sequence, 39)
        XCTAssertEqual(samples.count, 320)
        XCTAssertEqual(Array(samples.prefix(8)), [985, -372, -2118, -2352, -1286, -704, -880, -1681])
        XCTAssertEqual(Array(samples.suffix(4)), [-4839, -2851, -2077, -2311])
        XCTAssertEqual(samples.reduce(0) { $0 + Int($1) }, -115_685)
    }

    func testRejectsTestDataAndWrongSizes() {
        XCTAssertNil(IrohaDeviceAudioPacket(Data()))
        XCTAssertNil(IrohaDeviceAudioPacket(Data([UInt8](repeating: 0, count: 100))))
        // 決まった並びのデータ（1）・その終わり（3）・キーの時刻（4）
        for flags: UInt8 in [1, 3, 4] {
            XCTAssertNil(IrohaDeviceAudioPacket(Data([flags] + [UInt8](repeating: 0, count: 171))))
        }
    }

    func testUtteranceFromStartToEnd() {
        var stream = IrohaDeviceAudioStream()
        XCTAssertEqual(stream.receive(packet(0)).first, .started)
        XCTAssertTrue(stream.isReceiving)
        XCTAssertEqual(sampleCount(stream.receive(packet(1))), 320)
        XCTAssertEqual(stream.receive(packet(2, flags: 2)), [.ended(duration: 0.04, missing: 0)])
        XCTAssertFalse(stream.isReceiving)
        XCTAssertEqual(stream.receive(packet(0, utterance: 2)).first, .started)
    }

    func testMissingPacketsBecomeSilence() {
        var stream = IrohaDeviceAudioStream()
        _ = stream.receive(packet(0))
        XCTAssertEqual(sampleCount(stream.receive(packet(3))), 320 * 3)
        let end = stream.receive(packet(6, flags: 2))
        XCTAssertEqual(sampleCount(end), 320 * 2)
        XCTAssertEqual(end.last, .ended(duration: 0.12, missing: 4))
    }

    func testRepeatedAndLatePacketsAreIgnored() {
        var stream = IrohaDeviceAudioStream()
        _ = stream.receive(packet(0))
        _ = stream.receive(packet(1))
        XCTAssertEqual(stream.receive(packet(1)), [])
        _ = stream.receive(packet(2, flags: 2))
        // 終わったあとに届いた残りで、同じ発話をもう一度始めない
        XCTAssertEqual(stream.receive(packet(3)), [])
        XCTAssertFalse(stream.isReceiving)
    }

    func testNextUtteranceEndsTheUnfinishedOne() {
        var stream = IrohaDeviceAudioStream()
        _ = stream.receive(packet(0))
        let events = stream.receive(packet(0, utterance: 2))
        XCTAssertEqual(Array(events.prefix(2)), [.ended(duration: 0.02, missing: 0), .started])
    }

    func testUtteranceJoinedInTheMiddleIsNotUsed() {
        var stream = IrohaDeviceAudioStream()
        XCTAssertEqual(stream.receive(packet(200)), [])
        XCTAssertEqual(stream.receive(packet(201)), [])
        XCTAssertEqual(stream.receive(packet(202, flags: 2)), [])
        XCTAssertEqual(stream.receive(packet(0, utterance: 2)).first, .started)
    }

    func testDeviceKind() {
        XCTAssertEqual(IrohaDeviceKind(deviceInfo: Data([1, 1, 1, 0])), .mic)
        XCTAssertEqual(IrohaDeviceKind(deviceInfo: Data([1, 2, 1, 0])), .key)
        XCTAssertEqual(IrohaDeviceKind.mic.name, "iroha mic")
        XCTAssertEqual(IrohaDeviceKind.key.name, "iroha key")
        // 知らない種類・形式・短すぎるもの
        XCTAssertNil(IrohaDeviceKind(deviceInfo: Data([1, 3, 1, 0])))
        XCTAssertNil(IrohaDeviceKind(deviceInfo: Data([2, 1, 1, 0])))
        XCTAssertNil(IrohaDeviceKind(deviceInfo: Data([1])))
    }

    func testAbandonAndBrokenSequence() {
        var stream = IrohaDeviceAudioStream()
        XCTAssertNil(stream.abandon())
        _ = stream.receive(packet(0))
        // 壊れた番号でも、埋める無音は 5 秒まで
        XCTAssertEqual(sampleCount(stream.receive(packet(60_000))), 320 * (IrohaDeviceAudioStream.longestSilence + 1))
        XCTAssertNotNil(stream.abandon())
        XCTAssertFalse(stream.isReceiving)
    }
}
