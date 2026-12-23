import SwiftUI

/// The Mac tab for MacBox: the live Mac screen is a wide rectangle across the top. The screen is
/// also the Mac trackpad: with VoiceOver off, Magic Trackpad gestures on the screen go straight
/// to the Mac; with VoiceOver on, touch exploration and swipes read and activate the Mac
/// controls like an iPad screen. Below it is the Mac text box with Press Return and the
/// shortcuts. MacBox has no chat and no AI.
struct MacBoxView: View {
    @ObservedObject var session: VibeSession
    @ObservedObject private var jit = JITCoordinator.shared
    @StateObject private var previewDisplay = DisplayRouter()
    @State private var draft = ""
    @State private var showInstall = false
    @State private var showFullScreenMac = false
    @ObservedObject private var keys = MacKeyboardState.shared
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverOn
    @AppStorage(VibeSettings.trackpadColorKey) private var trackpadColorName = VibeSettings.defaultTrackpadColorName
    @AccessibilityFocusState private var focusedField: FocusTarget?
    @AccessibilityFocusState private var screenFocused: Bool
    @AccessibilityFocusState private var focusedItemID: String?
    @State private var screenTrackpadDirect = false
    @State private var exploreItems: [MacScreenItem] = []
    @State private var exploreReading = false

    private enum FocusTarget: Hashable { case textField }

    private var trackpadColor: VibeTrackpadColor { VibeTrackpadColor.named(trackpadColorName) }

    /// With VoiceOver off, or after the user picks Direct trackpad touch, touches on the Mac
    /// screen are Magic Trackpad gestures. Otherwise VoiceOver explores the Mac controls.
    private var usesDirectTrackpad: Bool { !voiceOverOn || screenTrackpadDirect }

