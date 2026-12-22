import SwiftUI

/// The Mac tab for MacBox: a live view of the Mac screen with plain, VoiceOver-first buttons
/// for the Mac keys, the Mac trackpad and Mac VoiceOver. MacBox has no chat and no AI.
struct MacBoxView: View {
    @ObservedObject var session: VibeSession
    @ObservedObject private var jit = JITCoordinator.shared
    @StateObject private var previewDisplay = DisplayRouter()
    @State private var draft = ""
    @State private var showInstall = false
    @State private var showFullScreenMac = false
    @State private var showTrackpad = false
    @State private var voiceOverNote: String?
    @ObservedObject private var keys = MacKeyboardState.shared

    var body: some View {
        NavigationStack {
            ZStack {
                Desk.page.ignoresSafeArea()
                VStack(spacing: 0) {
                    statusCard
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 8)
                    macControls
                    statusNote
                    composer
                }
            }
            .navigationTitle("MacBox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Desk.tabBar, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .sheet(isPresented: $showInstall) { InstallView() }
            .sheet(isPresented: $keys.moreShortcuts) { MoreShortcutsView() }
            .fullScreenCover(isPresented: $showFullScreenMac, onDismiss: {
                // The big view takes the Mac's display layer while it is open. Give the
                // small square the layer back as soon as the big view is gone.
                previewDisplay.refresh()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { previewDisplay.refresh() }
            }) {
                FullScreenMacView()
            }
        }
    }

    // MARK: Status

