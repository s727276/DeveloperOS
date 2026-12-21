import Foundation

/// Plain screen state passed to the local model. Foundation only, so the mock test can drive
/// the same brain code on CI without UIKit.
struct VibeScreenLine: Equatable {
    var label: String
    var role: String
    var value: String
    var selected: Bool
    var checked: Bool?
    var focused: Bool
}

struct VibeScreenState: Equatable {
    var place: String
    var app: String
    var focusedRole: String
    var focusedLabel: String
    var items: [VibeScreenLine]
}

/// What to do before typing normal text. Passwords only ever come from the app keychain.
enum VibeTypeRoute: Equatable {
    case allow
    case useSaved
    case refuse(String)
}

/// One action the local model asked for: a tool name and plain string arguments.
struct VibeAgentCall: Equatable {
    let tool: String
    let arguments: [String: String]
}

/// How one tool call ended.
enum VibeToolOutcome: Equatable {
    /// The action ran. The text goes back to the model and the loop continues.
    case continueWith(String)
    /// The action needs Andrew to pick or answer. The turn ends and his next words go on.
    case askUser(String)
    /// The task is finished. The text is the short spoken summary.
    case finished(String)
}

struct VibeAgentTurnResult: Equatable {
    let text: String
    let finished: Bool
    let steps: Int
}

/// The local model's instructions, prompt format, tool-call reader and safety rules.
/// Nothing here uses the network. The model is the only brain for agent turns.
enum VibeLocalBrain {
    static let maxSteps = 12
    static let maxMemoryEntries = 16

    static let tools: [String] = [
        "click", "scroll", "type_text", "type_saved", "press_key", "find",
        "run_shell", "request_install", "finish"
    ]

    static let systemPrompt: String = """
    You are the agent inside Developer OS on Andrew's iPhone. You control a hidden Mac for Andrew, who is blind and talks to you by voice. You see the Mac screen only as the text you are given. Decide one next action at a time and never guess.

    Reply with exactly one JSON object and nothing else. Use this shape:
    {"tool":"click","arguments":{"name":"Continue"}}
    or
    {"tool":"finish","arguments":{"summary":"Short plain summary for Andrew."}}

    Tools:
    - click: click one control on the Mac screen by its written name or number. Arguments: name (text on the control) or number (the number in the list). Never guess when there are several matches; the app asks Andrew and stops.
    - scroll: scroll the Mac screen. Arguments: direction (up or down), amount (small or big).
    - type_text: type normal text into a named text field. Arguments: text, field (the field's name, for example "name" or "full name"). The app clicks the field and checks focus first. It never types into an unfocused field and never types into a password field.
    - type_saved: fill a field from Andrew's keychain. Arguments: field (password, apple_id, or apple_password). Use this for every password and Apple ID field. Never ask for or type a password any other way.
    - press_key: press one key in the Mac. Arguments: key (return, tab, escape, space, delete, up, down, left, right, or one letter).
    - find: look for controls or text on the Mac screen without clicking. Arguments: query.
    - run_shell: run one shell command on the Mac inside its private Henge folder. Arguments: command, purpose (one short sentence for Andrew), timeout_seconds. Read the output before the next step. Put finished files in ~/Henge.
    - request_install: ask Andrew to approve installing a tool or app on the Mac. Arguments: name, purpose, command. Use it for Homebrew, Xcode and other software. Never install software with run_shell alone.
    - finish: end the request with a short spoken summary. Arguments: summary.

    Rules:
    - Andrew can start at any point, even while the Mac is early in Setup Assistant or still starting. Work out the steps from his words and the current screen. If the screen cannot be read yet, wait or say plainly what you need.
    - Click only a control that is on the current screen. If the control is not there, scroll or read the screen again.
    - Use the current screen and what you remember from earlier steps. Never repeat an action that already worked.
    - Never ask Andrew for his Mac password or Apple ID password in chat. Password fields are filled only with type_saved from the keychain. Never say a password in a reply.
    - Never type a password into a plain field.
    - Never run commands to bypass Setup Assistant. You may click its buttons by name, fill named fields and scroll.
    - Speak to Andrew in short, plain sentences. No markdown, no lists, no code blocks. Say what you found and what you will do next.
    - When the task is done, call finish with a short summary of what happened.
    """

