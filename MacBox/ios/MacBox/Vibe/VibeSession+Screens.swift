import Foundation
import SwiftUI
import UIKit

extension VibeSession {
    // MARK: Reading the Mac screen

    /// Reads the Mac screen once. After login with the helper running it uses the Mac
    /// accessibility tree through the Mac helper. Before login it uses the Vision text reader.
    /// This only reads. It never clicks or types.
    func readLiveScreen() async -> MacScreenReading? {
        let width = setupDisplayWidth, height = setupDisplayHeight
        guard vmState == 1, width > 0, height > 0 else {
            lastReadDetail = "The Mac is not running."
            return nil
        }
        var note = ""
        if agentReady {
            if let ax = await requestAXTree() {
                guard vmState == 1 else { lastReadDetail = "The Mac stopped."; return nil }
                if let view = ax.view, !view.options.isEmpty {
                    lastReadDetail = ""
                    return view
                }
                if let axView = ax.view, axView.options.isEmpty {
                    // The accessibility tree had no controls: try the Vision reader before giving up.
                    let screen = await Task.detached(priority: .utility) {
                        VibeSetup.readScreen(displayWidth: width, displayHeight: height)
                    }.value
                    if let screen {
                        lastReadDetail = ""
                        return VibeScreen.fromVision(screen)
                    }
                    lastReadDetail = ""
                    return axView
                }
                if ax.error == "not_trusted" {
                    note = "Accessibility is off in the Mac, and the text reader found nothing."
                } else if ax.error == "no_window" {
                    note = "No Mac window has focus, and the text reader found nothing."
                } else {
                    note = "The Mac accessibility tree could not be read, and the text reader found nothing."
                }
            } else if busy {
                note = "The Mac is busy with another task, and the text reader found nothing."
            } else {
                note = "The Mac helper did not answer, and the text reader found nothing."
            }
        }
        let screen = await Task.detached(priority: .utility) {
            VibeSetup.readScreen(displayWidth: width, displayHeight: height)
        }.value
        if let screen {
            lastReadDetail = ""
            return VibeScreen.fromVision(screen)
        }
        lastReadDetail = note.isEmpty ? "I found no readable text on the screen." : note
        return nil
    }

    /// Sends an `ax` job to the guest helper and waits up to 4 seconds for the elements event.
    /// The helper only reads the accessibility tree for this job. It never clicks or types.
    private func requestAXTree() async -> VibeScreen.AXAnswer? {
        guard agentReady, axJobId == nil, !busy else { return nil }
        let id = UUID().uuidString
        let job: [String: Any] = ["id": id, "mode": "ax", "prompt": "", "workspace": "Henge"]
        guard let data = try? JSONSerialization.data(withJSONObject: job),
              let json = String(data: data, encoding: .utf8) else { return nil }
        let queued = json.withCString { hv_vibe_put_job($0) }
        guard queued == 0 else { return nil }
        axJobId = id
        let answer: [String: Any]? = await withCheckedContinuation { (continuation: CheckedContinuation<[String: Any]?, Never>) in
            axContinuation = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let self, self.axJobId == id else { return }
                self.resumeAX(nil)
            }
        }
        guard let answer else { return nil }
        return VibeScreen.parseAX(answer, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
    }

    /// The Mac screen as VoiceOver elements for the Mac screen on the Mac tab. Uses the Mac
    /// accessibility tree through the Mac helper. Returns nil when the helper is not ready.
    func exploreScreenReading() async -> MacScreenReading? {
        guard vmState == 1, agentReady else { return nil }
        return await readLiveScreen()
    }

