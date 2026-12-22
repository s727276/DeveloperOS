import Foundation
import SwiftUI
import UIKit

extension VibeSession {
    // MARK: Talking about the Mac screen in the chat

    /// Decides if a typed message is about the Mac screen. Build requests still go to the agent
    /// or the model; screen words never need a model call or a key.
    func handleScreenChat(_ prompt: String) -> Bool {
        guard vmState == 1 else { return false }
        let req = VibeScreen.request(prompt)
        if case .ask = req { return true }
        if !agentReady {
            // Before login the Mac is at setup (or starting): all words are about the screen.
            if setupActive || setupNeedsYou { return true }
            switch req {
            case .number, .back, .next, .click, .find, .scroll, .type, .saved, .fillAccount: return true
            case .phrase(let words):
                guard let view = liveScreen else { return false }
                return !VibeScreen.findMatches(words, in: view).isEmpty
            default: return false
            }
        }
        if screenAwaitingAnswer {
            // Right after the app posted options, short answers belong to the screen.
            switch req {
            case .phrase(let words):
                if let view = liveScreen, !VibeScreen.findMatches(words, in: view).isEmpty { return true }
                return words.split(separator: " ").count <= 2
            default: return true
            }
        }
        switch req {
        case .ask, .number, .back, .click, .scroll, .saved, .fillAccount: return true
        case .find(let query):
            guard !busy else { return false }
            if query == nil { return true }
            let q = MacScreenReading.clean(query ?? "")
            if VibeScreen.roleFilter(q) != nil { return true }
            if ["controls", "control", "everything", "all", "buttons and fields"].contains(q) { return true }
            if let view = liveScreen, !VibeScreen.find(query ?? "", in: view).isEmpty { return true }
            return screenAwaitingAnswer && q.split(separator: " ").count <= 3
        case .type(let text, let field):
            guard !busy, !text.isEmpty else { return false }
            if field != nil { return true }
            guard let view = liveScreen else { return false }
            if view.source == .ax, view.focusedRole == "text field" || view.focusedRole == "secure text field" { return true }
            return screenAwaitingAnswer
        case .next:
            guard !busy, let view = liveScreen else { return false }
            return view.numbered.contains { $0.key == "next" || $0.key == "continue" }
        case .phrase(let words):
            guard !busy, let view = liveScreen else { return false }
            return !VibeScreen.findMatches(words, in: view).isEmpty
        case .unknown: return false
        }
    }

