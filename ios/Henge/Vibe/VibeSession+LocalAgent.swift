import Foundation
import SwiftUI
import UIKit

extension VibeSession {
    // MARK: Local model agent (2.5.0)

    /// Stops a waiting install approval from the local agent.
    func stopLocalApproval() {
        if let cont = localApprovalContinuation {
            localApprovalContinuation = nil
            cont.resume(returning: false)
        }
    }

    /// Reads the Mac screen as plain state for the local model and remembers it.
    private func localScreenState() async -> VibeScreenState? {
        guard vmState == 1 else { return nil }
        guard let view = await readLiveScreen() else { return nil }
        liveScreen = view
        var seen = Set<String>()
        var items: [VibeScreenLine] = []
        for item in view.lines + view.options where !seen.contains(item.id) {
            seen.insert(item.id)
            items.append(VibeScreenLine(label: item.label, role: item.role, value: item.value,
                                        selected: item.selected, checked: item.checked, focused: item.focused))
            if items.count >= 48 { break }
        }
        return VibeScreenState(place: view.place, app: view.appName, focusedRole: view.focusedRole,
                               focusedLabel: view.focusedLabel, items: items)
    }

    /// Runs one agent turn: the local model gets the Mac screen state and chooses each tool.
    func runLocalTurn(prompt: String) async {
        let savedSecrets = [VibeSettings.setupPassword, VibeSettings.macPassword, VibeSettings.applePassword].filter { !$0.isEmpty }
        let outcome = await VibeLocalAgentLoop.run(
            prompt: prompt,
            memory: agentMemory,
            maxSteps: VibeLocalBrain.maxSteps,
            savedSecrets: savedSecrets,
            readScreen: { [weak self] in await self?.localScreenState() },
            act: { [weak self] call in
                guard let self else { return .finished("The agent is not ready.") }
                return await self.localAct(call)
            },
            generate: { modelPrompt in
                do {
                    return try await VibeLocalModelRunner.shared.generate(
                        prompt: modelPrompt,
                        maxTokens: VibeLocalModelCatalog.maxOutputTokens,
                        temperature: 0.2)
                } catch {
                    return "Problem. " + VibeLocalModelRunner.spoken(error)
                }
            }
        )
        if Task.isCancelled {
            planning = false
            localTurnTask = nil
            VibeLocalModelRunner.shared.unloadIfStorageHeavy()
            return
        }
        agentMemory = outcome.memory
        UserDefaults.standard.set(Array(agentMemory.suffix(VibeLocalBrain.maxMemoryEntries)), forKey: Self.agentMemoryKey)
        let result = outcome.result
        if result.finished, result.text.hasPrefix("Problem. ") {
            let why = String(result.text.dropFirst("Problem. ".count))
            add(.agent, .error, why)
            announce("Problem. \(why)")
        } else if result.finished {
            add(.agent, .result, result.text)
            announce("Agent finished. \(result.text)")
            if result.text.lowercased().contains("ipa") {
                Task { [weak self] in
                    _ = await Task.detached(priority: .utility) { Sharing.syncDropToShared() }.value
                    guard let self, !Task.isCancelled else { return }
                    self.builtIPA = Sharing.newestIPA()
                }
            }
        } else {
            screenAwaitingAnswer = true
            add(.agent, .status, result.text)
        }
        planning = false
        localTurnTask = nil
        VibeLocalModelRunner.shared.unloadIfStorageHeavy()
        if VibeSettings.agentOn, !pendingLocalPrompts.isEmpty {
            dispatchLocalPrompt()
        }
    }

