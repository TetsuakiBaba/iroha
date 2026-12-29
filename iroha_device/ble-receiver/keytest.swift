// キーの試験のウィンドウ。XIAO が送ったキーを、このアプリに届いた時点（入力メソッドの手前）で記録する。
import AppKit
import Carbon

struct KeyEvent { let type: String, code: UInt16, chars: String, time: Double, seen: Double, source: String }

/// 入力メソッドが使わずに戻したキー（doCommand）・入れた文字（insertText）も記録する
final class KeyTextView: NSTextView {
    static var passed: [String] = []
    override func doCommand(by selector: Selector) { Self.passed.append("doCommand \(selector)") }
    override func insertText(_ string: Any, replacementRange: NSRange) { Self.passed.append("insertText \(string)") }
}

@MainActor final class KeyWindow {
    static var shared: KeyWindow?
    let window: NSWindow, label = NSTextField(wrappingLabelWithString: "")
    var events: [KeyEvent] = []
    let original = TISCopyCurrentKeyboardInputSource().takeRetainedValue()

    static func sourceID() -> String {
        let s = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        guard let p = TISGetInputSourceProperty(s, kTISPropertyInputSourceID) else { return "?" }
        return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
    }

    init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 220), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "キーボードの試験"
        window.level = .floating
        label.font = .systemFont(ofSize: 15)
        label.frame = NSRect(x: 20, y: 90, width: 480, height: 110)
        let text = KeyTextView(frame: NSRect(x: 20, y: 20, width: 480, height: 50))
        window.contentView!.addSubview(label)
        window.contentView!.addSubview(text)
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged, .systemDefined]) { [weak self] e in
            let now = ProcessInfo.processInfo.systemUptime
            let name = [NSEvent.EventType.keyDown: "keyDown", .keyUp: "keyUp", .flagsChanged: "flagsChanged"][e.type] ?? "systemDefined"
            let key = e.type == .keyDown || e.type == .keyUp
            if key && e.isARepeat { return e }
            self?.events.append(KeyEvent(type: name, code: e.type == .systemDefined ? UInt16(truncatingIfNeeded: e.data1 >> 16) : e.keyCode,
                                         chars: key ? (e.characters ?? "").unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: " ") : "",
                                         time: e.timestamp, seen: now, source: KeyWindow.sourceID()))
            return e
        }
        NSApp.setActivationPolicy(.regular)
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(text)
        NSApp.activate(ignoringOtherApps: true)
    }
    var focused: Bool { NSApp.isActive && window.isKeyWindow }
    func close() {
        TISSelectInputSource(original)
        window.orderOut(nil)
    }
}

