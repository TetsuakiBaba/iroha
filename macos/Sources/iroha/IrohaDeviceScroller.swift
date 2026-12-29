import AppKit
import IrohaCore

/// 専用デバイスのスクロールを、トラックパッドと同じ形のイベント（ピクセル単位・始まりと終わり・慣性）で画面に出す
/// （2026-12-27）。量の計算は `IrohaDeviceScroll`。HID のマウスとして 1 目盛りずつ回す方法では、遅いときに飛んで見えた。
///
/// - イベントを送るのでアクセシビリティの許可が要る。無ければ機器に「出せない」と知らせ、機器が HID の目盛りで回す
/// - 向きは macOS の「ナチュラルなスクロール」に従う（HID と違い、送ったイベントは macOS が反転しない）
/// - スクロールするのは、ほかのマウスと同じくポインタの下のウィンドウ
final class IrohaDeviceScroller: NSObject {
    /// 慣性が続いているかが変わった
    var onGliding: ((Bool) -> Void)?

    static var isAvailable: Bool { AXIsProcessTrusted() }

    private var scroll = IrohaDeviceScroll()
    private var link: CADisplayLink?
    private var activity: NSObjectProtocol?
    private var gliding = false
    private var isNatural = true

    func receive(_ packet: IrohaDeviceScrollPacket) {
        guard scroll.receive(packet, at: CACurrentMediaTime()) else { return }
        isNatural = UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
        start()
    }

    /// 切断・設定を切ったとき
    func cancel() {
        for phase in [IrohaDeviceScrollPacket.Phase.end, .brake] {
            _ = scroll.receive(IrohaDeviceScrollPacket(phase: phase), at: CACurrentMediaTime())
        }
    }

    private func start() {
        // 前の動きを終えないうちに次が始まることもあるので、作り直す（ポインタのある画面の更新に合わせる）
        link?.invalidate()
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        else { return }
        let link = screen.displayLink(target: self, selector: #selector(frame))
        link.add(to: .main, forMode: .common)
        self.link = link
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "scroll")
        }
    }

    @objc private func frame(_ link: CADisplayLink) {
        for step in scroll.frame(at: CACurrentMediaTime()) { post(step) }
        if scroll.isGliding != gliding {
            gliding = scroll.isGliding
            onGliding?(gliding)
        }
        guard !scroll.isActive else { return }
        link.invalidate()
        self.link = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func post(_ step: IrohaDeviceScroll.Step) {
        // 下に動かしたら中身も下へ = 正の量（ナチュラル）。右も同じ
        let amount = Int32(clamping: isNatural ? step.pixels : -step.pixels)
        let horizontal = scroll.isHorizontal
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: horizontal ? 0 : amount,
            wheel2: horizontal ? amount : 0, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        // 横では付けない: 付けると、ブラウザがトラックパッドの 2 本指と同じに扱い、「戻る」「進む」になる
        if !horizontal {
            let (scroll, momentum): (CGScrollPhase?, CGMomentumScrollPhase) = switch step.phase {
            case .began: (.began, .none)
            case .changed: (.changed, .none)
            case .ended: (.ended, .none)
            case .momentumBegan: (nil, .begin)
            case .momentumChanged: (nil, .continuous)
            case .momentumEnded: (nil, .end)
            }
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(scroll?.rawValue ?? 0))
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
        } else if step.pixels == 0 {
            return
        }
        event.post(tap: .cgSessionEventTap)
    }
}