    /// Clicks one Mac element at its own place, for VoiceOver exploring the Mac screen on the
    /// Mac tab. Pauses automatic setup clicks for 30 seconds, as a tap on the web remote does.
    func activateScreenItem(_ item: MacScreenItem) async {
        guard vmState == 1 else {
            note("The Mac is not running.")
            return
        }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        await VibeSetup.click(point: item.point, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
    }

    /// Reads the Mac accessibility tree for the Settings Mac account fill button. It is read only:
    /// the `ax` job runs under its own id. Returns nil when the Mac is not running or the helper is
    /// not ready; the fill then reads the screen with the Setup Assistant screen reader instead.
    func readSetupAssistantFocus() async -> VibeScreen.AXAnswer? {
        guard vmState == 1 else { return nil }
        return await requestAXTree()
    }

    // MARK: Web remote on the local network (1.2.0)

    /// The picture size for the web remote, or nil when the Mac is not running.
    func webFrameSize() -> (width: Int, height: Int)? {
        guard vmState == 1, setupDisplayWidth > 0, setupDisplayHeight > 0 else { return nil }
        let w = min(setupDisplayWidth, 800)
        let h = max(1, Int(Double(w) * Double(setupDisplayHeight) / Double(setupDisplayWidth)))
        return (w, h)
    }

    /// Shows one short line as the Mac status when the web remote starts or stops being used.
    func webRemoteNote(_ text: String) {
        note(text)
    }

    /// Shows one short line as the Mac status about the iPad vault.
    func vaultNote(_ text: String) {
        note(text)
    }

    /// Re-reads the newest unsigned IPA after a vault move changed the shared folder.
    func refreshBuiltIPA() {
        builtIPA = Sharing.newestIPA()
    }

    /// The items the web remote shows as buttons, in the same order the page numbers them.
    private func webRemoteList(_ view: MacScreenReading) -> [MacScreenItem] {
        var list = view.options
        list += view.lines.filter { !$0.actionable && !$0.label.isEmpty && !$0.key.isEmpty }
        return Array(list.prefix(48))
    }

    private func webRemoteReading() async -> MacScreenReading? {
        let width = setupDisplayWidth, height = setupDisplayHeight
        guard vmState == 1, width > 0, height > 0 else { return nil }
        let now = Date()
        if let webView, now.timeIntervalSince(webViewAt) < 1.5 { return webView }
        let view: MacScreenReading?
        if agentReady, !busy, axJobId == nil {
            view = await readLiveScreen()
        } else {
            let screen = await Task.detached(priority: .utility) {
                VibeSetup.readScreen(displayWidth: width, displayHeight: height)
            }.value
            view = screen.map { VibeScreen.fromVision($0) }
        }
        if let view {
            webView = view
            webViewAt = now
        }
        return view
    }

    /// Text and options for the web remote page. Read at most about once every 1.5 seconds.
    func webRemoteState() async -> WebRemoteState {
        let state = MacKeyboardState.shared
        let armed = VibeMacKey.ordered(state.armed).map(VibeMacKey.modifierName)
        let voKey = state.voiceOverKeyDown
        guard vmState == 1, setupDisplayWidth > 0, setupDisplayHeight > 0 else {
            return WebRemoteState(running: false, line: "The Mac is not running.", items: [], voiceOverOn: macVoiceOverOn, armed: armed, voiceOverKeyOn: voKey)
        }
        let width = CGFloat(max(1, setupDisplayWidth)), height = CGFloat(max(1, setupDisplayHeight))
        guard let view = await webRemoteReading() else {
            return WebRemoteState(running: true,
                                  line: "I cannot read text on the Mac screen right now. Tap the picture to click.",
                                  items: [], voiceOverOn: macVoiceOverOn, armed: armed, voiceOverKeyOn: voKey)
        }
        let items = webRemoteList(view).enumerated().map { index, item in
            WebRemoteItem(id: index, label: item.label, spoken: item.spokenLabel,
                          kind: item.actionable ? "option" : "text",
                          x: Double(item.point.x / width), y: Double(item.point.y / height))
        }
        return WebRemoteState(running: true, line: view.shortLine, items: items, voiceOverOn: macVoiceOverOn, armed: armed, voiceOverKeyOn: voKey)
    }

    /// A tap on a text or option button: click that item at its own place in the Mac.
    func webRemoteClick(index: Int) async -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        let view: MacScreenReading?
        if let webView {
            view = webView
        } else {
            view = await webRemoteReading()
        }
        guard let view else { return ["ok": false, "error": "The Mac screen cannot be read now. Tap the picture to click instead."] }
        let list = webRemoteList(view)
        guard index >= 0, index < list.count else { return ["ok": false, "error": "That item is not on the Mac screen now. Refresh the screen text and try again."] }
        let item = list[index]
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        await VibeSetup.click(point: item.point, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
        return ["ok": true]
    }

    /// A tap on the picture: click at that place, with x and y from 0 to 1 across and down.
    /// `right` is the picture trackpad's two-finger tap: a right click at that place.
    func webRemoteClick(x: Double, y: Double, right: Bool = false) async -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        guard setupDisplayWidth > 0, setupDisplayHeight > 0 else { return ["ok": false, "error": "The Mac screen is not ready."] }
        let nx = max(0, min(1, x)), ny = max(0, min(1, y))
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        let point = CGPoint(x: nx * CGFloat(setupDisplayWidth), y: ny * CGFloat(setupDisplayHeight))
        await VibeSetup.click(point: point, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight, button: right ? 1 : 0)
        return ["ok": true]
    }