extension Receiver {
    /// ウィンドウが前面にあるときだけ進む。20 秒待っても前面にならなければやめる
    func waitForFocus() async {
        for i in 0..<200 {
            if await MainActor.run(body: { KeyWindow.shared!.focused }) { return }
            if i == 10 {
                log("ウィンドウが前面に出るのを待っている")
                await show("このウィンドウをクリックしてください")
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        await MainActor.run { KeyWindow.shared!.close() }
        fail("試験のウィンドウが前面にないので止めた")
    }
    func show(_ s: String) async { await MainActor.run { KeyWindow.shared!.label.stringValue = s } }
    func openWindow() async {
        await MainActor.run { KeyWindow.shared = KeyWindow() }
        await show("キーボードの試験中です（1〜2 分）。\nほかのウィンドウに切り替えず、キーも打たずにお待ちください。")
        await waitForFocus()
        log("はじめの入力ソース: \(await MainActor.run { KeyWindow.sourceID() })")
    }
    func keys(_ usage: UInt32, _ count: UInt8, _ interval: UInt8) async throws -> [UInt32] {
        await waitForFocus()
        queue.sync { keyTimes = nil }
        try await send([7] + (0..<4).map { UInt8(truncatingIfNeeded: usage >> (8 * UInt32($0))) } + [count, interval])
        for _ in 0..<400 {
            try await Task.sleep(for: .milliseconds(20))
            if let k = queue.sync(execute: { keyTimes }) { return k }
            if await !MainActor.run(body: { KeyWindow.shared!.focused }) {
                try await send([0]); log("前面から外れたので止めた"); await waitForFocus(); return []
            }
        }
        return []
    }
    func special() async throws {
        let list: [(String, UInt32)] = [("F13", 0x68), ("F16", 0x6b), ("F17", 0x6c), ("F18", 0x6d), ("F19", 0x6e), ("F20", 0x6f), ("F21", 0x70), ("F24", 0x73),
                                        ("英数 LANG2", 0x91), ("かな LANG1", 0x90), ("英数 LANG2", 0x91), ("かな LANG1", 0x90)]
        for (name, id) in list {
            await MainActor.run { KeyWindow.shared!.events = []; KeyTextView.passed = [] }
            _ = try await keys(7 << 16 | id, 1, 10)
            try await Task.sleep(for: .milliseconds(350))
            let (e, p, src) = await MainActor.run { (KeyWindow.shared!.events, KeyTextView.passed, KeyWindow.sourceID()) }
            log("\(name)（HID 0x\(String(id, radix: 16))）: " + (e.isEmpty ? "届かない" : e.map { "\($0.type) \($0.code) \($0.chars)" }.joined(separator: " / "))
                + "｜入力欄: \(p.isEmpty ? "なし" : p.joined(separator: ", "))｜入力ソース \(src)")
        }
    }
    /// 時計合わせ: 音声の「届いた時刻 − キーボードの時刻」の最小値
    func base() -> Double? { queue.sync { packets.filter { !$0.isEnd }.map { $0.arrival - Double($0.uptime) / 1000 }.min() } }
    func latency(_ mode: String, _ bursts: Int, csv: String) async throws {
        let op: UInt8 = mode == "mic" ? 1 : 2
        func calibrate() async throws -> Double { _ = try await record(2, 3); return base()! }
        let before = try await calibrate()
        if mode != "none" { queue.sync { packets = [] }; try await send([op]) }
        var rows: [(UInt32, Double, Double)] = [], lost = 0
        for _ in 0..<bursts {
            await MainActor.run { KeyWindow.shared!.events = [] }
            let at = try await keys(7 << 16 | 0x6d, 10, 10)
            try await Task.sleep(for: .milliseconds(200))
            let down = await MainActor.run { KeyWindow.shared!.events.filter { $0.type == "keyDown" && $0.code == 79 } }
            guard at.count == down.count else { lost += abs(at.count - down.count); continue }
            rows += zip(at, down).map { ($0, $1.time, $1.seen) }
        }
        if mode != "none" {
            try await send([0]); try await Task.sleep(for: .milliseconds(500))
            let (body, end) = queue.sync { (packets.filter { !$0.isEnd }, packets.last(where: \.isEnd)) }
            let b = body.map { $0.arrival - Double($0.uptime) / 1000 }, m = b.min()!
            log(String(format: "  音声 %d / %d・遅れの揺れ 中央 %.1f 99%% %.1f 最大 %.1f ms", body.count, end.map { Int($0.seq) } ?? -1,
                       percentile(b, 0.5) * 1000 - m * 1000, percentile(b, 0.99) * 1000 - m * 1000, (b.max()! - m) * 1000))
        }
        let after = try await calibrate()
        let t0 = rows.first?.0 ?? 0, span = max(1, Double((rows.last?.0 ?? 1) - t0))
        // 2 回の時計合わせの間を直線で補う
        let d = rows.map { ($0.1 - Double($0.0) / 1000 - (before + (after - before) * Double($0.0 - t0) / span)) * 1000 }
        let seen = rows.map { ($0.2 - $0.1) * 1000 }
        log(String(format: "  キー %d 回（数が合わない %d）: 遅れ 最小 %.1f 中央 %.1f 95%% %.1f 99%% %.1f 最大 %.1f ms（音声の最も速い 1 個を 0 とする）。アプリに渡るまで 中央 %.1f ms。時計のずれ %.2f ms",
                   d.count, lost, d.min() ?? .nan, percentile(d, 0.5), percentile(d, 0.95), percentile(d, 0.99), d.max() ?? .nan, percentile(seen, 0.5), (after - before) * 1000))
        try ("uptime_ms,delay_ms\n" + zip(rows, d).map { String(format: "%u,%.3f", $0.0, $1) }.joined(separator: "\n") + "\n").write(toFile: csv, atomically: true, encoding: .utf8)
    }
}
