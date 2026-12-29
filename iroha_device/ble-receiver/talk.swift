// キーボードの「声」のキー（F13）を押している間だけ届く音声を、1 回ごとに WAV にする。
// こちらからは録音の開始も停止も命令しない。認識は ../talk.sh が行う
import Foundation

extension Receiver {
    func utterance(timeout: Double) async -> [Packet]? {
        for _ in 0..<Int(timeout * 100) {
            let got: [Packet]? = queue.sync {
                guard let e = packets.firstIndex(where: \.isEnd) else { return nil }
                let u = Array(packets[...e]); packets.removeSubrange(...e); return u
            }
            if let got { return got }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }
    /// hold: nil ならスイッチを待つ。ミリ秒なら、その長さだけキーを押したことにする命令を送る（試験用。window と一緒に使う）
    func talk(_ count: Int, _ dir: String, hold: UInt16?) async throws {
        try await send([0]) // キーボードに音声の送り先を覚えさせる
        try await Task.sleep(for: .milliseconds(300))
        queue.sync { packets = [] }
        log("待っている")
        var n = 0
        while n < count {
            let t0 = ProcessInfo.processInfo.systemUptime
            if let hold {
                await waitForFocus()
                let v: UInt32 = 7 << 16 | 0x68
                try await send([8] + (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) } + [UInt8(hold & 255), UInt8(hold >> 8)])
            }
            guard let u = await utterance(timeout: hold == nil ? 590 : 10) else { fail("音声が届かない") }
            let body = u.filter { !$0.isEnd }, end = u.last!
            let length = Double(end.seq) * 0.02
            // いろはの「こえ」モードと同じく、0.35 秒に満たなければ使わない
            guard let last = body.last, length >= 0.35 else { log(String(format: "短い（%.2f 秒）ので使わない", length)); continue }
            n += 1
            var pcm = [Int16](repeating: 0, count: (Int(last.seq) + 1) * 320)
            for p in body { for (i, s) in decode(p).prefix(320).enumerated() { pcm[Int(p.seq) * 320 + i] = s } }
            let path = dir + String(format: "/%02d.wav", n)
            try writeWAV(pcm, path + ".tmp")
            try FileManager.default.moveItem(atPath: path + ".tmp", toPath: path)
            log(String(format: "発話 %d: %.2f 秒・届いた %d / %d・最大 %d", n, length, body.count, Int(end.seq), pcm.map { abs(Int($0)) }.max()!)
                + (hold == nil ? "" : String(format: "・命令から最初の音声まで %.0f ms・終わりの印まで %.0f ms", (body[0].arrival - t0) * 1000, (end.arrival - t0) * 1000)))
            if hold != nil { try await Task.sleep(for: .milliseconds(500)) }
        }
    }
}
