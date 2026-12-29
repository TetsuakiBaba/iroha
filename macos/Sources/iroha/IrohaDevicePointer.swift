import CoreGraphics

/// 専用デバイスの 2 つのキーを同時に押したとき、ポインタを今ある画面の中央に移す（2026-12-29）。
/// 向けている方向と画面の中央を合わせるための操作で、向きの基準は機器が持つ（iroha_device/firmware/src/iroha_pointer.c）。
/// ふだんの動き・クリックは機器が HID のマウスとして送るので、ここは通らない
enum IrohaDevicePointer {
    static func moveToCenter() {
        guard let location = CGEvent(source: nil)?.location else { return }
        var display = CGMainDisplayID()
        var count: UInt32 = 0
        // ポインタのある画面が分からなければ、メインの画面にする
        if CGGetDisplaysWithPoint(location, 1, &display, &count) != .success || count == 0 { display = CGMainDisplayID() }
        let bounds = CGDisplayBounds(display)
        CGWarpMouseCursorPosition(CGPoint(x: bounds.midX, y: bounds.midY))
        // 移した直後は、マウスの動きが 0.25 秒ほど無視される。すぐに動かせるように戻す
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}