    @ViewBuilder private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 12) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 14, height: 14)
                            .padding(.top, 6)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(session.macStatusText)
                                .font(.headline)
                                .foregroundStyle(Desk.text)
                            Text(session.macStatusDetail)
                                .font(.subheadline)
                                .foregroundStyle(Desk.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Mac status. \(session.macStatusText). \(session.macStatusDetail)")

                    if let error = session.errorNote {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(Desk.bad)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Problem. \(error)")
                    }
                }
                Spacer(minLength: 0)
                livePreview
            }

            if let progress = session.bootProgress {
                bootProgressView(progress)
            }

            statusActions
        }
        .padding(15)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Desk.hairline, lineWidth: 0.5))
    }

    private var statusColor: Color {
        if !session.jitReady { return Desk.warn }
        if !session.hasMachine { return Desk.warn }
        return session.agentReady ? Desk.good : Desk.accentLight
    }

    // MARK: Live Mac view and boot progress

    /// A small square live view of the Mac screen. Double tap to open it at full size.
    private var livePreview: some View {
        Button {
            showFullScreenMac = true
        } label: {
            VStack(spacing: 4) {
                BootDisplay(display: previewDisplay, role: .device)
                    .frame(width: 96, height: 96)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(session.agentReady ? Desk.good.opacity(0.75) : Desk.hairline, lineWidth: 1))
                Text(liveCaption)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(session.agentReady ? Desk.good : Desk.accentLight)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(liveAccessibilityLabel)
        .accessibilityHint("Shows the Mac screen. Double tap to open the full screen view of the Mac screen.")
        .accessibilityAddTraits(.isButton)
    }

    private var liveCaption: String {
        if !session.hasMachine { return "No Mac yet" }
        if session.agentReady { return "Live · Ready" }
        if session.bootProgress != nil || session.vmState == 1 || session.vmState == 3 || session.vmState == 4 { return "Live" }
        return "Mac stopped"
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

    private func bootProgressView(_ progress: Double) -> some View {
        let percent = progress >= 0.999 ? 100 : min(99, Int(progress * 100))
        let stage = session.bootStageText ?? "Starting the Mac."
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Booting the Mac")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Desk.text)
                Spacer(minLength: 0)
                Text("\(percent)%")
                    .font(.footnote.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(Desk.accentLight)
            }
            DeskBar(fraction: progress, height: 10)
            Text(stage)
                .font(.caption)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mac boot progress")
        .accessibilityValue("\(percent) percent. \(stage)")
        .accessibilityAddTraits(.updatesFrequently)
    }

    @ViewBuilder private var statusActions: some View {
        if !session.jitReady {
            // JIT turned on: say so at once and stay usable while the slow steps run off the main thread.
            if jit.starting || jit.busy {
                Text(jit.status ?? "JIT is starting.")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Desk.dim)
                    .accessibilityLabel(jit.status ?? "JIT is starting.")
            } else {
                Button("Turn On JIT") { jit.enable() }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .accessibilityHint("Turns JIT on. The Mac needs JIT to run.")
            }
        } else if !session.hasMachine {
            Button("Install macOS") { showInstall = true }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityHint("Opens the macOS installer. This is a large download.")
        } else if !session.agentReady {
            HStack(spacing: 10) {
                if session.vmState == 0 || session.vmState == 2 {
                    Button("Start Mac") { session.startMac() }
                        .buttonStyle(VibeButtonStyle(compact: true))
                        .accessibilityHint("Starts the hidden Mac.")
                } else {
                    Button("Wake Mac helper") { session.wakeAgent() }
                        .buttonStyle(VibeButtonStyle(compact: true))
                        .accessibilityHint("Tries again to install or wake the helper inside the Mac.")
                    Button("Stop Mac") { session.stopMac() }
                        .buttonStyle(VibeButtonStyle(compact: true))
                        .accessibilityHint("Stops the hidden Mac.")
                }
            }
        }
    }

    // MARK: Mac controls

    /// Buttons for the Mac keyboard, the Mac trackpad and Mac VoiceOver. Plain buttons, so iPhone
    /// VoiceOver reads them clearly.
    private var macControls: some View {
        VStack(spacing: 8) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                Button {
                    openMacKeys()
                } label: {
                    controlLabel("Mac keys")
                }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityLabel("Open Mac keys")
                .accessibilityHint("Opens the iPhone keyboard with the Mac key row. Type your text, then tap Return or Type to send it to the Mac.")

                Button {
                    pressReturnInMac()
                } label: {
                    controlLabel("Press Return")
                }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityLabel("Press Return")
                .accessibilityHint("Presses the Return key in the Mac")

                Button {
                    showTrackpad = true
                } label: {
                    controlLabel("Mac trackpad")
                }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityLabel("Open Mac trackpad")
                .accessibilityHint("Opens a trackpad for the Mac with the Mac VoiceOver key.")

                Button {
                    setVoiceOver(true)
                } label: {
                    controlLabel("Turn on VoiceOver in the Mac")
                }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityLabel("Turn on VoiceOver in the Mac")
                .accessibilityHint("Turns on VoiceOver inside the Mac through the Mac helper and pauses the automatic setup driver. No AI is used.")

                Button {
                    setVoiceOver(false)
                } label: {
                    controlLabel("Turn off VoiceOver in the Mac")
                }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityLabel("Turn off VoiceOver in the Mac")
                .accessibilityHint("Turns off VoiceOver inside the Mac through the Mac helper. No AI is used.")
            }
            Text(voiceOverLine)
                .font(.caption.weight(.semibold))
                .foregroundStyle(session.macVoiceOverOn ? Desk.accentLight : Desk.dim)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(voiceOverLine)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private var voiceOverLine: String {
        if let voiceOverNote { return voiceOverNote }
        return session.macVoiceOverOn ? "Mac VoiceOver is on. The automatic setup driver is paused." : "Mac VoiceOver is off."
    }

    private func controlLabel(_ text: String) -> some View {
        Text(text)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(.center)
    }

    private func setVoiceOver(_ on: Bool) {
        voiceOverNote = on ? "Turning on VoiceOver in the Mac." : "Turning off VoiceOver in the Mac."
        UIAccessibility.post(notification: .announcement, argument: voiceOverNote)
        Task { @MainActor in
            let line = await session.setMacVoiceOver(on)
            voiceOverNote = line
            UIAccessibility.post(notification: .announcement, argument: line)
        }
    }

    private func openMacKeys() {
        guard session.vmState == 1 else {
            UIAccessibility.post(notification: .announcement, argument: "The Mac is not running.")
            return
        }
        keys.setMacMode(true)
        keys.requestFocus()
    }

    /// Press Return: a real Return key press in the Mac with no text and without opening the
    /// iPhone keyboard. The key goes to the Mac's own virtual USB keyboard device, so it does
    /// not need focus in the Mac text box or on the Mac screen. Setup Assistant accepts it on
    /// its "Use English as the main language? Press the Return key" screen.
    private func pressReturnInMac() {
        keys.sendReturn()
    }

    // MARK: Status note

    /// The last short status line from the Mac, spoken and shown in plain words.
    @ViewBuilder private var statusNote: some View {
        if let note = session.bootNote, note != session.errorNote, session.vmState == 1 || session.vmState == 3 || session.vmState == 4 {
            Text(note)
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
                .accessibilityLabel(note)
        }
    }

    // MARK: Mac text box

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            MacComposerField(text: $draft, onType: sendMacType, onReturn: sendMacReturn)
                .frame(minHeight: 24)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Desk.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Desk.hairline, lineWidth: 1))
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(Desk.tabBar.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Desk.hairline).frame(height: 0.5) }
        .sheet(isPresented: $showTrackpad) {
            MacTrackpadPanel(session: session)
                .presentationDetents([.large])
        }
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

/// The whole Mac screen, live, at full size. Tapping the small square opens it. Close it with the
/// Close button, a swipe down, or the VoiceOver escape gesture (two-finger scrub).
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
