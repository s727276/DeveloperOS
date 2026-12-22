import SwiftUI
import UIKit

/// The Mac trackpad, inline on the Mac tab, below the Mac screen and the Mac text box. It is the
/// same surface as Henge's: the engine shows it to the Mac as a Magic Trackpad. It is a VoiceOver
/// direct touch area: double tap the "Mac trackpad" element to start, then every gesture goes
/// straight to the Mac while VoiceOver stays on. The VoiceOver escape gesture (two-finger scrub)
/// leaves the trackpad and returns focus to the Mac text box above.
struct MacTrackpadArea: View {
    /// The saved trackpad color name from Settings. Teal by default.
    let colorName: String
    /// Called when the user leaves the trackpad direct touch area.
    var onLeave: () -> Void

    private var trackpadColor: VibeTrackpadColor { VibeTrackpadColor.named(colorName) }

    var body: some View {
        Trackpad(forceClicks: true, doubleTapDrag: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(trackpadColor.color, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Desk.hairline, lineWidth: 1))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Mac trackpad")
            .accessibilityValue("Trackpad color \(trackpadColor.title)")
            .accessibilityHint("Direct touch area. Double tap to start. One finger moves the Mac pointer. Tap to click. Two-finger tap right-clicks. Two-finger drag scrolls. Double tap and move to drag. To leave the trackpad, use the VoiceOver escape gesture: two-finger scrub. Focus goes to the Mac text box.")
            .accessibilityDirectTouch(options: [.silentOnTouch, .requiresActivation])
            .accessibilityAction(.escape) { onLeave() }
            .accessibilityAction(named: Text("Leave trackpad")) { onLeave() }
    }
}
