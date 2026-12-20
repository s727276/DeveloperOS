import SwiftUI

/// The one screen that matters: a VoiceOver-first chat with the hidden Mac's agent.
struct ChatView: View {
    @ObservedObject var session: VibeSession
    @ObservedObject private var jit = JITCoordinator.shared
    @StateObject private var previewDisplay = DisplayRouter()
    @State private var draft = ""
    @State private var showInstall = false
    @State private var showFullScreenMac = false
    @State private var showSetupHelp = false
    @State private var handoffNote: String?
    @FocusState private var inputFocused: Bool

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
                    conversation
                    composer
                }
            }
            .navigationTitle("Developer OS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Desk.tabBar, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .sheet(isPresented: $showInstall) { InstallView() }
            .sheet(isPresented: $showSetupHelp) { SetupHelpSheet(session: session) }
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

            Button(session.macTouchActive ? "Stop Mac touch" : "Start Mac touch") {
                if session.macTouchActive { session.stopMacTouch() } else { session.startMacTouch() }
            }
            .buttonStyle(VibeButtonStyle(compact: true))
            .accessibilityLabel(session.macTouchActive ? "Stop Mac touch" : "Start Mac touch")
            .accessibilityHint(session.macTouchActive
                ? "Stops Mac touch. Automatic setup clicks will continue when the Mac is at setup."
                : "Starts Mac touch. The Mac screen becomes a list of items. Swipe right for the next item, then double tap to choose it.")

            Button("Setup help") {
                showSetupHelp = true
                session.setupReadAgain()
            }
            .buttonStyle(VibeButtonStyle(compact: true))
            .accessibilityLabel("Setup help")
            .accessibilityHint("Opens Setup help. It reads the Mac setup step and shows numbered choices, Next and Back.")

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
            Button("Turn On JIT") { jit.enable() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityHint("Opens the JIT setup screen. The Mac needs JIT to run.")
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

    // MARK: Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if session.macTouchActive {
                        MacTouchPanel(session: session)
                    }
                    if !session.macTouchActive, session.setupActive || session.setupNeedsYou || session.setupScreen != nil {
                        SetupHelpPanel(session: session)
                    }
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

    // MARK: Composer

    private var composer: some View {
        VStack(spacing: 8) {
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
                TextField("Tell the agent what to build", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .font(.title3)
                    .foregroundStyle(Desk.text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Desk.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Desk.hairline, lineWidth: 1))
                    .focused($inputFocused)
                    .submitLabel(.send)
                    .onSubmit { sendDraft() }
                    .accessibilityLabel("Prompt")
                    .accessibilityHint("Type or dictate what you want the agent to build or install.")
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
    }

    private var canSendDraft: Bool {
        session.canSend && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func sendDraft() {
        guard canSendDraft else { return }
        let text = draft
        draft = ""
        session.send(text)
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

/// Mac touch: the Mac screen as a flat list of real iOS accessibility elements. Swipe right or
/// left through the items; double-tap one to click it in the Mac at its own place.
private struct MacTouchPanel: View {
    @ObservedObject var session: VibeSession
    @AccessibilityFocusState private var focusedID: String?

    private var modeLine: String {
        session.touchSourceLine.isEmpty ? "Reading the Mac screen." : session.touchSourceLine
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mac touch")
                .font(.headline)
                .foregroundStyle(Desk.text)
            Text(modeLine)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Desk.accentLight)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(modeLine)
                .accessibilityAddTraits(.updatesFrequently)
            Text(session.touchAutoLine)
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(session.touchAutoLine)
            if session.touchActing {
                Text("Clicking that item in the Mac.")
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
            }
            if session.touchElements.isEmpty {
                Text("No items yet. Tap Read the Mac screen again.")
                    .font(.body)
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(session.touchElements) { element in
                    TouchRow(element: element) {
                        session.macTouchTap(element)
                    }
                    .accessibilityFocused($focusedID, equals: element.id)
                }
            }
            HStack(spacing: 10) {
                Button("Next") { session.macTouchNext() }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .accessibilityLabel("Next")
                    .accessibilityHint("Presses Return in the Mac, then reads the Mac again.")
                Button("Back") { session.macTouchBack() }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .accessibilityLabel("Back")
                    .accessibilityHint("Clicks the Back button in the Mac when there is one.")
            }
            Button("Read the Mac screen again") { session.macTouchReadAgain() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityLabel("Read the Mac screen again")
                .accessibilityHint("Reads the Mac again and speaks the new line.")
            Button("Stop Mac touch") { session.stopMacTouch() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityLabel("Stop Mac touch")
                .accessibilityHint("Stops Mac touch. Automatic setup clicks will continue when the Mac is at setup.")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Desk.accent.opacity(0.7), lineWidth: 1))
        .onChange(of: session.touchRevision) { _ in
            // Put VoiceOver on the first item of the new list after a read or a click.
            let first = session.touchElements.first { $0.actionable } ?? session.touchElements.first
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                focusedID = first?.id
            }
        }
    }
}

/// One element of the Mac screen. Actionable elements are an accessibility button with a default
/// action (double-tap) and no extra gesture; text lines read as plain text.
private struct TouchRow: View {
    let element: TouchElement
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(element.spokenLabel)
                .font(.body.weight(.semibold))
                .foregroundStyle(element.actionable ? Desk.text : Desk.dim)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if element.actionable {
                Image(systemName: "hand.tap")
                    .foregroundStyle(Desk.accentLight)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Desk.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(element.accessibilityLabel)
        .accessibilityValue(element.value)
        .accessibilityAddTraits(element.actionable ? .isButton : [])
        .accessibilityHint(element.actionable ? "Double tap to click this item in the Mac." : "")
        .accessibilityAction(.default) {
            if element.actionable { onTap() }
        }
    }
}

/// Setup Assistant help: reads the Mac screen, speaks the current step and its numbered choices,
/// and clicks a choice, Next or Back in the Mac. No pointer is needed on the Mac screen.
private struct SetupHelpPanel: View {
    @ObservedObject var session: VibeSession

    private var line: String {
        session.setupSpokenText.isEmpty ? "No setup step has been read yet. Tap Read the Mac screen again." : session.setupSpokenText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Setup help")
                .font(.headline)
                .foregroundStyle(Desk.text)
            Text(line)
                .font(.body.weight(.semibold))
                .foregroundStyle(Desk.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(line)
                .accessibilityAddTraits(.updatesFrequently)
            if session.setupActing {
                Text("Trying that step in the Mac.")
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
            }
            if let screen = session.setupScreen {
                ForEach(Array(screen.choices.enumerated()), id: \.element.id) { index, item in
                    Button("\(index + 1), \(item.label)") { session.setupChoose(item) }
                        .buttonStyle(VibeButtonStyle(compact: true))
                        .accessibilityLabel("Choice \(index + 1), \(item.label)")
                        .accessibilityHint("Clicks this choice in the Mac.")
                }
                HStack(spacing: 10) {
                    Button("Next") { session.setupNext() }
                        .buttonStyle(VibeButtonStyle(compact: true))
                        .accessibilityLabel("Next")
                        .accessibilityHint("Presses Return in the Mac, or clicks the main button on this step.")
                    Button("Back") { session.setupBack() }
                        .buttonStyle(VibeButtonStyle(compact: true))
                        .accessibilityLabel("Back")
                        .accessibilityHint("Clicks the Back button in the Mac when there is one.")
                }
            }
            Button("Read the Mac screen again") { session.setupReadAgain() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityLabel("Read the Mac screen again")
                .accessibilityHint("Reads the Mac screen and speaks the setup step and its choices again.")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Desk.accent.opacity(0.5), lineWidth: 1))
    }
}

private struct SetupHelpSheet: View {
    @ObservedObject var session: VibeSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Button(session.macTouchActive ? "Stop Mac touch" : "Start Mac touch") {
                        if session.macTouchActive {
                            session.stopMacTouch()
                        } else {
                            session.startMacTouch()
                            dismiss()
                        }
                    }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .accessibilityLabel(session.macTouchActive ? "Stop Mac touch" : "Start Mac touch")
                    .accessibilityHint("Turns the Mac screen into a list of items you swipe through and double tap. It closes Setup help and shows Mac touch on the Chat tab.")
                    SetupHelpPanel(session: session)
                }
                .padding(16)
            }
            .background(Desk.page.ignoresSafeArea())
            .navigationTitle("Setup help")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityHint("Closes Setup help.")
                }
            }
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
