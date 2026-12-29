// 検証用のキーボード（XIAO）の独自サービスにつなぎ、音声を受け取って測る。
//
// 使い方（BLEReceiver.app の引数。順に実行する）:
//   status                  状態を読む（接続の間隔・MTU・捨てた数など）
//   conn <最小> <最大> <latency>   接続の間隔を頼む（1.25ms 単位）
//   gain <0〜80>             マイクの利得（0.5dB 刻み、40 = 0dB）
//   pattern <秒> <出力.csv>   決まった並びのデータを受けて、量・欠け・中身の誤りを測る
//   mic <秒> <出力.wav>       マイクの音声を受けて WAV にする（届いた時刻は <出力.wav>.csv）
//   key <usage page> <id>    キーを 1 回送らせる（16 進）
//   window                  キーの試験のウィンドウを出す（special・latency の前に書く）
//   special                 専用キーの候補を 1 つずつ送らせて、届いたものを出す
//   latency <none|pattern|mic> <10 回の組の数> <出力.csv>   キーの遅れを測る（音声なし・決まった並び・マイク）
//   talk <回数> <出力dir>   「声」のキーを押している間だけ届く音声を WAV にする（talk-auto <回数> <出力dir> <ミリ秒> は試験用）
//   wait <秒>
//   bootloader              書き込みの状態にする
//   scan                    （先頭に書く）接続中の機器に無ければ、広告を探して直接つなぐ
//
// システムが HID として接続している機器を、独自サービスの UUID で取り出す。
import AppKit
import CoreBluetooth
import Foundation

func uuid(_ last: String) -> CBUUID { CBUUID(string: "75da91a4-213d-4781-9f0f-cc533e6495\(last)") }
let serviceID = uuid("2b"), audioID = uuid("2c"), controlID = uuid("2d"), statusID = uuid("2e")
let started = Date()
func log(_ s: String) { print(String(format: "[%.3f] ", Date().timeIntervalSince(started)) + s); fflush(stdout) }
func fail(_ s: String) -> Never { log("失敗: \(s)"); exit(1) }

extension Data {
    func le<T: FixedWidthInteger>(_ at: Int, _: T.Type) -> T {
        var v: T = 0
        for i in 0..<MemoryLayout<T>.size { v |= T(truncatingIfNeeded: UInt64(self[startIndex + at + i]) << (8 * UInt64(i))) }
        return v
    }
}

struct Packet {
    let arrival: Double, flags: UInt8, utterance: UInt8, seq: UInt16, predictor: Int16, index: UInt8, queued: UInt8, uptime: UInt32
    let data: Data
    var isEnd: Bool { flags & 2 != 0 }
    init?(_ d: Data, _ t: Double) {
        guard d.count >= 12 else { return nil }
        arrival = t; flags = d.le(0, UInt8.self); utterance = d.le(1, UInt8.self); seq = d.le(2, UInt16.self)
        predictor = d.le(4, Int16.self); index = d.le(6, UInt8.self); queued = d.le(7, UInt8.self); uptime = d.le(8, UInt32.self)
        data = d.dropFirst(12)
    }
}

let steps: [Int] = [7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97,
    107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060,
    1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845,
    8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767]
let indexTable = [-1, -1, -1, -1, 2, 4, 6, 8]

func decode(_ p: Packet) -> [Int16] {
    var pred = Int(p.predictor), idx = min(88, Int(p.index)), out: [Int16] = []
    for b in p.data {
        for code in [Int(b & 15), Int(b >> 4)] {
            let s = steps[idx]
            var delta = s >> 3
            if code & 4 != 0 { delta += s }
            if code & 2 != 0 { delta += s >> 1 }
            if code & 1 != 0 { delta += s >> 2 }
            pred = max(-32768, min(32767, code & 8 != 0 ? pred - delta : pred + delta))
            idx = max(0, min(88, idx + indexTable[code & 7]))
            out.append(Int16(pred))
        }
    }
    return out
}

