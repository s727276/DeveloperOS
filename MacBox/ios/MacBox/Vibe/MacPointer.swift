import Foundation
import CoreGraphics

/// Moves the Mac's pointer to a place on its screen and clicks it. Coordinates are guest display
/// pixels. Used by a tap on the web remote picture and a double tap on a VoiceOver element on the
/// Mac screen. It never reads or describes the Mac screen and never runs on its own.
@MainActor
enum MacPointer {
    static func click(point: CGPoint, displayWidth: Int, displayHeight: Int, button: Int32 = 0) async {
        let targetX = Int32(max(0, min(CGFloat(displayWidth - 1), point.x)))
        let targetY = Int32(max(0, min(CGFloat(displayHeight - 1), point.y)))
        var px: Int32 = 0, py: Int32 = 0
        for _ in 0..<2500 {
            guard henge_vm_pointer(&px, &py) == 0 else { break }
            let dx = targetX - px, dy = targetY - py
            if abs(dx) < 3 && abs(dy) < 3 { break }
            henge_vm_mouse_move(max(-16, min(16, dx)), max(-16, min(16, dy)))
            try? await Task.sleep(nanoseconds: 8_000_000)
        }
        henge_vm_mouse_button(button, 1)
        try? await Task.sleep(nanoseconds: 120_000_000)
        henge_vm_mouse_button(button, 0)
    }
}
