import SwiftUI

/// The live Mac screen as a Magic Trackpad, for the Mac screen rectangle at the top of the Mac
/// tab. It is the same surface as Henge's: the engine shows it to the Mac as a Magic Trackpad 2,
/// so the Mac's own multitouch engine sees the fingers: one finger moves the pointer, tap clicks,
/// two-finger tap right-clicks, two-finger drag scrolls, double tap and move drags.
///
/// With VoiceOver on it is a direct touch area: double tap the "Mac screen trackpad" element to
/// start, then every gesture goes straight to the Mac while VoiceOver stays on. The VoiceOver
/// escape gesture (two-finger scrub) leaves the screen and returns focus to the Mac text box.
/// The rotor actions switch to VoiceOver exploring the Mac controls, or leave the screen.
struct MacScreenTrackpadSurface: View {
    /// The saved trackpad color name from Settings. Teal by default.
    let colorTitle: String
    /// Called when the user switches to VoiceOver exploring the Mac controls.
    var onExplore: () -> Void
    /// Called when the user leaves the screen direct touch area.
    var onLeave: () -> Void

    var body: some View {
        Trackpad(forceClicks: true, doubleTapDrag: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Mac screen trackpad")
            .accessibilityValue("Trackpad color \(colorTitle)")
            .accessibilityHint("The Mac screen is the trackpad. Double tap to start. One finger moves the Mac pointer. Tap to click. Two-finger tap right-clicks. Two-finger drag scrolls. Double tap and move to drag. Modifiers held on the Mac tab stay down while you touch the screen, so Control and Option with a gesture work as Mac VoiceOver commands. To switch to VoiceOver exploring the Mac controls, choose Explore Mac elements in the rotor actions. To leave the screen, use the VoiceOver escape gesture, two-finger scrub, or choose Go to Mac text box. Focus goes to the Mac text box.")
            .accessibilityDirectTouch(options: [.silentOnTouch, .requiresActivation])
            .accessibilityAction(.escape) { onLeave() }
            .accessibilityAction(named: Text("Explore Mac elements")) { onExplore() }
            .accessibilityAction(named: Text("Go to Mac text box")) { onLeave() }
    }
}