    /// Runs one tool call chosen by the local model and returns what it should see next.
    private func localAct(_ call: VibeAgentCall) async -> VibeToolOutcome {
        guard VibeSettings.agentOn else { return .finished("Agent off. The agent will not touch the Mac.") }
        switch call.tool {
        case "click":
            let number = Int(call.arguments["number"] ?? call.arguments["index"] ?? "")
            let name = call.arguments["name"] ?? call.arguments["label"] ?? call.arguments["target"] ?? ""
            return await localClick(name: name, number: number)
        case "scroll":
            return await localScroll(direction: call.arguments["direction"] ?? call.arguments["to"] ?? "down",
                                     amount: call.arguments["amount"] ?? call.arguments["by"] ?? "small")
        case "type_text":
            let field = call.arguments["field"] ?? call.arguments["into"] ?? ""
            return await localTypeText(text: call.arguments["text"] ?? call.arguments["value"] ?? "",
                                       field: field.isEmpty ? nil : field)
        case "type_saved":
            return await localTypeSaved(field: call.arguments["field"] ?? call.arguments["name"] ?? "password")
        case "press_key":
            return await localPressKey(name: call.arguments["key"] ?? call.arguments["name"] ?? "return")
        case "find":
            return await localFind(query: call.arguments["query"] ?? call.arguments["text"] ?? "")
        case "run_shell":
            let timeout = Double(call.arguments["timeout_seconds"] ?? "") ?? 180
            return await localRunShell(command: call.arguments["command"] ?? "",
                                       purpose: call.arguments["purpose"] ?? "Running a command on the Mac.",
                                       timeout: timeout)
        case "request_install":
            return await localRequestInstall(name: call.arguments["name"] ?? "a tool",
                                             purpose: call.arguments["purpose"] ?? "The agent needs this tool.",
                                             command: call.arguments["command"] ?? "")
        case "finish":
            return .finished(call.arguments["summary"] ?? "I finished.")
        default:
            return .continueWith("Unknown tool \(call.tool). Use click, scroll, type_text, type_saved, press_key, find, run_shell, request_install, or finish.")
        }
    }