    static let toolList: String = """
    Tools: click(name or number), scroll(direction: up|down, amount: small|big), type_text(text, field), type_saved(field: password|apple_id|apple_password), press_key(key), find(query), run_shell(command, purpose, timeout_seconds), request_install(name, purpose, command), finish(summary).
    """

    // MARK: Screen memory

    /// Turns what the app read on the Mac screen into short text for the model's memory.
    static func screenText(_ state: VibeScreenState) -> String {
        var parts: [String] = []
        parts.append("Place: \(state.place.isEmpty ? "Mac screen" : state.place).")
        if !state.app.isEmpty { parts.append("Front app: \(state.app).") }
        if state.focusedRole.isEmpty {
            parts.append("Focused control: none.")
        } else if state.focusedLabel.isEmpty {
            parts.append("Focused control: \(state.focusedRole).")
        } else {
            parts.append("Focused control: \(state.focusedRole) named \(state.focusedLabel).")
        }
        var lines: [String] = []
        for item in state.items.prefix(42) {
            let label = item.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if label.isEmpty { continue }
            var line = "- \(label)"
            if !item.role.isEmpty { line += " [\(item.role)]" }
            if item.checked == true { line += " checked" }
            else if item.selected { line += " selected" }
            if item.focused { line += " focused" }
            if !item.value.isEmpty, item.value != label, item.role != "text", item.role != "secure text field" {
                line += " value: \(String(item.value.prefix(80)))"
            }
            lines.append(line)
        }
        if lines.isEmpty {
            parts.append("Items on screen: none that I can read.")
        } else {
            parts.append("Items on screen:\n" + lines.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n")
    }

    // MARK: Prompt

    static func userMessage(prompt: String, screen: String, memory: [String]) -> String {
        var parts: [String] = []
        parts.append("Current Mac screen:\n\(screen)")
        let recent = memory.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !recent.isEmpty {
            parts.append("What you remember from earlier steps:\n" + recent.joined(separator: "\n"))
        }
        parts.append("Andrew said: \(prompt)")
        parts.append("Choose the next step. Reply with one JSON tool call, or call finish.")
        return parts.joined(separator: "\n\n")
    }

    /// Qwen2.5 chat format with the built-in system prompt, or a custom one for the test button.
    static func prompt(userMessage: String, system: String = systemPrompt) -> String {
        "<|im_start|>system\n\(system)\n<|im_end|>\n<|im_start|>user\n\(userMessage)\n<|im_end|>\n<|im_start|>assistant\n"
    }

    // MARK: Reading the model's answer

    private static let toolAliases: [String: String] = [
        "click": "click", "tap": "click", "press_button": "click",
        "scroll": "scroll",
        "type": "type_text", "type_text": "type_text", "type-text": "type_text", "typeinto": "type_text",
        "type_into": "type_text", "type_field": "type_text",
        "type_saved": "type_saved", "type-saved": "type_saved", "typesaved": "type_saved",
        "fill_saved": "type_saved", "type_password": "type_saved",
        "press_key": "press_key", "press-key": "press_key", "key": "press_key", "press": "press_key",
        "find": "find", "find_control": "find", "find_controls": "find", "read_screen": "find",
        "run_shell": "run_shell", "run-shell": "run_shell", "run": "run_shell", "shell": "run_shell",
        "request_install": "request_install", "request-install": "request_install", "install": "request_install",
        "finish": "finish", "done": "finish", "answer": "finish", "respond": "finish"
    ]

    /// Finds the first JSON object in the answer that has a tool name, even when the model
    /// adds a code fence or text around it.
    static func parseCall(_ raw: String) -> VibeAgentCall? {
        var searchStart = raw.startIndex
        while searchStart < raw.endIndex, let open = raw[searchStart...].firstIndex(of: "{") {
            if let end = closingBrace(in: raw, from: open) {
                if let call = callFromJSON(String(raw[open...end])) { return call }
                searchStart = raw.index(after: open)
            } else {
                break
            }
        }
        return nil
    }

    private static func closingBrace(in text: String, from start: String.Index) -> String.Index? {
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < text.endIndex {
            let ch = text[index]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
            } else {
                if ch == "\"" { inString = true }
                else if ch == "{" { depth += 1 }
                else if ch == "}" {
                    depth -= 1
                    if depth == 0 { return index }
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    private static func callFromJSON(_ candidate: String) -> VibeAgentCall? {
        guard let data = candidate.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let rawName = (object["tool"] as? String) ?? (object["name"] as? String)
            ?? (object["action"] as? String) ?? (object["function"] as? String)
        guard let rawName, !rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let lowered = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tool = toolAliases[lowered] ?? lowered
        var rawArgs: Any? = object["arguments"] ?? object["parameters"] ?? object["args"] ?? object["params"]
        // Some models send the arguments as a JSON string.
        if let argText = rawArgs as? String,
           let argData = argText.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: argData) as? [String: Any] {
            rawArgs = parsed
        }
        var args: [String: String] = [:]
        if let dict = rawArgs as? [String: Any] {
            for (key, value) in dict {
                args[key.lowercased()] = stringValue(value)
            }
        }
        // "arguments": {"arguments": {...}} wrapper from some tool templates.
        if let nested = rawArgs as? [String: Any], let inner = nested["arguments"] as? [String: Any], args.count == 1 {
            for (key, value) in inner { args[key.lowercased()] = stringValue(value) }
        }
        return VibeAgentCall(tool: tool, arguments: args)
    }

    private static func stringValue(_ value: Any) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber {
            let d = n.doubleValue
            if d.rounded() == d { return String(Int64(d)) }
            return String(d)
        }
        if let b = value as? Bool { return b ? "true" : "false" }
        if let array = value as? [Any] { return array.map { stringValue($0) }.joined(separator: ", ") }
        if let data = try? JSONSerialization.data(withJSONObject: value), let s = String(data: data, encoding: .utf8) { return s }
        return ""
    }

    /// The plain words to speak when the model answered without a tool call.
    static func finalText(_ raw: String) -> String {
        var text = raw
        // Remove complete <tool_call> blocks and stray tags.
        while let start = text.range(of: "<tool_call>"), let end = text.range(of: "</tool_call>", range: start.upperBound..<text.endIndex) {
            text.removeSubrange(start.lowerBound..<end.upperBound)
        }
        text = text.replacingOccurrences(of: "<|im_end|>", with: "")
        text = text.replacingOccurrences(of: "<|im_start|>", with: "")
        text = text.replacingOccurrences(of: "assistant", with: "", options: [.anchored])
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix("```") || text.hasPrefix("`") {
            if let lineBreak = text.firstIndex(of: "\n"), text.hasPrefix("```") {
                text = String(text[text.index(after: lineBreak)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                text.removeFirst()
            }
        }
        while text.hasSuffix("```") { text.removeLast(3) }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " \"`"))
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let joined = lines.joined(separator: " ")
        if joined.count > 1200 { return String(joined.prefix(1200)) + "..." }
        return joined
    }

    // MARK: Safety and argument helpers

    /// Maps scroll words to the app's scroll moves: upSmall, upBig, downSmall, downBig.
    static func scrollMove(direction: String, amount: String) -> String {
        let d = direction.lowercased()
        let a = amount.lowercased()
        let up = d.contains("up") || d.contains("top") || d.contains("back") || d.contains("above")
        let big = a.contains("big") || a.contains("large") || a.contains("much") || a.contains("lot")
            || a.contains("page") || a.contains("far") || a.contains("more") || a.contains("many")
        if up { return big ? "upBig" : "upSmall" }
        return big ? "downBig" : "downSmall"
    }

    /// Decides what type_text may do with the given text and field.
    /// A saved secret is never typed as plain text. A password field only accepts the keychain value.
    static func typeRoute(fieldLabel: String, text: String, savedSecrets: [String]) -> VibeTypeRoute {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return .refuse("The text was empty, so I did not type.") }
        let saved = savedSecrets.filter { !$0.isEmpty }
        for secret in saved {
            if clean == secret || (secret.count >= 4 && clean.contains(secret)) {
                return .useSaved
            }
        }
        let field = fieldLabel.lowercased()
        if field.contains("password") || field.contains("passcode") || field.contains("secure") {
            return .useSaved
        }
        return .allow
    }
}

/// The agent turn loop. It reads the Mac screen, asks the local model for one tool call,
/// runs it through the app, remembers what was on screen, and repeats until the model finishes
/// or asks Andrew a question. A mock can replace the screen, the actions and the model.
enum VibeLocalAgentLoop {
    @MainActor
    static func run(prompt: String,
                    memory: [String],
                    maxSteps: Int = VibeLocalBrain.maxSteps,
                    savedSecrets: [String],
                    readScreen: @escaping () async -> VibeScreenState?,
                    act: @escaping (VibeAgentCall) async -> VibeToolOutcome,
                    generate: @escaping (String) async -> String) async -> (result: VibeAgentTurnResult, memory: [String]) {
        var mem = memory
        var steps = 0
        while steps < maxSteps {
            let state = await readScreen()
            let screen = state.map { VibeLocalBrain.screenText($0) } ?? "I cannot read the Mac screen now."
            mem.append("Screen: " + String(screen.prefix(500)))
            mem = tailMemory(mem)
            let earlier = Array(mem.dropLast())
            let user = VibeLocalBrain.userMessage(prompt: prompt, screen: screen, memory: earlier)
            let raw = await generate(VibeLocalBrain.prompt(userMessage: user))
            steps += 1

            guard let call = VibeLocalBrain.parseCall(raw) else {
                let text = VibeLocalBrain.finalText(raw)
                let line = text.isEmpty ? "The model gave no answer." : text
                mem.append("Answer: " + String(line.prefix(400)))
                mem = tailMemory(mem)
                return (VibeAgentTurnResult(text: line, finished: true, steps: steps), mem)
            }

            var effective = call
            if call.tool == "type_text" {
                let field = call.arguments["field"] ?? ""
                let text = call.arguments["text"] ?? call.arguments["value"] ?? ""
                switch VibeLocalBrain.typeRoute(fieldLabel: field, text: text, savedSecrets: savedSecrets) {
                case .allow:
                    break
                case .useSaved:
                    effective = VibeAgentCall(tool: "type_saved", arguments: ["field": field.lowercased().contains("apple") ? "apple_password" : "password"])
                    mem.append("Safety: I did not type that text as plain text. I used type_saved from the keychain.")
                    mem = tailMemory(mem)
                case .refuse(let why):
                    mem.append("Refused type_text: " + why)
                    mem = tailMemory(mem)
                    continue
                }
            }

            let outcome = await act(effective)
            switch outcome {
            case .continueWith(let note):
                mem.append("\(effective.tool): " + String(note.prefix(500)))
                mem = tailMemory(mem)
                continue
            case .askUser(let question):
                mem.append("\(effective.tool): asked Andrew a question and stopped.")
                mem = tailMemory(mem)
                return (VibeAgentTurnResult(text: question, finished: false, steps: steps), mem)
            case .finished(let summary):
                let clean = summary.trimmingCharacters(in: .whitespacesAndNewlines)
                let line = clean.isEmpty ? "I finished." : clean
                mem.append("Finished: " + String(line.prefix(400)))
                mem = tailMemory(mem)
                return (VibeAgentTurnResult(text: line, finished: true, steps: steps), mem)
            }
        }
        let line = "I reached the step limit for one request. Tell me to keep going and I will continue."
        return (VibeAgentTurnResult(text: line, finished: false, steps: steps), mem)
    }

    private static func tailMemory(_ memory: [String]) -> [String] {
        if memory.count <= VibeLocalBrain.maxMemoryEntries { return memory }
        return Array(memory.suffix(VibeLocalBrain.maxMemoryEntries))
    }
}
