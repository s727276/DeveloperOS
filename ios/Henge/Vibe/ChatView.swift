import SwiftUI

/// The one screen that matters: a VoiceOver-first chat with the hidden Mac's agent.
struct ChatView: View {
    @ObservedObject var session: VibeSession
    @ObservedObject private var jit = JITCoordinator.shared
    @StateObject private var previewDisplay = DisplayRouter()
    @State private var draft = ""
    @State private var showInstall = false
    @State private var showFullScreenMac = false
    @State private var handoffNote: String?
    @State private var showTrackpad = false
    @State private var stashedDraft = ""
    @ObservedObject private var keys = MacKeyboardState.shared

    private let quickPrompts = ["Install Homebrew", "Build a tip calculator for iPhone", "Make a notes app for iPhone"]

    var body: some View {
        NavigationStack {
            ZStack {
                Desk.page.ignoresSafeArea()
                VStack(spacing: 0) {
                    statusCard
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 8)
                    if let request = session.pendingApproval {
                        approvalCard(request)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 8)
                    }
                    macControls
                    conversation
                    composer
                }
            }
            .navigationTitle("Developer OS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Desk.tabBar, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .sheet(isPresented: $showInstall) { InstallView() }
            .sheet(isPresented: $keys.moreShortcuts) { MoreShortcutsView() }
            .onChange(of: keys.macMode) { on in
                if on {
                    stashedDraft = draft
                    draft = ""
                    UIAccessibility.post(notification: .announcement, argument: "Mac keyboard on. Type your text, then tap Return or Type.")
                } else {
                    if !stashedDraft.isEmpty {
                        draft = stashedDraft
                        stashedDraft = ""
                    }
                    keys.releaseVoiceOverKey(silent: true)
                    UIAccessibility.post(notification: .announcement, argument: "Chat keyboard on. Text goes to the chat.")
                }
            }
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

            if let ipa = session.builtIPA {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Unsigned IPA ready: \(ipa.lastPathComponent)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Desk.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open in Red Store") {
                        let note = VibeRedStore.handOff(ipa: ipa)
                        handoffNote = note
                        UIAccessibility.post(notification: .announcement, argument: note)
                    }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .accessibilityLabel("Open in Red Store")
                    .accessibilityHint("Hands the unsigned IPA to Red Store so you can sign and install it. Red Store keeps your Apple ID and signing.")
                    if let handoffNote {
                        Text(handoffNote)
                            .font(.footnote)
                            .foregroundStyle(Desk.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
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

    /// A small square live view of the Mac screen, above the chat. The agent sets up and uses the
    /// Mac in it; the chat stays usable below.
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
        .accessibilityHint("Shows the Mac screen while the agent sets up and uses the Mac. Double tap to open the full screen view of the Mac screen.")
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
        if session.agentReady { return "Live Mac screen. The agent is ready on the Mac." }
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

    /// The agent asks before it installs a tool on the Mac. Approve or deny with one button.
    private func approvalCard(_ request: VibeInstallRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Install \(request.name)?")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Desk.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(request.purpose)
                .font(.footnote)
                .foregroundStyle(Desk.text)
                .fixedSize(horizontal: false, vertical: true)
            if !request.command.isEmpty {
                Text(request.command)
                    .font(.caption.monospaced())
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Command: \(request.command)")
            }
            HStack(spacing: 10) {
                Button("Approve install") { session.answerApproval(true) }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .accessibilityLabel("Approve install of \(request.name)")
                    .accessibilityHint("Lets the agent install \(request.name) on the Mac.")
                Button("Deny") { session.answerApproval(false) }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .accessibilityLabel("Deny install of \(request.name)")
                    .accessibilityHint("The agent will not install \(request.name).")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Desk.warn.opacity(0.7), lineWidth: 1))
    }

    // MARK: Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if session.messages.count <= 1 {
                        quickStart
                    }
                    ForEach(session.messages) { message in
                        MessageBubble(message: message)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: session.messages.count) { _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private var quickStart: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What should we build?")
                .font(.title2.weight(.bold))
                .foregroundStyle(Desk.text)
            Text("A real macOS environment for AI agents for vibe coding.")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Desk.accentLight)
            Text("Tap a suggestion, or type your own prompt below.")
                .font(.body)
                .foregroundStyle(Desk.dim)
            ForEach(quickPrompts, id: \.self) { prompt in
                Button {
                    session.send(prompt)
                } label: {
                    HStack {
                        Text(prompt).font(.body.weight(.semibold)).multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "arrow.up.right").accessibilityHidden(true)
                    }
                }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityLabel("Try this prompt: \(prompt)")
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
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
                    showTrackpad = true
                } label: {
                    controlLabel("Mac trackpad")
                }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityLabel("Open Mac trackpad")
                .accessibilityHint("Opens a trackpad for the Mac with the Mac VoiceOver key.")