func writeWAV(_ samples: [Int16], _ path: String) throws {
    var d = Data()
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    let n = UInt32(samples.count * 2)
    d.append(contentsOf: Array("RIFF".utf8)); u32(36 + n); d.append(contentsOf: Array("WAVEfmt ".utf8))
    u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
    d.append(contentsOf: Array("data".utf8)); u32(n)
    for s in samples { u16(UInt16(bitPattern: s)) }
    try d.write(to: URL(fileURLWithPath: path))
}

func percentile(_ v: [Double], _ p: Double) -> Double {
    guard !v.isEmpty else { return .nan }
    let s = v.sorted()
    return s[min(s.count - 1, Int(p * Double(s.count - 1) + 0.5))]
}

final class Receiver: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var central: CBCentralManager!
    var device: CBPeripheral?
    var chars: [CBUUID: CBCharacteristic] = [:]
    var packets: [Packet] = []
    var pending: CheckedContinuation<Data, Error>?
    var onEnd: (() -> Void)?
    var keyTimes: [UInt32]?
    var steps = Array(CommandLine.arguments.dropFirst())
    let queue = DispatchQueue(label: "ble")

    func start() { central = CBCentralManager(delegate: self, queue: queue) }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        log("Bluetooth の状態 \(c.state.rawValue)（5 = 使える）・許可 \(CBManager.authorization.rawValue)（3 = 許可）")
        guard c.state == .poweredOn else { if c.state == .unauthorized { fail("Bluetooth の許可がない") }; return }
        let found = c.retrieveConnectedPeripherals(withServices: [serviceID])
        log("独自サービスの UUID で取り出せた機器: \(found.map { $0.name ?? "?" })")
        if found.isEmpty, steps.first == "scan" {
            log("広告を探す"); c.scanForPeripherals(withServices: nil); return
        }
        if steps.first == "scan" { steps.removeFirst() }
        guard let p = found.first else { fail("見つからない（HID として接続されていないか、独自サービスが見えていない）") }
        device = p; p.delegate = self; c.connect(p)
    }
    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData d: [String: Any], rssi: NSNumber) {
        guard device == nil, (d[CBAdvertisementDataLocalNameKey] as? String ?? p.name) == "iroha probe" else { return }
        c.stopScan(); steps.removeFirst(); log("見つけた（電波の強さ \(rssi)）")
        device = p; p.delegate = self; c.connect(p)
    }
    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) { log("接続"); p.discoverServices(nil) }
    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { fail("接続できない \(String(describing: error))") }
    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) { fail("切断された \(String(describing: error))") }
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        log("見えたサービス: \((p.services ?? []).map { $0.uuid.uuidString })")
        guard let s = p.services?.first(where: { $0.uuid == serviceID }) else { fail("独自サービスが無い") }
        p.discoverCharacteristics(nil, for: s)
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for c in s.characteristics ?? [] { chars[c.uuid] = c }
        guard let a = chars[audioID], chars[controlID] != nil, chars[statusID] != nil else { fail("項目が足りない \(chars.keys)") }
        log("通知の最大長（書き込みの上限）: \(p.maximumWriteValueLength(for: .withoutResponse))")
        p.setNotifyValue(true, for: a)
    }
    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        if let error { fail("通知を受けられない: \(error)") }
        log("音声の通知を受け始めた")
        Task { await self.run() }
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        let now = ProcessInfo.processInfo.systemUptime
        if c.uuid == audioID {
            guard let d = c.value, let k = Packet(d, now) else { return }
            if k.flags & 4 != 0 { keyTimes = (0..<min(40, Int(k.seq))).map { k.data.le($0 * 4, UInt32.self) }; return }
            packets.append(k)
            if k.isEnd { onEnd?(); onEnd = nil }
        } else if let w = pending {
            pending = nil
            if let error { w.resume(throwing: error) } else { w.resume(returning: c.value ?? Data()) }
        }
    }
    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        if let w = pending { pending = nil; if let error { w.resume(throwing: error) } else { w.resume(returning: Data()) } }
    }

    func send(_ bytes: [UInt8]) async throws {
        _ = try await withCheckedThrowingContinuation { (k: CheckedContinuation<Data, Error>) in
            queue.async { self.pending = k; self.device!.writeValue(Data(bytes), for: self.chars[controlID]!, type: .withResponse) }
        }
    }
    func status() async throws {
        let d = try await withCheckedThrowingContinuation { (k: CheckedContinuation<Data, Error>) in
            queue.async { self.pending = k; self.device!.readValue(for: self.chars[statusID]!) }
        }
        guard d.count >= 32 else { log("状態 \(d.count) バイト: \(d as NSData)"); return }
        log(String(format: "状態: 間隔 %.2fms・latency %d・MTU %d・PHY 送 %d 受 %d・1 パケットの上限 %d・利得 %d・捨てた %d・送信の失敗 %d・録音の誤り %d・待ち最大 %d・最初の 20ms まで %dms",
                   Double(d.le(2, UInt16.self)) * 1.25, d.le(4, UInt16.self), d.le(6, UInt16.self), d.le(8, UInt8.self), d.le(9, UInt8.self),
                   d.le(10, UInt16.self), d.le(1, UInt8.self), d.le(12, UInt32.self), d.le(16, UInt32.self), d.le(20, UInt32.self),
                   d.le(24, UInt16.self), d.le(26, UInt16.self)))
    }
    func take(_ n: Int) -> [String] {
        guard steps.count >= n else { fail("引数が足りない") }
        defer { steps.removeFirst(n) }
        return Array(steps.prefix(n))
    }
    func le16(_ s: String) -> [UInt8] { let v = UInt16(s)!; return [UInt8(v & 255), UInt8(v >> 8)] }

    func record(_ op: UInt8, _ seconds: Double) async throws -> (start: Double, stop: Double, packets: [Packet]) {
        queue.sync { packets = [] }
        let t0 = ProcessInfo.processInfo.systemUptime
        try await send([op])
        try await Task.sleep(for: .seconds(seconds))
        let t1 = ProcessInfo.processInfo.systemUptime
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            var done = false
            let finish = { if !done { done = true; k.resume() } }
            queue.async { self.onEnd = finish }
            queue.asyncAfter(deadline: .now() + 5) { if !done { log("終わりの印が 5 秒たっても届かない") }; finish() }
            Task { do { try await self.send([0]) } catch { log("停止の命令に失敗 \(error)") } }
        }
        return queue.sync { (t0, t1, packets) }
    }
    func report(_ r: (start: Double, stop: Double, packets: [Packet]), csv: String) throws -> [Packet] {
        let body = r.packets.filter { !$0.isEnd }
        guard let first = body.first, let last = body.last else { fail("音声が 1 つも届かない") }
        let expected = r.packets.last(where: \.isEnd).map { Int($0.seq) } ?? Int(last.seq) + 1
        let seen = Set(body.map(\.seq))
        // 届いた時刻 − キーボード側で録り終えた時刻（時計が違うので、最小値を 0 とした遅れの揺れ）
        let raw = body.map { $0.arrival - Double($0.uptime) / 1000 }
        let base = raw.min()!
        let delay = raw.map { ($0 - base) * 1000 }
        let gaps = zip(body.dropFirst(), body).map { ($0.arrival - $1.arrival) * 1000 }
        let span = last.arrival - first.arrival
        log(String(format: "  届いた %d / %d（欠け %d）・並びの乱れ %d・%.1f kbps", seen.count, expected, expected - seen.count,
                   zip(body.dropFirst(), body).filter { $0.seq <= $1.seq }.count,
                   span > 0 ? Double(body.dropFirst().reduce(0) { $0 + $1.data.count + 12 }) * 8 / span / 1000 : 0))
        log(String(format: "  遅れの揺れ（最小を 0）: 中央 %.1f・95%% %.1f・99%% %.1f・最大 %.1f ms／届く間隔の最大 %.1f ms／待ちの最大 %d",
                   percentile(delay, 0.5), percentile(delay, 0.95), percentile(delay, 0.99), delay.max()!, gaps.max() ?? 0, body.map { Int($0.queued) }.max()!))
        log(String(format: "  開始の命令から最初の音声まで %.0f ms・停止の命令から終わりの印まで %.0f ms", (first.arrival - r.start) * 1000,
                   ((r.packets.last(where: \.isEnd)?.arrival ?? .nan) - r.stop) * 1000))
        let rows = zip(body, delay).map { String(format: "%d,%.6f,%u,%.3f,%d", $0.seq, $0.arrival - r.start, $0.uptime, $1, $0.queued) }
        try ("seq,arrival_s,uptime_ms,delay_ms,queued\n" + rows.joined(separator: "\n") + "\n").write(toFile: csv, atomically: true, encoding: .utf8)
        return body
    }

    func run() async {
        do {
            while !steps.isEmpty {
                let name = take(1)[0]
                switch name {
                case "status": try await status()
                case "wait": try await Task.sleep(for: .seconds(Double(take(1)[0])!))
                case "conn":
                    let a = take(3); log("接続の間隔を頼む \(a)")
                    try await send([4] + a.flatMap(le16)); try await Task.sleep(for: .seconds(2)); try await status()
                case "gain": try await send([3, UInt8(take(1)[0])!])
                case "key":
                    let a = take(2), page = UInt32(a[0], radix: 16)!, id = UInt32(a[1], radix: 16)!, v = page << 16 | id
                    log("キー \(a)"); try await send([5] + (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) })
                case "talk": let a = take(2); try await talk(Int(a[0])!, a[1], hold: nil)
                case "talk-auto": let a = take(3); try await talk(Int(a[0])!, a[1], hold: UInt16(a[2])!)
                case "window": await openWindow()
                case "special": log("専用キー"); try await special()
                case "latency":
                    let a = take(3); log("キーの遅れ: \(a[0])"); try await latency(a[0], Int(a[1])!, csv: a[2])
                case "pattern":
                    let a = take(2); log("決まった並びのデータ \(a[0]) 秒")
                    let body = try report(try await record(2, Double(a[0])!), csv: a[1])
                    let bad = body.filter { p in p.data.enumerated().contains { $1 != UInt8(truncatingIfNeeded: Int(p.seq) * 31 + $0) } || p.data.count != 160 }
                    log("  中身の誤り \(bad.count)"); try await status()
                case "mic":
                    let a = take(2); log("マイク \(a[0]) 秒 → \(a[1])")
                    let body = try report(try await record(1, Double(a[0])!), csv: a[1] + ".csv")
                    var pcm = [Int16](repeating: 0, count: (Int(body.last!.seq) + 1) * 320)
                    for p in body { for (i, s) in decode(p).prefix(320).enumerated() { pcm[Int(p.seq) * 320 + i] = s } }
                    try writeWAV(pcm, a[1])
                    let mean = pcm.reduce(0.0) { $0 + Double($1) } / Double(pcm.count)
                    let rms = (pcm.reduce(0.0) { $0 + pow(Double($1) - mean, 2) } / Double(pcm.count)).squareRoot()
                    log(String(format: "  直流 %.0f・実効値 %.1f dBFS・最大 %d", mean, 20 * log10(max(rms, 1e-3) / 32768), pcm.map { abs(Int($0)) }.max()!))
                    try await status()
                case "bootloader": try await send([6]); log("書き込みの状態にした"); exit(0)
                default: fail("知らない命令 \(name)")
                }
            }
            await MainActor.run { KeyWindow.shared?.close() }
            log("終了"); exit(0)
        } catch { fail("\(error)") }
    }
}

let receiver = Receiver()
receiver.start()
DispatchQueue.main.asyncAfter(deadline: .now() + 600) { fail("10 分で打ち切り") }
NSApplication.shared.run()