    // MARK: Full remote on the page (1.4.0)

    /// Raw fingers from the page trackpad, sent to the Mac's own Magic Trackpad device, so the
    /// Mac moves the pointer, scrolls with two fingers, and takes Mac VoiceOver gestures.
    func webRemoteTouch(events: [(id: Int32, phase: Int32, x: Int32, y: Int32)], ts: UInt32, frame: Bool) -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        for e in events {
            let x = max(0, min(8134, e.x)), y = max(0, min(5206, e.y))
            henge_vm_touch(e.id, e.phase, x, y, ts)
        }
        if frame { henge_vm_touch_frame(ts) }
        return ["ok": true]
    }

    /// Pointer buttons and moves from the page: clicks, right clicks, held buttons, small moves
    /// and scroll steps (the buttons that work with iPad VoiceOver).
    func webRemotePointer(action: String, dx: Double, dy: Double, button: Int) -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        let b: Int32 = button == 1 ? 1 : 0
        switch action {
        case "move":
            let ix = Int32(max(-200, min(200, dx.rounded()))), iy = Int32(max(-200, min(200, dy.rounded())))
            if ix == 0 && iy == 0 { return ["ok": false, "error": "The pointer did not move."] }
            henge_vm_mouse_move(ix, iy)
            return ["ok": true]
        case "scroll":
            let ix = Int32(max(-40, min(40, dx.rounded()))), iy = Int32(max(-40, min(40, dy.rounded())))
            if ix == 0 && iy == 0 { return ["ok": false, "error": "Nothing to scroll."] }
            henge_vm_mouse_scroll(ix, iy)
            return ["ok": true]
        case "down":
            henge_vm_mouse_button(b, 1)
            return ["ok": true]
        case "up":
            henge_vm_mouse_button(b, 0)
            return ["ok": true]
        case "click":
            henge_vm_mouse_button(0, 1)
            henge_vm_mouse_button(0, 0)
            return ["ok": true, "line": "Clicked in the Mac."]
        case "rightclick":
            henge_vm_mouse_button(1, 1)
            henge_vm_mouse_button(1, 0)
            return ["ok": true, "line": "Right-clicked in the Mac."]
        default:
            return ["ok": false, "error": "That pointer action is not on this page."]
        }
    }

    /// A modifier button on the page (Command, Option, Control, Shift). A tap arms it for the
    /// next key or typed text, then it clears, as on the phone.
    func webRemoteModifier(_ name: String) -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        let code: UInt16
        switch name.lowercased() {
        case "command", "cmd": code = Keys.command
        case "option", "opt": code = Keys.option
        case "control", "ctrl": code = Keys.control
        case "shift": code = Keys.shift
        default: return ["ok": false, "error": "That is not a modifier key."]
        }
        let state = MacKeyboardState.shared
        state.toggleArmed(code)
        let on = state.armed.contains(code)
        let armed = VibeMacKey.ordered(state.armed).map(VibeMacKey.modifierName)
        let label = VibeMacKey.modifierName(code)
        let line: String
        if on {
            line = armed.count > 1
                ? "\(label) on. Armed: \(armed.joined(separator: " and ")). The next key sends with them, then they turn off."
                : "\(label) on. The next key sends with \(label), then it turns off."
        } else {
            line = "\(label) off."
        }
        return ["ok": true, "on": on, "armed": armed, "line": line]
    }

    /// The Mac VoiceOver key on the page: holds Control and Option together, as on the phone.
    func webRemoteVoiceOverKey(_ want: Bool?) -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        let state = MacKeyboardState.shared
        let target = want ?? !state.voiceOverKeyDown
        if target != state.voiceOverKeyDown {
            if target {
                state.toggleVoiceOverKey()
            } else {
                state.releaseVoiceOverKey(silent: false)
            }
        }
        let on = state.voiceOverKeyDown
        let line = on
            ? "Mac VoiceOver key on. Trackpad gestures now control Mac VoiceOver."
            : "Mac VoiceOver key off. Trackpad gestures no longer control Mac VoiceOver."
        return ["ok": true, "on": on, "line": line]
    }

    /// One key from the web remote page. Armed modifiers go with it, then clear.
    func webRemoteKey(_ name: String) -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        let lower = name.lowercased()
        let code: UInt16?
        let label: String
        switch lower {
        case "esc", "escape": code = Keys.escape; label = "Escape"
        case "tab": code = Keys.tab; label = "Tab"
        case "return", "enter": code = Keys.returnKey; label = "Return"
        case "delete", "backspace": code = Keys.backspace; label = "Delete"
        case "forwarddelete", "fwddelete": code = Keys.deleteForward; label = "Forward Delete"
        case "left": code = Keys.left; label = "Left Arrow"
        case "right": code = Keys.right; label = "Right Arrow"
        case "up": code = Keys.up; label = "Up Arrow"
        case "down": code = Keys.down; label = "Down Arrow"
        case "space": code = Keys.space; label = "Space"
        case "f1": code = Keys.f1; label = "F1"
        case "f2": code = Keys.f2; label = "F2"
        case "f3": code = Keys.f3; label = "F3"
        case "f4": code = Keys.f4; label = "F4"
        case "f5": code = Keys.f5; label = "F5"
        case "f6": code = Keys.f6; label = "F6"
        case "f7": code = Keys.f7; label = "F7"
        case "f8": code = Keys.f8; label = "F8"
        case "f9": code = Keys.f9; label = "F9"
        case "f10": code = Keys.f10; label = "F10"
        case "f11": code = Keys.f11; label = "F11"
        case "f12": code = Keys.f12; label = "F12"
        default:
            if lower.count == 1, let c = lower.first, let k = Keys.code(for: c) {
                code = k
                label = String(c).uppercased()
            } else {
                code = nil
                label = name
            }
        }
        guard let code else { return ["ok": false, "error": "That key is not on this page."] }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        let state = MacKeyboardState.shared
        let armedBefore = VibeMacKey.ordered(state.armed)
        if code == Keys.returnKey {
            state.sendReturn(useArmed: true, announce: false)
        } else {
            state.send(key: code, modifiers: [], keyLabel: label, useArmed: true, announce: false)
        }
        let armedAfter = VibeMacKey.ordered(state.armed).map(VibeMacKey.modifierName)
        let full = (armedBefore.map(VibeMacKey.modifierName) + [label]).joined(separator: " ")
        return ["ok": true, "sent": full, "line": "Sent \(full) to the Mac.", "armed": armedAfter]
    }

    /// Text from the web remote page, typed into the Mac through its virtual keyboard.
    /// An armed modifier applies to the first character, then clears. When `pressReturn` is true
    /// the text is typed, then Return is pressed once in the Mac with nothing else. When nil, the
    /// Settings switch "Return key sends line breaks" decides (1.6.0).
    func webRemoteType(_ text: String, pressReturn: Bool? = nil) -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        let clean = String(text.prefix(400))
        guard !clean.isEmpty else { return ["ok": false, "error": "Type some text in the text box first."] }
        let withReturn = pressReturn ?? VibeSettings.returnSendsLineBreak
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        let state = MacKeyboardState.shared
        let armed = VibeMacKey.ordered(state.armed)
        Task { @MainActor in
            var rest = clean[...]
            if !armed.isEmpty {
                if let first = rest.first {
                    _ = await Keys.typePaced(first, extraModifiers: armed)
                    rest = rest.dropFirst()
                }
                try? await Task.sleep(nanoseconds: 60_000_000)
                state.armed.removeAll()
            }
            if !rest.isEmpty { await Keys.typeSlowly(String(rest)) }
            if withReturn {
                // Only the line break: Return down, an 80 ms hold, Return up, once. Nothing else.
                try? await Task.sleep(nanoseconds: 80_000_000)
                henge_vm_key(Keys.returnKey, 1)
                try? await Task.sleep(nanoseconds: 80_000_000)
                henge_vm_key(Keys.returnKey, 0)
            }
        }
        return ["ok": true, "text": clean, "withReturn": withReturn,
                "line": withReturn ? "Typed into the Mac and pressed Return." : "Typed into the Mac."]
    }
}