                Button {
                    session.send("turn on VoiceOver in the Mac")
                } label: {
                    controlLabel("Turn on VoiceOver in the Mac")
                }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityLabel("Turn on VoiceOver in the Mac")
                .accessibilityHint("Handled on this iPhone with no model and no key. Turns on VoiceOver inside the Mac and pauses the automatic setup driver.")

                Button {
                    session.send("turn off VoiceOver in the Mac")
                } label: {
                    controlLabel("Turn off VoiceOver in the Mac")
                }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityLabel("Turn off VoiceOver in the Mac")
                .accessibilityHint("Handled on this iPhone with no model and no key. Turns off VoiceOver inside the Mac.")
            }
            Text(session.macVoiceOverOn ? "Mac VoiceOver is on. The automatic setup driver is paused." : "Mac VoiceOver is off.")
                .font(.caption.weight(.semibold))
                .foregroundStyle(session.macVoiceOverOn ? Desk.accentLight : Desk.dim)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private func controlLabel(_ text: String) -> some View {
        Text(text)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(.center)
    }

    private func openMacKeys() {
        guard session.vmState == 1 else {
            UIAccessibility.post(notification: .announcement, argument: "The Mac is not running.")
            return
        }
        keys.setMacMode(true)
        keys.requestFocus()
    }

    // MARK: Composer

    private var composer: some View {
        VStack(spacing: 8) {
            if keys.macMode {
                HStack(spacing: 8) {
                    Text("Mac keyboard on. Type your text, then tap Return or Type.")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Desk.accentLight)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Chat typing") { keys.setMacMode(false) }
                        .buttonStyle(VibeButtonStyle(compact: true))
                        .frame(width: 120)
                        .accessibilityLabel("Back to chat typing")
                        .accessibilityHint("Switches the keyboard back to the chat box.")
                }
            }
            if session.busy || session.planning {
                HStack(spacing: 10) {
                    ProgressView().tint(Desk.accentLight)
                    Text(session.planning ? "Planning on this iPhone." : "The agent is working.")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Desk.text)
                    Spacer()
                    Button("Stop") { session.stopCurrentTask() }
                        .buttonStyle(VibeButtonStyle(compact: true))
                        .frame(width: 120)
                        .accessibilityLabel("Stop the current task")
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                MacComposerField(text: $draft, placeholder: "Tell the agent what to build", onSubmit: sendDraft,
                                 onType: sendMacType, onReturn: sendMacReturn)
                    .frame(minHeight: 24)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Desk.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Desk.hairline, lineWidth: 1))
                Button(action: sendDraft) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(canSendDraft ? Color.white : Desk.dim)
                        .frame(width: 56, height: 56)
                        .background(canSendDraft ? Desk.accent : Desk.raised, in: Circle())
                }
                .disabled(!canSendDraft)
                .accessibilityLabel("Send prompt")
                .accessibilityHint(canSendDraft ? "Sends your prompt to the agent." : "Type a prompt first, or wait for the current task to finish.")
            }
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

    private var canSendDraft: Bool {
        !keys.macMode && session.canSend && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func sendDraft() {
        guard canSendDraft else { return }
        let text = draft
        draft = ""
        session.send(text)
    }

    // MARK: Mac keyboard: Type and Return (1.6.0)

    /// The Type key: sends the text box into the Mac with no Return. The box clears after it and
    /// the spoken line comes when the last character has been typed (1.7.2).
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
    /// spoken line comes when typing is done (1.7.2).
    private func sendMacReturn() {
        let text = draft
        let withReturn = VibeSettings.returnSendsLineBreak
        if text.isEmpty {
            if withReturn {
                // No text: Return alone goes to the Mac, as on a real keyboard.
                keys.send(key: Keys.returnKey, keyLabel: "Return")
            } else {
                UIAccessibility.post(notification: .announcement, argument: "Type some text first.")
            }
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

private struct MessageBubble: View {
    let message: VibeMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 36) }
            bubble
            if message.role == .agent { Spacer(minLength: 18) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message.spokenLabel)
    }

    @ViewBuilder private var bubble: some View {
        if message.role == .user {
            Text(message.text)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Desk.accent, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if message.kind == .command || message.kind == .output {
                    Text(message.kind == .command ? "COMMAND" : "OUTPUT")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Desk.faint)
                }
                Text(shownText)
                    .font(font)
                    .foregroundStyle(color)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Desk.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(border, lineWidth: 1))
        }
    }

    private var shownText: String {
        if message.kind == .output, message.text.count > 1200 {
            return String(message.text.prefix(1200)) + "\n... cut here ..."
        }
        return message.text
    }

    private var font: Font {
        switch message.kind {
        case .command: return .callout.monospaced()
        case .output: return .footnote.monospaced()
        case .error: return .body
        default: return .title3
        }
    }

    private var color: Color {
        switch message.kind {
        case .error: return Desk.bad
        case .command, .output: return Desk.dim
        default: return Desk.text
        }
    }

    private var border: Color {
        switch message.kind {
        case .result: return Desk.accent.opacity(0.7)
        case .error: return Desk.bad.opacity(0.6)
        default: return Desk.hairline
        }
    }
}