    /// Reads the Mac screen, matches Andrew's words to one option, clicks it at its own place in
    /// the Mac, and posts the new short line in the chat. His choice holds off automatic clicks.
    func runScreenInput(_ prompt: String) {
        let req = VibeScreen.request(prompt)
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.vmState == 1 else {
                self.add(.agent, .status, "The Mac is not running.")
                return
            }
            // Do not fight a click that the automatic setup driver is making right now.
            var waited = 0
            while self.setupActing && waited < 30 {
                try? await Task.sleep(nanoseconds: 300_000_000)
                waited += 1
            }
            // Andrew's answer wins: automatic setup clicks hold off for a short while.
            self.setupAutoPausedUntil = Date().addingTimeInterval(30)
            let view = await self.readLiveScreen()
            guard let view else {
                self.postScreenText("I could not read the Mac screen. \(self.lastReadDetail) Tell me what you see, or try again in a moment.", force: true, keepAwaiting: false)
                return
            }
            self.liveScreen = view
            switch req {
            case .find(let query):
                self.handleFind(query, view: view)
                return
            case .scroll(let move):
                await self.scrollScreen(move)
                return
            case .type(let text, let field):
                await self.typeTextOnScreen(text, field: field, view: view)
                return
            case .saved(let field):
                await self.typeSavedOnScreen(field, view: view)
                return
            case .fillAccount:
                await self.fillAccountFromKeychain(view: view)
                return
            default:
                break
            }
            switch VibeScreen.resolve(prompt, in: view) {
            case .ask:
                self.postScreenText(self.setupLine(view.fullLine), force: true)
            case .item(let item):
                guard VibeSettings.agentOn else {
                    self.postScreenText("Agent off. The agent will not click the Mac. You control it.", force: true, keepAwaiting: false)
                    return
                }
                await self.actOnScreenItem(item)
            case .many(let items):
                let query = MacScreenReading.clean(prompt)
                self.postScreenText(VibeScreen.manyLine(items, query: query, in: view) + self.idleTail, force: true)
            case .pressReturn:
                guard VibeSettings.agentOn else {
                    self.postScreenText("Agent off. The agent will not press keys in the Mac. You control it.", force: true, keepAwaiting: false)
                    return
                }
                await self.pressReturnOnScreen()
            case .none:
                if req == .back {
                    self.postScreenText("The Mac screen has no Back button. " + view.shortLine, force: true)
                } else {
                    self.postScreenUnmatched(prompt, view: view)
                }
            }
        }
    }

    /// Plain words at the end of each action so Andrew always knows the agent is idle again.
    private var idleTail: String { " I am idle and waiting for your next instruction." }

    // MARK: Finding controls, scrolling and typing on the Mac screen

    private func handleFind(_ query: String?, view: MacScreenReading) {
        let items = VibeScreen.find(query, in: view)
        let q = MacScreenReading.clean(query ?? "")
        if items.isEmpty {
            let controls = VibeScreen.allControls(in: view)
            var line = "I did not find \(query ?? "a control") on the Mac screen. \(view.intro) "
            if controls.isEmpty {
                let labels = view.lines.filter { !$0.label.isEmpty }.prefix(6).map { $0.label }
                line += labels.isEmpty ? "I can read no controls or text." : "I can read: \(labels.joined(separator: ", "))."
            } else {
                line += "Controls I can read: \(VibeScreen.listLine(controls, in: view))."
            }
            postScreenText(line + idleTail, force: true)
            return
        }
        if items.count == 1 {
            let item = items[0]
            let numbered = view.numbered
            let number = numbered.firstIndex(where: { $0.id == item.id }).map { $0 + 1 }
            let numberText = number.map { "Number \($0) on the list. " } ?? ""
            let roleText = item.role.isEmpty ? "" : " It is a \(item.role)."
            postScreenText("I found one match: \(item.spokenLabel). \(numberText)It is on the \(view.place).\(roleText)\(idleTail)", force: true)
            return
        }
        let generic = query == nil || ["controls", "control", "everything", "all", "options", "things", "what can i pick", "what is here", "buttons and fields"].contains(q) || VibeScreen.roleFilter(q) != nil
        if generic {
            let label = query == nil || q == "controls" || q == "control" ? "controls" : (q.hasSuffix("s") ? q : q + "s")
            let line = "I found \(items.count) \(label) on the \(view.place): \(VibeScreen.listLine(items, in: view)). Which one do you mean? Say its number or a more exact name."
            postScreenText(line + idleTail, force: true)
        } else {
            postScreenText(VibeScreen.manyLine(items, query: query ?? "that", in: view) + idleTail, force: true)
        }
    }

    /// Scrolls the Mac screen up or down and reads the new view. Nothing is clicked or typed.
    private func scrollScreen(_ move: VibeScrollMove) async {
        guard VibeSettings.agentOn else {
            postScreenText("Agent off. The agent will not scroll the Mac. You control it.", force: true, keepAwaiting: false)
            return
        }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        setupActing = true
        await VibeSetup.scroll(dy: move.dy, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
        try? await Task.sleep(nanoseconds: 850_000_000)
        let after = await readLiveScreen()
        setupActing = false
        if let after {
            liveScreen = after
            postScreenText("Scrolled \(move.spoken). \(after.shortLine)\(idleTail)", force: true)
        } else {
            postScreenText("Scrolled \(move.spoken), but I cannot read the Mac screen now. \(lastReadDetail)\(idleTail)", force: true, keepAwaiting: false)
        }
    }

    func fieldItems(in view: MacScreenReading, matching query: String, secure: Bool) -> [MacScreenItem] {
        let all = VibeScreen.allControls(in: view).filter { item in
            secure ? item.role == "secure text field" : item.role == "text field"
        }
        let matches = VibeScreen.findMatches(query, in: view).filter { item in
            all.contains(where: { $0.id == item.id }) || (secure ? item.role == "secure text field" : item.role == "text field")
        }
        if !matches.isEmpty { return matches }
        let key = MacScreenReading.clean(query)
        if key.isEmpty { return all }
        return all.filter { item in key.split(separator: " ").contains(where: { item.key.contains("\($0)") }) }
    }

    /// True only when the field we clicked (or the current focus) is really the focused field.
    /// With the accessibility tree this checks the focused role and label. Before login the Vision
    /// reader cannot see focus, so it confirms the clicked field still exists at its place.
    private func focusIsRight(_ target: MacScreenItem, secure: Bool, in fresh: MacScreenReading) -> Bool {
        guard fresh.source == .ax else { return true }
        let want = secure ? "secure text field" : "text field"
        guard fresh.focusedRole == want else { return false }
        let fl = MacScreenReading.clean(fresh.focusedLabel)
        let tl = MacScreenReading.clean(target.label)
        if !fl.isEmpty && !tl.isEmpty {
            return fl == tl || fl.contains(tl) || tl.contains(fl)
        }
        if let focusedItem = fresh.lines.first(where: { $0.focused }), focusedItem.id == target.id { return true }
        let sameRole = fresh.lines.filter { $0.focused && $0.role == want }
        return !sameRole.isEmpty || (fl.isEmpty && tl.isEmpty)
    }

    /// Clicks a field, waits for it to take focus, and returns the fresh screen when focus is right.
    func clickAndCheckFocus(_ target: MacScreenItem, secure: Bool) async -> MacScreenReading? {
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        setupActing = true
        defer { setupActing = false }
        await VibeSetup.click(point: target.point, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
        try? await Task.sleep(nanoseconds: 550_000_000)
        var fresh = await readLiveScreen()
        if let f = fresh, focusIsRight(target, secure: secure, in: f) { return f }
        // Nothing has focus yet: wait once more and check again.
        try? await Task.sleep(nanoseconds: 650_000_000)
        fresh = await readLiveScreen()
        if let f = fresh, focusIsRight(target, secure: secure, in: f) { return f }
        return nil
    }

    /// Types normal text only into the focused text field, or into a named field after focus is
    /// verified. It never types when no field has focus.
    private func typeTextOnScreen(_ text: String, field: String?, view: MacScreenReading) async {
        guard VibeSettings.agentOn else {
            postScreenText("Agent off. The agent will not type in the Mac. You control it.", force: true, keepAwaiting: false)
            return
        }
        guard vmState == 1 else { add(.agent, .status, "The Mac is not running."); return }
        var target: MacScreenItem? = nil
        if let field, !MacScreenReading.clean(field).isEmpty {
            let fields = fieldItems(in: view, matching: field, secure: false)
            if fields.isEmpty {
                postScreenText("I did not find a text field called \(field) on the Mac screen. \(view.intro) I did not type. Tell me the field name again.", force: true)
                return
            }
            if fields.count > 1 {
                postScreenText(VibeScreen.manyLine(fields, query: field, in: view) + " I did not type." + idleTail, force: true)
                return
            }
            target = fields[0]
        }
        if let target {
            guard let after = await clickAndCheckFocus(target, secure: false) else {
                postScreenText("The \(target.label) field did not get focus, so I did not type.\(idleTail)", force: true)
                return
            }
            liveScreen = after
            await Keys.typeSlowly(text)
            try? await Task.sleep(nanoseconds: 250_000_000)
            postScreenText("I typed \"\(text)\" in the \(target.label) field. Step done.\(idleTail)", force: true)
            return
        }
        // No field named: use only the field that already has focus, after checking it is a text field.
        let fresh = await readLiveScreen() ?? view
        liveScreen = fresh
        guard fresh.source == .ax else {
            postScreenText("I cannot check which field has focus yet, so I did not type. Tell me the field name, for example: type hello in the name field.\(idleTail)", force: true)
            return
        }
        if fresh.focusedRole == "secure text field" {
            postScreenText("A password field has focus. Say type password so I use the saved password. I did not type.\(idleTail)", force: true)
            return
        }
        guard fresh.focusedRole == "text field" else {
            postScreenText("No text field has focus, so I did not type. Tell me the field name, for example: type hello in the name field.\(idleTail)", force: true)
            return
        }
        let focusedLabel = fresh.focusedLabel.isEmpty ? (fresh.lines.first(where: { $0.focused && $0.role == "text field" })?.label ?? "") : fresh.focusedLabel
        let textFields = VibeScreen.allControls(in: fresh).filter { $0.role == "text field" }
        guard !focusedLabel.isEmpty || textFields.count == 1 else {
            postScreenText("I cannot tell which text field has focus, so I did not type. Tell me the field name, for example: type hello in the name field.\(idleTail)", force: true)
            return
        }
        await Keys.typeSlowly(text)
        try? await Task.sleep(nanoseconds: 250_000_000)
        let name = focusedLabel.isEmpty ? textFields[0].label : focusedLabel
        postScreenText("I typed \"\(text)\" in the \(name) field. Step done.\(idleTail)", force: true)
    }

    /// Types a saved secret from the app keychain into the right focused field, through the same
    /// secure typing path. The value is never posted, spoken or logged.
    private func typeSavedOnScreen(_ field: VibeSavedField, view: MacScreenReading) async {
        guard VibeSettings.agentOn else {
            postScreenText("Agent off. The agent will not type in the Mac. You control it.", force: true, keepAwaiting: false)
            return
        }
        guard vmState == 1 else { add(.agent, .status, "The Mac is not running."); return }
        let secure: Bool
        let savePath: String
        let query: String
        let secret: String
        switch field {
        case .password:
            secure = true
            savePath = "Settings, Mac account"
            query = "password"
            secret = VibeSettings.setupPassword.isEmpty ? VibeSettings.macPassword : VibeSettings.setupPassword
        case .appleID:
            secure = false
            savePath = "Settings, Apple ID"
            query = "apple id"
            secret = VibeSettings.appleID
        case .applePassword:
            secure = true
            savePath = "Settings, Apple ID"
            query = "password"
            secret = VibeSettings.applePassword
        }
        guard !secret.isEmpty else {
            postScreenText("There is no saved value for this field. Save it in \(savePath) first. I did not type.\(idleTail)", force: true)
            return
        }
        var target: MacScreenItem? = nil
        if field == .appleID {
            let fields = VibeScreen.allControls(in: view).filter { $0.role == "text field" }
            let named = fields.filter { item in
                let k = item.key
                return k.contains("apple") || k.contains("email") || k.contains("account") || k.contains("address")
            }
            if named.count == 1 {
                target = named[0]
            } else if named.count > 1 {
                postScreenText(VibeScreen.manyLine(named, query: "Apple ID field", in: view) + " I did not type." + idleTail, force: true)
                return
            } else if view.source == .ax, view.focusedRole == "text field", view.focusedLabel.lowercased().contains("apple") || view.focusedLabel.lowercased().contains("email") || view.focusedLabel.lowercased().contains("account") {
                // Focused field is the Apple ID field; type without clicking.
                await Keys.typeSlowly(secret)
                try? await Task.sleep(nanoseconds: 250_000_000)
                postScreenText("Filled the Apple ID field from the saved keychain. I did not see or say the value. Step done.\(idleTail)", force: true)
                return
            } else {
                postScreenText("I did not find an Apple ID or email text field on the Mac screen. I did not type.\(idleTail)", force: true)
                return
            }
        } else {
            var secureFields = VibeScreen.allControls(in: view).filter { $0.role == "secure text field" }
            if secureFields.isEmpty { secureFields = VibeScreen.allControls(in: view).filter { $0.key.contains("password") } }
            let passwordFields = secureFields.filter { item in
                let k = item.key
                return !k.contains("verify") && !k.contains("confirm") && !k.contains("re enter") && !k.contains("again") && !k.contains("hint")
            }
            let pool = passwordFields.isEmpty ? secureFields : passwordFields
            if pool.count == 1 {
                target = pool[0]
            } else if pool.count > 1 {
                postScreenText(VibeScreen.manyLine(pool, query: "password field", in: view) + " I did not type." + idleTail, force: true)
                return
            } else {
                postScreenText("I did not find a password field on the Mac screen. I did not type.\(idleTail)", force: true)
                return
            }
        }
        guard let target else { return }
        guard let after = await clickAndCheckFocus(target, secure: secure) else {
            postScreenText("The \(target.label) field did not get focus, so I did not type.\(idleTail)", force: true)
            return
        }
        liveScreen = after
        await Keys.typeSlowly(secret)
        try? await Task.sleep(nanoseconds: 250_000_000)
        let name = field == .appleID ? "Apple ID" : target.label
        postScreenText("Filled the \(name) field from the saved keychain. I did not see or say the value. Step done.\(idleTail)", force: true)
    }

    /// Fills the Setup Assistant computer account form from the app keychain, one step at a time,
    /// and says each step it did and which step it is on. The password never appears in chat.
    private func fillAccountFromKeychain(view: MacScreenReading) async {
        guard VibeSettings.agentOn else {
            postScreenText("Agent off. The agent will not type in the Mac. You control it.", force: true, keepAwaiting: false)
            return
        }
        let fullName = VibeSettings.setupFullName
        let accountName = VibeSettings.setupAccountName
        let password = VibeSettings.setupPassword
        guard !fullName.isEmpty, !accountName.isEmpty, !password.isEmpty else {
            postScreenText("I need your Mac account details first. Open Settings, Mac account, and save your full name, account name and password. The password stays in the keychain. I did not type.\(idleTail)", force: true)
            return
        }
        struct Step { let title: String; let query: String; let value: String; let secure: Bool }
        var steps = [Step(title: "Full Name", query: "full name", value: fullName, secure: false),
                     Step(title: "Account Name", query: "account name", value: accountName, secure: false),
                     Step(title: "Password", query: "password", value: password, secure: true)]
        let hasVerify = view.options.contains { item in
            let k = item.key
            return k.contains("verify") || k.contains("re enter") || k.contains("confirm") || k.contains("again")
        }
        if hasVerify { steps.append(Step(title: "Verify Password", query: "verify", value: password, secure: true)) }
        let total = steps.count
        for (index, step) in steps.enumerated() {
            let stepNo = index + 1
            let current = await readLiveScreen() ?? view
            var matches = fieldItems(in: current, matching: step.query, secure: step.secure)
            if step.secure && step.query == "password" {
                let pwd = matches.filter { item in
                    let k = item.key
                    return !k.contains("verify") && !k.contains("confirm") && !k.contains("re enter") && !k.contains("again") && !k.contains("hint")
                }
                if !pwd.isEmpty { matches = pwd }
            }
            if step.query == "verify" && matches.isEmpty {
                matches = VibeScreen.allControls(in: current).filter { item in item.role == "secure text field" && (item.key.contains("verify") || item.key.contains("again") || item.key.contains("confirm") || item.key.contains("re enter")) }
            }
            guard let target = matches.first else {
                postScreenText("Step \(stepNo) of \(total) did not finish: I did not find the \(step.title) field on the Mac screen. I did not type. I am on step \(stepNo) of \(total).\(idleTail)", force: true, keepAwaiting: false)
                return
            }
            guard let after = await clickAndCheckFocus(target, secure: step.secure) else {
                postScreenText("Step \(stepNo) of \(total) did not finish: the \(step.title) field did not get focus, so I did not type. I am still on step \(stepNo) of \(total).\(idleTail)", force: true, keepAwaiting: false)
                return
            }
            liveScreen = after
            await Keys.typeSlowly(step.value)
            try? await Task.sleep(nanoseconds: 250_000_000)
            let secretNote = step.secure ? " I did not see or say the password." : ""
            if stepNo < total {
                postScreenText("Step \(stepNo) of \(total) done: filled \(step.title).\(secretNote) Next is step \(stepNo + 1) of \(total): \(steps[index + 1].title).", force: true)
            } else {
                postScreenText("Step \(stepNo) of \(total) done: filled \(step.title).\(secretNote)", force: true)
            }
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let beforeDone = await readLiveScreen() ?? view
        let primaryKeys: Set<String> = ["continue", "next", "create account", "done", "ok", "set up", "finish"]
        if let primary = VibeScreen.allControls(in: beforeDone).first(where: { primaryKeys.contains($0.key) }) {
            setupActing = true
            await VibeSetup.click(point: primary.point, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            setupActing = false
            let after = await readLiveScreen()
            if let after {
                liveScreen = after
                postScreenText("All \(total) steps done. Clicked \(primary.label). The Mac is on the \(after.place). \(after.shortLine)\(idleTail)", force: true)
            } else {
                postScreenText("All \(total) steps done. Clicked \(primary.label). I cannot read the Mac screen now. I am on the next step.\(idleTail)", force: true, keepAwaiting: false)
            }
        } else {
            Keys.press(28)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let after = await readLiveScreen()
            if let after {
                liveScreen = after
                postScreenText("All \(total) steps done. I pressed Return. The Mac is on the \(after.place). \(after.shortLine)\(idleTail)", force: true)
            } else {
                postScreenText("All \(total) steps done. I pressed Return. I cannot read the Mac screen now.\(idleTail)", force: true, keepAwaiting: false)
            }
        }
    }

    /// One click at the item's own place in the Mac, then read again and post the new line.
    private func actOnScreenItem(_ item: MacScreenItem) async {
        guard VibeSettings.agentOn else {
            postScreenText("Agent off. The agent will not click the Mac. You control it.", force: true, keepAwaiting: false)
            return
        }
        guard vmState == 1 else {
            add(.agent, .status, "The Mac is not running.")
            return
        }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        setupActing = true
        await VibeSetup.click(point: item.point, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        let after = await readLiveScreen()
        setupActing = false
        if let after {
            liveScreen = after
            postScreenText("Clicked \(item.label). \(after.shortLine)\(idleTail)", force: true)
        } else {
            postScreenText("I clicked \(item.label), but I cannot read the Mac screen now. \(lastReadDetail) Tell me what to do next.", force: true, keepAwaiting: false)
        }
    }

    /// Presses Return in the Mac for "next" or "continue" when there is no button to click.
    private func pressReturnOnScreen() async {
        guard VibeSettings.agentOn else {
            postScreenText("Agent off. The agent will not press keys in the Mac. You control it.", force: true, keepAwaiting: false)
            return
        }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        setupActing = true
        Keys.press(28)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        let after = await readLiveScreen()
        setupActing = false
        if let after {
            liveScreen = after
            postScreenText("Pressed Return. \(after.shortLine)\(idleTail)", force: true)
        } else {
            postScreenText("I pressed Return in the Mac, but I cannot read the Mac screen now. \(lastReadDetail) Tell me what to do next.", force: true, keepAwaiting: false)
        }
    }

    private func postScreenUnmatched(_ prompt: String, view: MacScreenReading) {
        let controls = VibeScreen.allControls(in: view)
        let picks = VibeScreen.listLine(controls, in: view)
        var line = "I did not find \"\(prompt)\" on the Mac screen. \(view.intro) "
        if !picks.isEmpty {
            line += "Controls I can read: \(picks)."
        } else {
            let labels = view.lines.filter { !$0.label.isEmpty }.prefix(8).map { $0.label }
            line += labels.isEmpty ? "I found no text or controls." : "I can read: \(labels.joined(separator: ", "))."
        }
        line += " Say a number or a word from that list.\(idleTail)"
        postScreenText(line, force: true)
    }

    /// Posts a screen line in the chat. The message bubble also speaks it through VoiceOver.
    func postScreenText(_ line: String, force: Bool = true, keepAwaiting: Bool = true) {
        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !force, clean == lastScreenPosted, Date().timeIntervalSince(lastScreenPostedAt) < 10 { return }
        lastScreenPosted = clean
        lastScreenPostedAt = Date()
        screenAwaitingAnswer = keepAwaiting
        add(.agent, .status, clean)
    }

    /// Reads the Mac screen once. After login with the helper running it uses the Mac
    /// accessibility tree through the agent. Before login it uses the Vision text reader.
    /// This only reads. It never clicks or types, so it also works with Agent off.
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
                        liveScreen = axView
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
            } else if busy || activeJobId != nil {
                note = "The Mac is busy with another task, and the text reader found nothing."
            } else {
                note = "The Mac agent did not answer, and the text reader found nothing."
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
        guard agentReady, axJobId == nil, !busy, activeJobId == nil else { return nil }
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

    /// Reads the Mac accessibility tree for the Settings Mac account fill button. It is read only:
    /// the existing `ax` job runs under its own id, so no agent turn starts and no chat message is added.
    /// Returns nil when the Mac is not running or the helper is not ready; the fill then reads the
    /// screen with the Setup Assistant screen reader instead.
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

    /// Posts one short line in the chat when the web remote starts or stops being used.
    func webRemoteNote(_ text: String) {
        add(.agent, .status, text)
    }

    /// Posts one short line in the chat about the iPad vault.
    func vaultNote(_ text: String) {
        add(.agent, .status, text)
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
        if agentReady, !busy, activeJobId == nil, axJobId == nil {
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

    /// The newest finished answer from the agent, for the web page's Read last answer button.
    private func lastAgentAnswer() -> String {
        messages.last { $0.role == .agent && $0.kind == .result }?.text ?? ""
    }

    /// Text and options for the web remote page. Read at most about once every 1.5 seconds.
    func webRemoteState() async -> WebRemoteState {
        let state = MacKeyboardState.shared
        let armed = VibeMacKey.ordered(state.armed).map(VibeMacKey.modifierName)
        let voKey = state.voiceOverKeyDown
        let agentIsOn = VibeSettings.agentOn
        let agentIsBusy = busy || planning
        let answer = lastAgentAnswer()
        guard vmState == 1, setupDisplayWidth > 0, setupDisplayHeight > 0 else {
            return WebRemoteState(running: false, line: "The Mac is not running.", items: [], voiceOverOn: macVoiceOverOn, armed: armed, voiceOverKeyOn: voKey, agentOn: agentIsOn, agentBusy: agentIsBusy, lastAnswer: answer)
        }
        let width = CGFloat(max(1, setupDisplayWidth)), height = CGFloat(max(1, setupDisplayHeight))
        let lead = agentOn ? "" : "Agent off. You control the Mac. "
        guard let view = await webRemoteReading() else {
            return WebRemoteState(running: true,
                                  line: lead + "I cannot read text on the Mac screen right now. Tap the picture to click.",
                                  items: [], voiceOverOn: macVoiceOverOn, armed: armed, voiceOverKeyOn: voKey, agentOn: agentIsOn, agentBusy: agentIsBusy, lastAnswer: answer)
        }
        let items = webRemoteList(view).enumerated().map { index, item in
            WebRemoteItem(id: index, label: item.label, spoken: item.spokenLabel,
                          kind: item.actionable ? "option" : "text",
                          x: Double(item.point.x / width), y: Double(item.point.y / height))
        }
        return WebRemoteState(running: true, line: lead + view.shortLine, items: items, voiceOverOn: macVoiceOverOn, armed: armed, voiceOverKeyOn: voKey, agentOn: agentIsOn, agentBusy: agentIsBusy, lastAnswer: answer)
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
        state.send(key: code, modifiers: [], keyLabel: label, useArmed: true, announce: false)
        let armedAfter = VibeMacKey.ordered(state.armed).map(VibeMacKey.modifierName)
        let full = (armedBefore.map(VibeMacKey.modifierName) + [label]).joined(separator: " ")
        return ["ok": true, "sent": full, "line": "Sent \(full) to the Mac.", "armed": armedAfter]
    }

    /// Agent request from the web page (1.7.0). With Agent on it goes to the same agent path as the
    /// phone chat, and the answer appears on the page and in the iPhone chat. With Agent off it says
    /// so and does nothing to the Mac.
    func webRemoteAgentAsk(_ text: String) -> [String: Any] {
        let prompt = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
        guard !prompt.isEmpty else {
            return ["ok": false, "error": "Type a request for the agent first.", "agentOn": VibeSettings.agentOn]
        }
        guard VibeSettings.agentOn else {
            let line = "Agent off. The agent will not touch the Mac. You control it."
            add(.agent, .status, line)
            return ["ok": true, "agentOn": false, "line": line]
        }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        send(prompt)
        return ["ok": true, "agentOn": true, "line": "Sent to the agent. The answer appears here and in the iPhone chat."]
    }

    /// The Stop button on the web page: stops the job the agent is running, the same as Stop in the chat.
    func webRemoteStopAgent() -> [String: Any] {
        let working = busy || planning || activeJobId != nil || !pendingPrompts.isEmpty
        guard working else { return ["ok": true, "stopped": false, "line": "The agent is not running a job."] }
        stopCurrentTask()
        return ["ok": true, "stopped": true, "line": "Asked the agent to stop. The current job is stopping."]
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
                // Only the line break: Return down, Return up, once. Nothing else.
                try? await Task.sleep(nanoseconds: 80_000_000)
                henge_vm_key(Keys.returnKey, 1)
                henge_vm_key(Keys.returnKey, 0)
            }
        }
        return ["ok": true, "text": clean, "withReturn": withReturn,
                "line": withReturn ? "Typed into the Mac and pressed Return." : "Typed into the Mac."]
    }
}
