import SwiftUI
import UIKit

/// The Mac trackpad, with the Mac VoiceOver key. The trackpad is the same surface as Henge's: the
/// engine shows it to the Mac as a Magic Trackpad. One finger tap clicks, a quick double tap holds
/// the button so moving drags. The Mac VoiceOver key holds Control and Option together so the
/// trackpad and the key row can drive the Mac's own VoiceOver. iPhone VoiceOver still works on
/// every button around the pad.
struct MacTrackpadPanel: View {
    @ObservedObject var session: VibeSession
    @ObservedObject private var keys = MacKeyboardState.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text(statusLine)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(session.macVoiceOverOn ? Desk.accentLight : Desk.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                voiceOverKeyButton
                trackpad
                HStack(spacing: 10) {
                    Button("Click") { click() }
                        .buttonStyle(VibeButtonStyle(compact: true))
                        .accessibilityLabel("Click in the Mac")
                        .accessibilityHint("Presses the left mouse button once where the Mac pointer is.")
                    Button("Close") { close() }
                        .buttonStyle(VibeButtonStyle(compact: true))
                        .accessibilityLabel("Close Mac trackpad")
                        .accessibilityHint("Closes the trackpad and lets go of the Mac VoiceOver key.")
                }
                Text("Move one finger on the pad to move the Mac pointer. Tap once to click. Double tap and move to drag. With iPhone VoiceOver on, touches on the pad go straight to the Mac; the buttons around the pad still work with iPhone VoiceOver.")
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .background(Desk.page.ignoresSafeArea())
            .navigationTitle("Mac trackpad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Desk.tabBar, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { close() }
                        .accessibilityLabel("Done with Mac trackpad")
                }
            }
            .onDisappear { keys.releaseVoiceOverKey(silent: true) }
        }
    }

    private var statusLine: String {
        if session.vmState != 1 { return "The Mac is not running." }
        if session.macVoiceOverOn { return "Mac VoiceOver is on. Automatic setup clicks are paused." }
        return "Mac VoiceOver is off. Use Turn on VoiceOver in the Mac on the Mac tab."
    }

    private var voiceOverKeyButton: some View {
        Button {
            keys.toggleVoiceOverKey()
        } label: {
            Text(keys.voiceOverKeyDown ? "Mac VoiceOver key, on" : "Mac VoiceOver key, off")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 60)
                .background(keys.voiceOverKeyDown ? Desk.accent : Desk.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(keys.voiceOverKeyDown ? "Mac VoiceOver key, on" : "Mac VoiceOver key, off")
        .accessibilityValue(keys.voiceOverKeyDown ? "Control and Option are held down in the Mac" : "Control and Option are not held down")
        .accessibilityHint("Double tap to turn the Mac VoiceOver key on or off. When on, Control and Option stay held down in the Mac.")
    }

    private var trackpad: some View {
        Trackpad(forceClicks: true, doubleTapDrag: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Desk.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Desk.hairline, lineWidth: 1))
            .accessibilityLabel("Mac trackpad")
            .accessibilityHint("Move one finger to move the Mac pointer. Tap to click. Double tap and move to drag.")
            .accessibilityDirectTouch(options: [.silentOnTouch])
    }

    private func click() {
        guard session.vmState == 1 else {
            UIAccessibility.post(notification: .announcement, argument: "The Mac is not running.")
            return
        }
        henge_vm_mouse_button(0, 1)
        henge_vm_mouse_button(0, 0)
        UIAccessibility.post(notification: .announcement, argument: "Clicked in the Mac.")
    }

    private func close() {
        keys.releaseVoiceOverKey(silent: true)
        dismiss()
    }
}