    /// Clicks one control by its written name or number. If several match it asks Andrew
    /// which one and never guesses.
    private func localClick(name: String, number: Int?) async -> VibeToolOutcome {
        guard vmState == 1 else { return .continueWith("The Mac is not running. Start the Mac first.") }
        guard let view = await readLiveScreen() else {
            return .continueWith("I cannot read the Mac screen now. \(lastReadDetail)")
        }
        liveScreen = view
        var item: MacScreenItem?
        if let number {
            let picks = view.numbered
            guard number >= 1, number <= picks.count else {
                return .continueWith("There is no option number \(number) on the screen. There are \(picks.count) numbered options.")
            }
            item = picks[number - 1]
        } else {
            let key = MacScreenReading.clean(name)
            guard !key.isEmpty else { return .continueWith("I need the name of the control to click.") }
            var matches = VibeScreen.findMatches(name, in: view)
            if matches.isEmpty {
                matches = VibeScreen.allControls(in: view).filter { $0.key == key || $0.key.contains(key) }
            }
            if matches.isEmpty {
                let controls = VibeScreen.listLine(VibeScreen.allControls(in: view), in: view)
                let list = controls.isEmpty ? "none" : controls
                return .continueWith("I did not find \(name) on the Mac screen. \(view.intro) Controls I can read: \(list). I did not click.")
            }
            if matches.count > 1 {
                let q = MacScreenReading.clean(name)
                screenAwaitingAnswer = true
                return .askUser(VibeScreen.manyLine(matches, query: q.isEmpty ? "that" : q, in: view) + " I did not click yet.")
            }
            item = matches[0]
        }
        guard let target = item else { return .continueWith("I did not find that on the Mac screen. I did not click.") }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        setupActing = true
        await VibeSetup.click(point: target.point, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        setupActing = false
        add(.agent, .status, "Clicked \(target.label).")
        if let after = await readLiveScreen() {
            liveScreen = after
            return .continueWith("Clicked \(target.label). The Mac is now on the \(after.place).")
        }
        return .continueWith("Clicked \(target.label), but I cannot read the Mac screen now. \(lastReadDetail)")
    }

    private func localScroll(direction: String, amount: String) async -> VibeToolOutcome {
        guard vmState == 1 else { return .continueWith("The Mac is not running. Start the Mac first.") }
        let moveName = VibeLocalBrain.scrollMove(direction: direction, amount: amount)
        let move: VibeScrollMove
        switch moveName {
        case "upBig": move = .upBig
        case "upSmall": move = .upSmall
        case "downBig": move = .downBig
        default: move = .downSmall
        }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        setupActing = true
        await VibeSetup.scroll(dy: move.dy, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
        try? await Task.sleep(nanoseconds: 850_000_000)
        let after = await readLiveScreen()
        setupActing = false
        add(.agent, .status, "Scrolled \(move.spoken).")
        if let after {
            liveScreen = after
            return .continueWith("Scrolled \(move.spoken). The Mac is now on the \(after.place).")
        }
        return .continueWith("Scrolled \(move.spoken), but I cannot read the Mac screen now. \(lastReadDetail)")
    }

    /// Types normal text only into a named field after focus is checked, or into the focused
    /// text field. Passwords never go through this path.
    private func localTypeText(text: String, field: String?) async -> VibeToolOutcome {
        guard vmState == 1 else { return .continueWith("The Mac is not running. Start the Mac first.") }
        let clean = text
        guard !clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .continueWith("The text was empty, so I did not type.")
        }
        for secret in [VibeSettings.setupPassword, VibeSettings.macPassword, VibeSettings.applePassword] where !secret.isEmpty {
            if clean == secret || clean.contains(secret) {
                return .continueWith("I did not type that text as plain text. A saved password is used only through type_saved.")
            }
        }
        guard let view = await readLiveScreen() else {
            return .continueWith("I cannot read the Mac screen now. \(lastReadDetail) I did not type.")
        }
        liveScreen = view
        if let field, !MacScreenReading.clean(field).isEmpty {
            let fields = fieldItems(in: view, matching: field, secure: false)
            if fields.isEmpty {
                return .continueWith("I did not find a plain text field called \(field) on the Mac screen. I did not type. Passwords are filled only through type_saved.")
            }
            if fields.count > 1 {
                let q = MacScreenReading.clean(field)
                screenAwaitingAnswer = true
                return .askUser(VibeScreen.manyLine(fields, query: q, in: view) + " I did not type. Which field do you mean?")
            }
            let target = fields[0]
            guard let after = await clickAndCheckFocus(target, secure: false) else {
                return .continueWith("The \(target.label) field did not get focus, so I did not type.")
            }
            liveScreen = after
            await Keys.typeSlowly(clean)
            try? await Task.sleep(nanoseconds: 250_000_000)
            add(.agent, .status, "Typed \(clean) in the \(target.label) field.")
            return .continueWith("Typed \(clean) in the \(target.label) field.")
        }
        let fresh = await readLiveScreen() ?? view
        liveScreen = fresh
        guard fresh.source == .ax else {
            return .continueWith("I cannot check which field has focus yet, so I did not type. Give the field name, for example name.")
        }
        if fresh.focusedRole == "secure text field" {
            return .continueWith("A password field has focus. Use type_saved with field password. I did not type.")
        }
        guard fresh.focusedRole == "text field" else {
            return .continueWith("No text field has focus, so I did not type. Give the field name.")
        }
        let focusedLabel = fresh.focusedLabel.isEmpty ? (fresh.lines.first(where: { $0.focused && $0.role == "text field" })?.label ?? "") : fresh.focusedLabel
        let textFields = VibeScreen.allControls(in: fresh).filter { $0.role == "text field" }
        guard !focusedLabel.isEmpty || textFields.count == 1 else {
            return .continueWith("I cannot tell which text field has focus, so I did not type. Give the field name.")
        }
        await Keys.typeSlowly(clean)
        try? await Task.sleep(nanoseconds: 250_000_000)
        let name = focusedLabel.isEmpty ? textFields[0].label : focusedLabel
        add(.agent, .status, "Typed \(clean) in the \(name) field.")
        return .continueWith("Typed \(clean) in the \(name) field.")
    }

    /// Fills a password or Apple ID field from the app keychain only. The value never appears
    /// in the chat, a status line, a log or the model's memory.
    private func localTypeSaved(field rawField: String) async -> VibeToolOutcome {
        guard vmState == 1 else { return .continueWith("The Mac is not running. Start the Mac first.") }
        let f = MacScreenReading.clean(rawField)
        let kind: VibeSavedField
        if f.contains("apple") && f.contains("pass") { kind = .applePassword }
        else if f.contains("apple") { kind = .appleID }
        else { kind = .password }
        let secret: String
        let savePath: String
        let secure: Bool
        switch kind {
        case .password:
            secure = true
            savePath = "Settings, Mac account"
            secret = VibeSettings.setupPassword.isEmpty ? VibeSettings.macPassword : VibeSettings.setupPassword
        case .appleID:
            secure = false
            savePath = "Settings, Apple ID"
            secret = VibeSettings.appleID
        case .applePassword:
            secure = true
            savePath = "Settings, Apple ID"
            secret = VibeSettings.applePassword
        }
        guard !secret.isEmpty else {
            return .continueWith("There is no saved value for this field. Save it in \(savePath) first. I did not type.")
        }
        guard let view = await readLiveScreen() else {
            return .continueWith("I cannot read the Mac screen now. \(lastReadDetail) I did not type.")
        }
        liveScreen = view
        var target: MacScreenItem?
        if kind == .appleID {
            let fields = VibeScreen.allControls(in: view).filter { $0.role == "text field" }
            let named = fields.filter { item in
                let k = item.key
                return k.contains("apple") || k.contains("email") || k.contains("account") || k.contains("address")
            }
            if named.count == 1 {
                target = named[0]
            } else if named.count > 1 {
                screenAwaitingAnswer = true
                return .askUser(VibeScreen.manyLine(named, query: "Apple ID field", in: view) + " I did not type.")
            } else if view.source == .ax, view.focusedRole == "text field",
                      view.focusedLabel.lowercased().contains("apple") || view.focusedLabel.lowercased().contains("email") || view.focusedLabel.lowercased().contains("account") {
                await Keys.typeSlowly(secret)
                try? await Task.sleep(nanoseconds: 250_000_000)
                add(.agent, .status, "Filled the Apple ID field from the saved keychain.")
                return .continueWith("Filled the Apple ID field from the saved keychain. The value is not shown.")
            } else {
                return .continueWith("I did not find an Apple ID or email text field on the Mac screen. I did not type.")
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
                screenAwaitingAnswer = true
                return .askUser(VibeScreen.manyLine(pool, query: "password field", in: view) + " I did not type.")
            } else {
                return .continueWith("I did not find a password field on the Mac screen. I did not type.")
            }
        }
        guard let target else { return .continueWith("I did not find that field. I did not type.") }
        guard let after = await clickAndCheckFocus(target, secure: secure) else {
            return .continueWith("The \(target.label) field did not get focus, so I did not type.")
        }
        liveScreen = after
        await Keys.typeSlowly(secret)
        try? await Task.sleep(nanoseconds: 250_000_000)
        let name = kind == .appleID ? "Apple ID" : target.label
        add(.agent, .status, "Filled the \(name) field from the saved keychain.")
        return .continueWith("Filled the \(name) field from the saved keychain. The value is not shown.")
    }

    private func localPressKey(name: String) async -> VibeToolOutcome {
        guard vmState == 1 else { return .continueWith("The Mac is not running. Start the Mac first.") }
        let lower = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let code: UInt16
        let label: String
        switch lower {
        case "return", "enter": code = Keys.returnKey; label = "Return"
        case "tab": code = Keys.tab; label = "Tab"
        case "esc", "escape": code = Keys.escape; label = "Escape"
        case "space": code = Keys.space; label = "Space"
        case "delete", "backspace": code = Keys.backspace; label = "Delete"
        case "up": code = Keys.up; label = "Up Arrow"
        case "down": code = Keys.down; label = "Down Arrow"
        case "left": code = Keys.left; label = "Left Arrow"
        case "right": code = Keys.right; label = "Right Arrow"
        default:
            if lower.count == 1, let c = lower.first, let k = Keys.code(for: c) {
                code = k
                label = String(c).uppercased()
            } else {
                return .continueWith("I do not know the key \(name).")
            }
        }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        setupActing = true
        Keys.press(code)
        try? await Task.sleep(nanoseconds: 900_000_000)
        setupActing = false
        add(.agent, .status, "Pressed \(label).")
        if let after = await readLiveScreen() {
            liveScreen = after
            return .continueWith("Pressed \(label). The Mac is now on the \(after.place).")
        }
        return .continueWith("Pressed \(label).")
    }

    private func localFind(query: String) async -> VibeToolOutcome {
        guard vmState == 1 else { return .continueWith("The Mac is not running. Start the Mac first.") }
        guard let view = await readLiveScreen() else {
            return .continueWith("I cannot read the Mac screen now. \(lastReadDetail)")
        }
        liveScreen = view
        let items = VibeScreen.find(query.isEmpty ? nil : query, in: view)
        if items.isEmpty {
            return .continueWith("I did not find \(query) on the Mac screen. \(view.intro)")
        }
        if items.count == 1 {
            return .continueWith("I found one match: \(items[0].spokenLabel). It is on the \(view.place).")
        }
        return .continueWith("I found \(items.count) matches: \(VibeScreen.listLine(items, in: view)).")
    }

    private func localRunShell(command: String, purpose: String, timeout: Double) async -> VibeToolOutcome {
        guard vmState == 1, agentReady else {
            return .continueWith("The Mac helper is not ready yet. Wait for the Mac to finish starting.")
        }
        guard VibeSettings.agentOn else { return .finished("Agent off. The agent will not touch the Mac.") }
        let clean = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return .continueWith("The command was empty.") }
        let why = purpose.isEmpty ? "Running a command on the Mac." : purpose
        add(.agent, .status, why)
        add(.agent, .command, clean)
        let seconds = max(1, min(1800, timeout))
        let result = await runMacPipeline(summary: why, planSteps: [["purpose": why, "command": clean, "timeout": seconds]])
        let tail = String(result.output.suffix(4000))
        return .continueWith("Exit status: \(result.ok ? "success" : "failed").\n\(tail)")
    }

