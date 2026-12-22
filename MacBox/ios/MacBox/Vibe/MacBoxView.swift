import SwiftUI

/// The Mac tab for MacBox: the live Mac screen is a wide rectangle across the top. Below it is
/// the Mac text box with Press Return and the shortcuts. Below that, on the same page, is the
/// Mac trackpad. The trackpad is a VoiceOver direct touch area. MacBox has no chat and no AI.
struct MacBoxView: View {
    @ObservedObject var session: VibeSession
    @ObservedObject private var jit = JITCoordinator.shared
    @StateObject private var previewDisplay = DisplayRouter()
    @State private var draft = ""
    @State private var showInstall = false
    @State private var showFullScreenMac = false
    @ObservedObject private var keys = MacKeyboardState.shared
    @AppStorage(VibeSettings.trackpadColorKey) private var trackpadColorName = VibeSettings.defaultTrackpadColorName
    @AccessibilityFocusState private var focusedField: FocusTarget?

    private enum FocusTarget: Hashable { case textField }

    var body: some View {
        NavigationStack {
            ZStack {
                Desk.page.ignoresSafeArea()
                VStack(spacing: 0) {
                    macDisplay
                    composer
                    MacTrackpadArea(colorName: trackpadColorName, onLeave: leaveTrackpad)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showInstall) { InstallView() }
            .sheet(isPresented: $keys.moreShortcuts) { MoreShortcutsView() }
            .fullScreenCover(isPresented: $showFullScreenMac, onDismiss: {
                // The big view takes the Mac's display layer while it is open. Give the
                // wide Mac screen the layer back as soon as the big view is gone.
                previewDisplay.refresh()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { previewDisplay.refresh() }
            }) {
                FullScreenMacView()
            }
        }
    }

    // MARK: Mac screen: wide, full width, at the top

    /// The live Mac screen as a wide rectangle across the top of the Mac tab, full width, just
    /// below the Dynamic Island. Double tap it to open the full size Mac screen. The status chip
    /// and the Mac buttons that fit the current state sit over the screen.
    private var macDisplay: some View {
        ZStack(alignment: .bottom) {
            Color.black
            BootDisplay(display: previewDisplay, role: .device)
                .aspectRatio(16.0 / 10.0, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { showFullScreenMac = true }
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(liveAccessibilityLabel)
                .accessibilityHint("Shows the Mac screen. Double tap to open the full screen view of the Mac screen.")
                .accessibilityAction { showFullScreenMac = true }
            displayOverlay
        }
        .aspectRatio(16.0 / 10.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .background(Color.black)
        .clipped()
    }

    private var displayOverlay: some View {
        VStack(alignment: .leading, spacing: 8) {
            statusChip
            Spacer(minLength: 0)
            statusActionsOverlay
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var statusChip: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)
            Text(statusChipText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Desk.text)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.62), in: Capsule())
        .overlay(Capsule().stroke(Desk.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(statusChipLabel)
    }

    private var statusChipText: String {
        if let progress = session.bootProgress {
            let percent = progress >= 0.999 ? 100 : min(99, Int(progress * 100))
            return "\(session.macStatusText) · \(percent)%"
        }
        return session.macStatusText
    }

    private var statusChipLabel: String {
        var parts = ["Mac status", session.macStatusText, session.macStatusDetail]
        if let progress = session.bootProgress {
            let percent = progress >= 0.999 ? 100 : min(99, Int(progress * 100))
            parts.append("\(percent) percent")
            if let stage = session.bootStageText { parts.append(stage) }
        }
        if let error = session.errorNote { parts.append("Problem. \(error)") }
        if let note = session.bootNote, note != session.errorNote, session.vmState == 1 || session.vmState == 3 || session.vmState == 4 {
            parts.append(note)
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ". ") + "."
    }

    private var statusColor: Color {
        if !session.jitReady { return Desk.warn }
        if !session.hasMachine { return Desk.warn }
        return session.agentReady ? Desk.good : Desk.accentLight
    }

    private var liveAccessibilityLabel: String {
        if !session.hasMachine { return "Live Mac screen. No Mac is installed yet." }
        if session.agentReady { return "Live Mac screen. The Mac helper is ready." }
        if let progress = session.bootProgress {
            let percent = progress >= 0.999 ? 100 : min(99, Int(progress * 100))
            return "Live Mac screen. The Mac is starting, \(percent) percent."
        }
        if session.vmState == 1 || session.vmState == 3 || session.vmState == 4 {
            return "Live Mac screen. The Mac is starting."
        }
        return "Live Mac screen. The Mac is stopped."
    }

    /// The Mac buttons that fit the current state, over the bottom of the Mac screen. They use
    /// the card color, not the red action style.
    @ViewBuilder private var statusActionsOverlay: some View {
        if !session.jitReady {
            // JIT turned on: say so at once and stay usable while the slow steps run off the main thread.
            if jit.starting || jit.busy {
                overlayPill(jit.status ?? "JIT is starting.")
            } else {
                overlayButton("Turn On JIT", hint: "Turns JIT on. The Mac needs JIT to run.") { jit.enable() }
            }
        } else if !session.hasMachine {
            overlayButton("Install macOS", hint: "Opens the macOS installer. This is a large download.") { showInstall = true }
        } else if !session.agentReady {
            HStack(spacing: 8) {
                if session.vmState == 0 || session.vmState == 2 {
                    overlayButton("Start Mac", hint: "Starts the hidden Mac.") { session.startMac() }
                } else {
                    overlayButton("Wake Mac helper", hint: "Tries again to install or wake the helper inside the Mac.") { session.wakeAgent() }
                    overlayButton("Stop Mac", hint: "Stops the hidden Mac.") { session.stopMac() }
                }
            }
        }
    }

    private func overlayButton(_ title: String, hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Desk.text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Desk.raised.opacity(0.94), in: Capsule())
                .overlay(Capsule().stroke(Desk.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(hint)
    }

    private func overlayPill(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Desk.text)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.black.opacity(0.62), in: Capsule())
            .accessibilityLabel(text)
    }

    // MARK: Mac text box, Press Return and the shortcuts

    private var composer: some View {
        VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                MacComposerField(text: $draft, onType: sendMacType, onReturn: sendMacReturn)
                    .frame(minHeight: 26)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Desk.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Desk.hairline, lineWidth: 1))
                    .accessibilityFocused($focusedField, equals: .textField)

                Button {
                    pressReturnInMac()
                } label: {
                    Text("Press Return")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Desk.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 46)
                        .background(Desk.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Desk.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Press Return")
                .accessibilityHint("Presses the Return key in the Mac")
            }
            shortcutsRail
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    /// The common Mac shortcuts, next to the Mac text box, plus More shortcuts.
    private var shortcutsRail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(MacShortcut.common) { shortcut in
                    Button {
                        keys.send(key: shortcut.key, modifiers: shortcut.modifiers, keyLabel: shortcut.keyLabel)
                    } label: {
                        shortcutChip(shortcut.title)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(shortcut.spoken)
                    .accessibilityHint("Sends \(shortcut.spoken) to the Mac.")
                }
                Button {
                    keys.moreShortcuts = true
                } label: {
                    shortcutChip("More shortcuts…")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("More shortcuts")
                .accessibilityHint("Opens a list where you pick modifiers and then any key to send to the Mac.")
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 40)
    }

    private func shortcutChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(Desk.text)
            .padding(.horizontal, 12)
            .frame(minWidth: 56, minHeight: 40)
            .background(Desk.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// Press Return: a real Return key press in the Mac with no text and without opening the
    /// iPhone keyboard. The key goes to the Mac's own virtual USB keyboard device, so it does
    /// not need focus in the Mac text box or on the Mac screen. Setup Assistant accepts it on
    /// its "Use English as the main language? Press the Return key" screen.
    private func pressReturnInMac() {
        keys.sendReturn()
    }

    /// Leaves the trackpad direct touch area: moves VoiceOver focus to the Mac text box above.
    private func leaveTrackpad() {
        focusedField = .textField
        UIAccessibility.post(notification: .announcement, argument: "Trackpad off. Focus is on the Mac text box.")
    }

    // MARK: Mac keyboard: Type and Return

    /// The Type key: sends the text box into the Mac with no Return. The box clears after it and
    /// the spoken line comes when the last character has been typed.
    private func sendMacType() {
        let text = draft
        guard !text.isEmpty else {
            UIAccessibility.post(notification: .announcement, argument: "Type some text first.")
            return
        }
        guard keys.sendText(text, pressReturnAfter: false, completion: {
            UIAccessibility.post(notification: .announcement, argument: "Typed into the Mac.")
        }) else { return }
        draft = ""
    }

    /// The Return key: sends the text box into the Mac, then presses Return in the Mac once when
    /// the Settings switch "Return key sends line breaks" is on. The box clears after it and the
    /// spoken line comes when typing is done. With an empty box it always presses Return alone
    /// in the Mac as a real key, whatever the switch says.
    private func sendMacReturn() {
        let text = draft
        let withReturn = VibeSettings.returnSendsLineBreak
        if text.isEmpty {
            // No text: a real Return key press goes to the Mac, as on a real keyboard.
            keys.sendReturn()
            return
        }
        guard keys.sendText(text, pressReturnAfter: withReturn, completion: {
            UIAccessibility.post(notification: .announcement,
                                 argument: withReturn ? "Typed into the Mac and pressed Return." : "Typed into the Mac.")
        }) else { return }
        draft = ""
    }
}

/// The whole Mac screen, live, at full size. Tapping the wide Mac screen opens it. Close it with
/// the Close button, a swipe down, or the VoiceOver escape gesture (two-finger scrub).
private struct FullScreenMacView: View {
    @StateObject private var display = DisplayRouter()
    @Environment(\.dismiss) private var dismiss
    @State private var dragDistance: CGFloat = 0
    @AccessibilityFocusState private var closeFocused: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            BootDisplay(display: display, role: .device)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            Button {
                dismiss()
            } label: {
                Label("Close", systemImage: "xmark.circle.fill")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.black.opacity(0.65), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.5), lineWidth: 1))
            }
            .accessibilityLabel("Close full screen Mac view")
            .accessibilityHint("Double tap to close. You can also swipe down, or use the VoiceOver escape gesture.")
            .accessibilityFocused($closeFocused)
            .padding(.top, 12)
            .padding(.trailing, 16)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 30)
                .onChanged { value in dragDistance = max(0, value.translation.height) }
                .onEnded { value in
                    let down = value.translation.height > 90 || value.predictedEndTranslation.height > 180
                    if down { dismiss() }
                    dragDistance = 0
                }
        )
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Full screen Mac screen. Close button.")
        .accessibilityAction(.escape) { dismiss() }
        .onAppear {
            UIAccessibility.post(notification: .screenChanged, argument: nil)
            closeFocused = true
        }
    }
}