    var body: some View {
        NavigationStack {
            ZStack {
                Desk.page.ignoresSafeArea()
                VStack(spacing: 0) {
                    macDisplay
                    ScrollView(.vertical, showsIndicators: false) {
                        composer
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: voiceOverOn) { on in
                if !on { screenTrackpadDirect = false }
            }
            .task { await watchExploreItems() }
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

    // MARK: Mac screen: wide, full width, at the top, and the trackpad

    /// The live Mac screen as a wide rectangle across the top of the Mac tab, full width, just
    /// below the Dynamic Island. The rectangle is the trackpad: the trackpad color from Settings
    /// forms the border around the live picture. The status chip, the Full screen button and the
    /// Mac buttons that fit the current state sit over the screen.
    private var macDisplay: some View {
        ZStack(alignment: .bottom) {
            Color.black
            BootDisplay(display: previewDisplay, role: .device)
                .aspectRatio(16.0 / 10.0, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            screenSurface
            displayOverlay
        }
        .aspectRatio(16.0 / 10.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(6)
        .background(trackpadColor.color, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Desk.hairline, lineWidth: 1))
    }

    /// The touch surface over the live Mac picture: the Magic Trackpad surface, or the VoiceOver
    /// explore layer that reads the Mac controls under the finger.
    @ViewBuilder private var screenSurface: some View {
        if usesDirectTrackpad {
            MacScreenTrackpadSurface(colorTitle: trackpadColor.title,
                                     onExplore: exploreMacScreen,
                                     onLeave: leaveScreen)
                .accessibilityFocused($screenFocused)
        } else {
            macScreenExplore
        }
    }

    /// With VoiceOver on, the Mac screen works like an iPad screen: touch exploration reads the
    /// Mac control under the finger, swipes move between controls, and a double tap activates
    /// the focused control. The items come from the Mac accessibility tree through the helper.
    private var macScreenExplore: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear
                if exploreItems.isEmpty {
                    explorePlaceholder
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    ForEach(exploreItems) { item in
                        exploreElement(item, in: geo.size)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mac screen")
        .accessibilityHint("VoiceOver exploring the Mac. Move your finger on the screen to hear each Mac control. Swipe left or right to move between controls. Double tap to activate. For Magic Trackpad gestures, choose Direct trackpad touch in the rotor actions. To leave the screen, use the two-finger scrub or choose Go to Mac text box.")
    }

    private var explorePlaceholder: some View {
        Color.white.opacity(0.001)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Mac screen")
            .accessibilityValue("No Mac controls can be read right now.")
            .accessibilityHint("Move your finger on the screen to explore the Mac when the Mac helper is ready. For Magic Trackpad gestures, choose Direct trackpad touch in the rotor actions. To leave the screen, use the two-finger scrub or choose Go to Mac text box.")
            .accessibilityFocused($focusedItemID, equals: "placeholder")
            .accessibilityAction(.escape) { leaveScreen() }
            .accessibilityAction(named: Text("Direct trackpad touch")) { startDirectTrackpad() }
            .accessibilityAction(named: Text("Go to Mac text box")) { leaveScreen() }
    }

    @ViewBuilder private func exploreElement(_ item: MacScreenItem, in size: CGSize) -> some View {
        let dw = max(1, CGFloat(session.setupDisplayWidth))
        let dh = max(1, CGFloat(session.setupDisplayHeight))
        let x = min(max(item.point.x / dw, 0), 1) * size.width
        let y = min(max(item.point.y / dh, 0), 1) * size.height
        let w = max(30, item.size.width / dw * size.width)
        let h = max(30, item.size.height / dh * size.height)
        if item.actionable {
            exploreBase(item, x: x, y: y, w: w, h: h)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Double tap to activate this Mac control.")
                .accessibilityAction { activateExploreItem(item) }
        } else {
            exploreBase(item, x: x, y: y, w: w, h: h)
                .accessibilityHint("Mac screen text.")
        }
    }

    /// One invisible Mac control at its own place on the live Mac picture. VoiceOver reads it
    /// when the finger touches there. The rotor actions switch to direct trackpad touch or leave
    /// the screen.
    private func exploreBase(_ item: MacScreenItem, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) -> some View {
        Color.white.opacity(0.001)
            .frame(width: w, height: h)
            .position(x: x, y: y)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.spokenLabel)
            .accessibilityFocused($focusedItemID, equals: item.id)
            .accessibilityAction(.escape) { leaveScreen() }
            .accessibilityAction(named: Text("Direct trackpad touch")) { startDirectTrackpad() }
            .accessibilityAction(named: Text("Go to Mac text box")) { leaveScreen() }
    }

    private var displayOverlay: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                statusChip
                Spacer(minLength: 0)
                fullScreenButton
            }
            Spacer(minLength: 0)
            statusActionsOverlay
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var fullScreenButton: some View {
        Button {
            showFullScreenMac = true
        } label: {
            Text("Full screen")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Desk.text)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(minHeight: 36)
                .background(.black.opacity(0.62), in: Capsule())
                .overlay(Capsule().stroke(Desk.hairline, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Full screen Mac")
        .accessibilityHint("Opens the Mac screen at full size.")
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
        if let stop = session.stopInfo, stop != session.errorNote { parts.append(stop) }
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
            VStack(alignment: .leading, spacing: 8) {
                if session.vmState == 2, let note = session.stopInfo {
                    overlayPill(note)
                } else if session.safeModeOn, session.vmState == 1 || session.vmState == 3 || session.vmState == 4 {
                    overlayPill("Safe mode")
                }
                HStack(spacing: 8) {
                    if session.vmState == 0 || session.vmState == 2 {
                        overlayButton("Start Mac", hint: session.safeModeOn ? "Starts the hidden Mac in safe mode: 2 CPUs, a smaller screen, 4 GB of memory and lighter graphics." : "Starts the hidden Mac.") { session.startMac() }
                        overlayButton(session.safeModeOn ? "Safe mode on" : "Safe mode off", hint: session.safeModeOn ? "Safe mode is on. Double tap to turn safe mode off for the next start." : "Safe mode is off. Double tap to turn safe mode on: 2 CPUs, a smaller screen, 4 GB of memory and lighter graphics.") { session.setSafeMode(!session.safeModeOn) }
                    } else {
                        overlayButton("Set up Mac helper", hint: "Opens Terminal in the Mac and types the helper setup command. Use it once after you finish Setup Assistant or reach the desktop.") { session.setUpMacHelper() }
                        overlayButton("Stop Mac", hint: "Stops the hidden Mac.") { session.stopMac() }
                    }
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
            keyPad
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

    // MARK: Modifier, function and common Mac keys on the Mac tab

    /// One key button on the Mac tab: its short title, plain VoiceOver name and Mac key code.
    private struct PageKey: Identifiable {
        let id: String
        let title: String
        let name: String
        let code: UInt16
    }

    private static let pageModifiers: [PageKey] = [
        PageKey(id: "command", title: "Command", name: "Command", code: Keys.command),
        PageKey(id: "control", title: "Control", name: "Control", code: Keys.control),
        PageKey(id: "option", title: "Option", name: "Option", code: Keys.option),
        PageKey(id: "shift", title: "Shift", name: "Shift", code: Keys.shift)
    ]

    private static let pageFunctionKeys: [PageKey] = [
        PageKey(id: "f1", title: "F1", name: "F1", code: Keys.f1),
        PageKey(id: "f2", title: "F2", name: "F2", code: Keys.f2),
        PageKey(id: "f3", title: "F3", name: "F3", code: Keys.f3),
        PageKey(id: "f4", title: "F4", name: "F4", code: Keys.f4),
        PageKey(id: "f5", title: "F5", name: "F5", code: Keys.f5),
        PageKey(id: "f6", title: "F6", name: "F6", code: Keys.f6),
        PageKey(id: "f7", title: "F7", name: "F7", code: Keys.f7),
        PageKey(id: "f8", title: "F8", name: "F8", code: Keys.f8),
        PageKey(id: "f9", title: "F9", name: "F9", code: Keys.f9),
        PageKey(id: "f10", title: "F10", name: "F10", code: Keys.f10),
        PageKey(id: "f11", title: "F11", name: "F11", code: Keys.f11),
        PageKey(id: "f12", title: "F12", name: "F12", code: Keys.f12)
    ]

    private static let pageCommonKeys: [PageKey] = [
        PageKey(id: "escape", title: "Esc", name: "Escape", code: Keys.escape),
        PageKey(id: "tab", title: "Tab", name: "Tab", code: Keys.tab),
        PageKey(id: "return", title: "Return", name: "Return", code: Keys.returnKey),
        PageKey(id: "delete", title: "Delete", name: "Delete", code: Keys.backspace),
        PageKey(id: "forward-delete", title: "Fwd Del", name: "Forward Delete", code: Keys.deleteForward),
        PageKey(id: "left", title: "←", name: "Left Arrow", code: Keys.left),
        PageKey(id: "up", title: "↑", name: "Up Arrow", code: Keys.up),
        PageKey(id: "down", title: "↓", name: "Down Arrow", code: Keys.down),
        PageKey(id: "right", title: "→", name: "Right Arrow", code: Keys.right),
        PageKey(id: "space", title: "Space", name: "Space", code: Keys.space)
    ]

    /// The keys sit directly on the Mac tab, below Press Return: modifiers that stay held,
    /// F1 to F12, and the common Mac keys. No extra button is needed to reach them.
    private var keyPad: some View {
        VStack(alignment: .leading, spacing: 6) {
            keyRowTitle("Modifiers")
            HStack(spacing: 6) {
                ForEach(Self.pageModifiers) { item in
                    pageModifierButton(item)
                }
            }
            keyRowTitle("Function keys")
            pageKeyRow(Self.pageFunctionKeys, kind: "function key")
            keyRowTitle("Mac keys")
            pageKeyRow(Self.pageCommonKeys, kind: "Mac key")
        }
    }

    private func keyRowTitle(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Desk.dim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    private func pageKeyRow(_ items: [PageKey], kind: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items) { item in
                    pageKeyButton(item, kind: kind)
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 46)
    }

    /// A modifier key on the Mac tab. A tap latches it: the key stays down in the Mac while the
    /// user uses the Mac screen trackpad or taps another key. A second tap releases it. It is
    /// released after the next key, like sticky keys.
    private func pageModifierButton(_ item: PageKey) -> some View {
        let on = keys.held.contains(item.code)
        return Button {
            keys.toggleHeld(item.code)
        } label: {
            Text(item.name)
                .font(.system(size: 16, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(on ? Color.white : Desk.text)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 48)
                .background(on ? Desk.accent : Desk.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(on ? Desk.accentLight : Desk.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.name), modifier")
        .accessibilityValue(on ? "held" : "not held")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint("Double tap to hold or release this modifier. A held modifier stays down for the Mac screen trackpad and the next key, then releases.")
    }

    private func pageKeyButton(_ item: PageKey, kind: String) -> some View {
        Button {
            if item.code == Keys.returnKey {
                keys.sendReturn()
            } else {
                keys.send(key: item.code, keyLabel: item.name)
            }
        } label: {
            pageKeyChip(item.title)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.name), \(kind)")
        .accessibilityHint("Sends \(item.name) to the Mac. Held modifiers go with it, then release.")
    }

    private func pageKeyChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(Desk.text)
            .padding(.horizontal, 12)
            .frame(minWidth: 56, minHeight: 46)
            .background(Desk.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// Press Return: a real Return key press in the Mac with no text and without opening the
    /// iPhone keyboard. The key goes to the Mac's own virtual USB keyboard device, so it does
    /// not need focus in the Mac text box or on the Mac screen. Setup Assistant accepts it on
    /// its "Use English as the main language? Press the Return key" screen.
    private func pressReturnInMac() {
        keys.sendReturn()
    }

    // MARK: VoiceOver on the Mac screen

    /// Leaves the Mac screen: moves VoiceOver focus to the Mac text box. The tabs below stay
    /// reachable. The next time the screen gets focus it starts in VoiceOver exploring mode.
    private func leaveScreen() {
        screenTrackpadDirect = false
        screenFocused = false
        focusedItemID = nil
        focusedField = .textField
        UIAccessibility.post(notification: .announcement,
                             argument: "Mac screen off. Focus is on the Mac text box.")
    }

    /// Switches the Mac screen to direct trackpad touch while VoiceOver stays on. A double tap
    /// on the Mac screen trackpad element starts the passthrough.
    private func startDirectTrackpad() {
        screenTrackpadDirect = true
        focusedItemID = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            screenFocused = true
        }
    }

    /// Switches the Mac screen back to VoiceOver exploring the Mac controls and moves VoiceOver
    /// to the first Mac control on the screen.
    private func exploreMacScreen() {
        screenTrackpadDirect = false
        screenFocused = false
        let first = exploreItems.first?.id ?? "placeholder"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            focusedItemID = first
        }
    }

    /// Reads the Mac accessibility tree again while VoiceOver is on and the Mac screen is in
    /// exploring mode. Runs about every two seconds while the Mac tab is open.
    @MainActor
    private func watchExploreItems() async {
        while !Task.isCancelled {
            if UIAccessibility.isVoiceOverRunning && !screenTrackpadDirect {
                await refreshExploreItems()
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    @MainActor
    private func refreshExploreItems() async {
        guard !exploreReading else { return }
        guard session.vmState == 1, session.agentReady else {
            if !exploreItems.isEmpty { exploreItems = [] }
            return
        }
        exploreReading = true
        defer { exploreReading = false }
        guard let view = await session.exploreScreenReading() else { return }
        let width = max(1, CGFloat(session.setupDisplayWidth))
        let height = max(1, CGFloat(session.setupDisplayHeight))
        let items = view.lines.filter { item in
            !item.label.isEmpty && item.point.x >= 0 && item.point.x <= width && item.point.y >= 0 && item.point.y <= height
        }
        if items != exploreItems { exploreItems = items }
    }

    /// A double tap on a Mac control in exploring mode clicks it at its own place in the Mac,
    /// then reads the Mac accessibility tree again so the new screen is ready.
    @MainActor
    private func activateExploreItem(_ item: MacScreenItem) {
        guard item.actionable else { return }
        Task { @MainActor in
            await session.activateScreenItem(item)
            try? await Task.sleep(nanoseconds: 700_000_000)
            await refreshExploreItems()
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

/// The whole Mac screen, live, at full size. The Full screen button opens it. Close it with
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