    private func localRequestInstall(name: String, purpose: String, command: String) async -> VibeToolOutcome {
        guard vmState == 1, agentReady else {
            return .continueWith("The Mac helper is not ready yet. Wait for the Mac to finish starting.")
        }
        guard VibeSettings.agentOn else { return .finished("Agent off. The agent will not touch the Mac.") }
        let cleanCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCommand.isEmpty else { return .continueWith("The install command was empty.") }
        let toolName = name.isEmpty ? "a tool" : name
        let why = purpose.isEmpty ? "The agent needs this tool." : purpose
        let jobId = "local-" + UUID().uuidString
        pendingApproval = VibeInstallRequest(name: toolName, purpose: why, command: cleanCommand, jobId: jobId)
        add(.agent, .status, "The agent asks to install \(toolName). \(why) Approve or deny in the app.")
        let approved: Bool = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            localApprovalContinuation = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000_000)
                guard let self, self.pendingApproval?.jobId == jobId else { return }
                self.pendingApproval = nil
                if let cont = self.localApprovalContinuation {
                    self.localApprovalContinuation = nil
                    cont.resume(returning: false)
                }
                self.add(.agent, .status, "No answer about installing \(toolName), so I did not install it.")
            }
        }
        if pendingApproval?.jobId == jobId { pendingApproval = nil }
        if !approved {
            return .continueWith("The user denied installing \(toolName). Do not try again in this request.")
        }
        add(.agent, .status, "Approved. Installing \(toolName).")
        add(.agent, .command, cleanCommand)
        let result = await runMacPipeline(summary: why, planSteps: [["purpose": "Installing \(toolName).", "command": cleanCommand, "timeout": 1800]])
        let tail = String(result.output.suffix(4000))
        return .continueWith("Exit status: \(result.ok ? "success" : "failed").\n\(tail)")
    }
}
