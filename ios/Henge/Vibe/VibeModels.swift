import Foundation
import UIKit

#if canImport(FoundationModels)
import FoundationModels
#endif

/// The free Apple model runs on the iPhone. It plans the work and writes small code edits as shell
/// commands. The commands then go to the hidden Mac's agent. No API key and no network are used.
///
/// Planning is built to fail softly: it checks availability before every attempt, retries a
/// transient failure with a fresh session, maps model errors to short plain sentences, and uses a
/// small built-in plan on the iPhone for simple requests when the model still cannot answer.
enum AppleModelPlanner {
    struct Step: Codable {
        let purpose: String
        let command: String
    }

    struct Plan: Codable {
        let summary: String
        let steps: [Step]
    }

    struct PlanError: LocalizedError {
        let spoken: String
        var errorDescription: String? { spoken }
    }

    private enum Failure {
        case retry
        case notReady
        case stop(String)
        case cancelled
    }

    private static let genericFailure = "The free Apple model could not make a plan just now. Try again, or choose the Network model in Settings."
    private static let notReadyFailure = "The free Apple model is still getting ready. Wait a moment and try again, or choose the Network model in Settings."
    private static let lastTryKey = "vibe.appleModelLastTry"

    /// Short status line for Settings: one of the plain states Andrew asked for.
    static var statusLine: String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                return model.supportsLocale(Locale.current) ? "Available and ready." : "Language not supported."
            case .unavailable(.deviceNotEligible):
                return "Device not supported."
            case .unavailable(.appleIntelligenceNotEnabled):
                return "Apple Intelligence is off."
            case .unavailable(.modelNotReady):
                return "Model is downloading or not ready."
            @unknown default:
                return "Not available right now."
            }
        }
        #endif
        return "Needs iOS 26 or later."
    }

    static var statusText: String { statusLine }

    /// nil when the free Apple model can plan now; otherwise a short plain reason to speak.
    static var availabilityMessage: String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                break
            case .unavailable(.deviceNotEligible):
                return "This iPhone does not support the free Apple model. Choose the Network model in Settings."
            case .unavailable(.appleIntelligenceNotEnabled):
                return "The free Apple model needs Apple Intelligence. Turn it on in iPhone Settings, then try again, or choose the Network model in Settings."
            case .unavailable(.modelNotReady):
                return notReadyFailure
            @unknown default:
                return "The free Apple model is not available right now. Choose the Network model in Settings."
            }
            if !model.supportsLocale(Locale.current) {
                return "The free Apple model does not support this language yet. Use English, or choose the Network model in Settings."
            }
            return nil
        }
        #endif
        return "The free Apple model needs iOS 26 or later. Choose the Network model in Settings."
    }

    /// True when the FoundationModels framework can be loaded on this device.
    static var frameworkPresent: Bool {
        let paths = ["/System/Library/Frameworks/FoundationModels.framework/FoundationModels",
                     "/System/Library/PrivateFrameworks/FoundationModels.framework/FoundationModels"]
        return paths.contains { dlopen($0, RTLD_LAZY) != nil }
    }

    /// What the last planning try did, saved across launches for the Settings diagnostic line.
    static var lastTryLine: String {
        UserDefaults.standard.string(forKey: lastTryKey) ?? "No try yet."
    }

    private static func record(_ text: String) {
        UserDefaults.standard.set(text, forKey: lastTryKey)
    }

    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        var text = "\(ns.domain) code \(ns.code)"
        let detail = String(describing: error)
        if !detail.isEmpty { text += ": \(detail)" }
        let clean = text.replacingOccurrences(of: "\n", with: " ")
        return String(clean.prefix(200))
    }

    /// A plain line for Andrew to read aloud. It names the device, system, framework, real
    /// availability, language state and the exact last error.
    static var diagnosticLine: String {
        var parts: [String] = []
        parts.append("Apple model check on \(UIDevice.current.model), iOS \(UIDevice.current.systemVersion).")
        parts.append("Status: \(statusLine)")
        parts.append("Framework: \(frameworkPresent ? "present" : "missing").")
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            let intelligence: String
            switch model.availability {
            case .available: intelligence = "on"
            case .unavailable(.appleIntelligenceNotEnabled): intelligence = "off"
            case .unavailable(.deviceNotEligible): intelligence = "device not supported"
            case .unavailable(.modelNotReady): intelligence = "on, model downloading"
            @unknown default: intelligence = "unknown"
            }
            parts.append("Apple Intelligence: \(intelligence).")
            parts.append("Language supported: \(model.supportsLocale(Locale.current) ? "yes" : "no").")
            parts.append("Locale: \(Locale.current.identifier).")
            let languages = model.supportedLanguages.prefix(6).map { String(describing: $0) }.joined(separator: ", ")
            if !languages.isEmpty { parts.append("Model languages: \(languages).") }
        }
        #endif
        parts.append("Last try: \(lastTryLine)")
        return parts.joined(separator: " ")
    }

    static func plan(prompt: String) async throws -> Plan {
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPrompt.isEmpty else {
            throw PlanError(spoken: "Type a prompt first.")
        }
        if let why = availabilityMessage {
            record("Not tried: the model is not available. \(statusLine)")
            throw PlanError(spoken: why)
        }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            var lastFailure: Failure = .retry
            for attempt in 0..<3 {
                try? Task.checkCancellation()
                // The model can become not ready between attempts; check again each time.
                if let why = availabilityMessage {
                    record("Not tried: the model became unavailable. \(statusLine)")
                    throw PlanError(spoken: why)
                }
                do {
                    let raw = try await respondOnce(prompt: cleanPrompt)
                    let plan = try decodePlan(raw)
                    record("Worked.")
                    return plan
                } catch let error as PlanError {
                    record("Answered, but the plan could not be read: \(error.spoken)")
                    throw error
                } catch is CancellationError {
                    record("Stopped while planning.")
                    throw PlanError(spoken: "Planning stopped.")
                } catch {
                    lastFailure = classify(error)
                    let detail = describe(error)
                    record("Failed on try \(attempt + 1): \(detail)")
                    switch lastFailure {
                    case .cancelled:
                        throw PlanError(spoken: "Planning stopped.")
                    case .stop(let why):
                        throw PlanError(spoken: why)
                    case .retry, .notReady:
                        // A fresh session and a short wait clear a rate limit, a busy
                        // responder or a model that was still finishing its setup.
                        if attempt < 2 {
                            try? await Task.sleep(nanoseconds: attempt == 0 ? 900_000_000 : 1_900_000_000)
                            continue
                        }
                    }
                }
            }
            switch lastFailure {
            case .stop(let why): throw PlanError(spoken: why)
            case .cancelled: throw PlanError(spoken: "Planning stopped.")
            case .notReady: throw PlanError(spoken: notReadyFailure)
            case .retry: throw PlanError(spoken: genericFailure)
            }
        }
        #endif
        record("Not tried: this build cannot load Foundation Models.")
        throw PlanError(spoken: "The free Apple model needs iOS 26 or later. Choose the Network model in Settings.")
    }

    // MARK: Talking to the Apple model

    /// Instructions kept short and neutral: they describe the JSON plan and safe shell rules
    /// without words that trip the system safety guardrails on their own.
    private static let instructions = """
    You write short, safe shell plans for a macOS computer. Reply with one JSON object and nothing else. Do not use markdown.
    The JSON shape is: {"summary":"one short sentence","steps":[{"purpose":"one short sentence","command":"one zsh command"}]}
    Rules:
    - Use 1 to 6 steps.
    - Commands run one after another in a folder named Henge in the home folder, with no person at the keyboard.
    - Every command must finish on its own. Never wait for typed input.
    - To write a file, use a heredoc inside one command.
    - To read facts from the web, use curl in a command.
    - Keep commands simple and local. Do not touch files outside the Henge folder.
    - Commands may prepare the hidden Mac, such as installing tools or writing files in the Henge folder. Do not change app settings or phone settings, and never overwrite the user's model choice, API key, search endpoint, pairing file, Mac password or drop folder choice.
    - Do not turn on VoiceOver, Zoom, or other accessibility features in the Mac unless the user asks for that in the request. They can stop the Mac from being set up.
    - Never set up macOS Setup Assistant. Do not click, type or run commands to get past its screens. Setup Assistant belongs to the user. If the Mac is at Setup Assistant, stop and tell the user that Setup Assistant is waiting for them.
    - If the request is unclear, make a short plan that checks what is there.
    """

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func respondOnce(prompt: String) async throws -> String {
        // A new session for each attempt: a session that failed may hold a broken transcript.
        let session = LanguageModelSession(instructions: instructions)
        session.prewarm()
        let options = GenerationOptions(samplingMode: nil, temperature: 0.2, maximumResponseTokens: 900)
        let response = try await session.respond(to: prompt, options: options)
        return response.content
    }

    @available(iOS 26.0, *)
    private static func classify(_ error: Error) -> Failure {
        // Xcode 27 and iOS 27 throw LanguageModelError, SystemLanguageModel.Error or
        // LanguageModelSession.Error; earlier systems throw GenerationError.
        if #available(iOS 27.0, *) {
            if error is SystemLanguageModel.Error {
                return .notReady
            }
            if error is LanguageModelSession.Error {
                return .retry
            }
            if let modelError = error as? LanguageModelError {
                switch modelError {
                case .rateLimited, .timeout:
                    return .retry
                case .guardrailViolation, .refusal:
                    return .stop("The free Apple model refused that request. Try other words, or choose the Network model in Settings.")
                case .unsupportedLanguageOrLocale:
                    return .stop("The free Apple model does not support this language yet. Use English, or choose the Network model in Settings.")
                case .contextSizeExceeded:
                    return .stop("That prompt is too long for the free Apple model. Make it shorter, or choose the Network model in Settings.")
                case .unsupportedCapability, .unsupportedTranscriptContent, .unsupportedGenerationGuide:
                    return .stop("The free Apple model could not handle that prompt. Try other words, or choose the Network model in Settings.")
                default:
                    return .retry
                }
            }
        }
        if let generation = error as? LanguageModelSession.GenerationError {
            switch generation {
            case .rateLimited, .concurrentRequests:
                return .retry
            case .assetsUnavailable:
                return .notReady
            case .guardrailViolation, .refusal:
                return .stop("The free Apple model refused that request. Try other words, or choose the Network model in Settings.")
            case .unsupportedLanguageOrLocale:
                return .stop("The free Apple model does not support this language yet. Use English, or choose the Network model in Settings.")
            case .exceededContextWindowSize:
                return .stop("That prompt is too long for the free Apple model. Make it shorter, or choose the Network model in Settings.")
            case .decodingFailure, .unsupportedGuide:
                return .retry
            default:
                return .retry
            }
        }
        // Timeouts and other system errors are often temporary.
        return .retry
    }
    #endif

    // MARK: Reading the answer

    /// Reads the first JSON object in the answer that looks like a plan, even if the model added
    /// a code fence or a sentence around it.
    private static func decodePlan(_ raw: String) throws -> Plan {
        var searchFrom = raw.startIndex
        while let start = raw[searchFrom...].firstIndex(of: "{") {
            if let end = closingBrace(in: raw, from: start) {
                let candidate = String(raw[start...end])
                if let data = candidate.data(using: .utf8), let plan = parsePlan(from: data) {
                    let steps = plan.steps
                        .map { Step(purpose: $0.purpose.trimmingCharacters(in: .whitespacesAndNewlines),
                                    command: $0.command.trimmingCharacters(in: .whitespacesAndNewlines)) }
                        .filter { !$0.command.isEmpty }
                    guard !steps.isEmpty else {
                        throw PlanError(spoken: "The free Apple model did not give me a step to run. Try asking again in a different way, or choose the Network model in Settings.")
                    }
                    let summary = plan.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                    return Plan(summary: summary.isEmpty ? "I finished the plan." : summary, steps: Array(steps.prefix(8)))
                }
            }
            searchFrom = raw.index(after: start)
        }
        throw PlanError(spoken: "The free Apple model gave an answer I could not read. Try again, or choose the Network model in Settings.")
    }

    /// The index of the brace that closes the object at start, skipping braces inside strings.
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

    private static func parsePlan(from data: Data) -> Plan? {
        if let plan = try? JSONDecoder().decode(Plan.self, from: data) {
            return plan
        }
        // Some answers leave out "purpose" or add extra keys; read the plan by hand.
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let summary = (object["summary"] as? String) ?? ""
        let rawSteps = (object["steps"] as? [[String: Any]]) ?? []
        var steps: [Step] = []
        for raw in rawSteps {
            guard let command = (raw["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !command.isEmpty else { continue }
            let purpose = ((raw["purpose"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            steps.append(Step(purpose: purpose.isEmpty ? "Run a command." : purpose, command: command))
        }
        guard !steps.isEmpty else { return nil }
        return Plan(summary: summary, steps: steps)
    }

    // MARK: Direct spoken commands on the phone

    /// Short direct commands Andrew can type in the chat. They are handled on the iPhone, need no
    /// model and no key, run on the hidden Mac and end with one short spoken confirmation.
    static func directPlan(prompt: String) -> Plan? {
        let text = prompt.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        func has(_ words: [String]) -> Bool { words.contains { text.contains($0) } }
        let off = has(Self.offWords)
        let on = has(Self.onWords)
        if has(["voiceover", "voice over", "voice-over"]) {
            if off {
                return Plan(
                    summary: "VoiceOver is off in the Mac, and automatic setup clicks can run again.",
                    steps: [Step(purpose: "I am turning off VoiceOver in the Mac.",
                                 command: "defaults write com.apple.universalaccess voiceOverTouchEnabled -bool false; defaults write com.apple.universalaccess voiceOverOnOffKey -bool false; killall VoiceOver 2>/dev/null || true")])
            }
            if on {
                // Andrew asked for Mac VoiceOver. The automatic setup driver never does this itself.
                return Plan(
                    summary: "VoiceOver is on in the Mac, and automatic setup clicks are paused.",
                    steps: [Step(purpose: "I am turning on VoiceOver in the Mac.",
                                 command: "defaults write com.apple.universalaccess voiceOverTouchEnabled -bool true; defaults write com.apple.universalaccess voiceOverOnOffKey -bool true; open -b com.apple.VoiceOver 2>/dev/null || open /System/Library/CoreServices/VoiceOver.app 2>/dev/null || true; sleep 1; pgrep -x VoiceOver >/dev/null && echo 'VoiceOver is now running.' || echo 'VoiceOver did not start. Open System Settings, Accessibility, VoiceOver and turn it on by hand.'")])
            }
            return nil
        }
        guard off else { return nil }
        if has(["screen saver", "screensaver"]) {
            return Plan(
                summary: "The screen saver is off in the Mac.",
                steps: [Step(purpose: "I am turning off the screen saver in the Mac.",
                             command: "defaults -currentHost write com.apple.screensaver idleTime -int 0; defaults write com.apple.screensaver idleTime -int 0; killall ScreenSaverEngine 2>/dev/null || true")])
        }
        if has(["notification", "notifications", "notification prompts", "alerts", "pop-up", "popup", "pop-ups", "popups"]) {
            return Plan(
                summary: "Notification prompts and automatic update checks are off in the Mac.",
                steps: [Step(purpose: "I am turning off notification prompts in the Mac.",
                             command: "defaults -currentHost write com.apple.notificationcenterui doNotDisturb -bool true; defaults write com.apple.notificationcenterui doNotDisturb -bool true; defaults write com.apple.SoftwareUpdate AutomaticCheckEnabled -bool false; defaults write com.apple.SoftwareUpdate AutomaticDownload -bool false; defaults write com.apple.SoftwareUpdate CriticalUpdateInstall -bool false; killall NotificationCenter 2>/dev/null || true")])
        }
        if has(["software update", "automatic update", "update prompts", "update notifications", "updates"]) {
            return Plan(
                summary: "Automatic update checks are off in the Mac.",
                steps: [Step(purpose: "I am turning off automatic update checks in the Mac.",
                             command: "defaults write com.apple.SoftwareUpdate AutomaticCheckEnabled -bool false; defaults write com.apple.SoftwareUpdate AutomaticDownload -bool false; defaults write com.apple.SoftwareUpdate CriticalUpdateInstall -bool false")])
        }
        return nil
    }

    private static let offWords = ["disable", "turn off", "turn it off", "shut off", "switch off", "stop", "kill", "off", "remove", "deactivate"]
    private static let onWords = ["turn on", "turn it on", "enable", "switch on", "activate", "voiceover on", "voice over on", "voice-over on"]

    /// True when Andrew's message asks to turn Mac VoiceOver on, false for off, nil for other text.
    /// The app uses this to pause automatic setup clicks while Mac VoiceOver is on.
    static func voiceOverChange(prompt: String) -> Bool? {
        let text = prompt.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains("voiceover") || text.contains("voice over") || text.contains("voice-over") else { return nil }
        if offWords.contains(where: { text.contains($0) }) { return false }
        if onWords.contains(where: { text.contains($0) }) { return true }
        return nil
    }

    // MARK: Built-in simple plans on the iPhone

    /// A small plan made on the iPhone for simple, safe requests, used only when the Apple model
    /// cannot answer. Complex requests still need the model. Returns nil for anything not covered.
    static func localPlan(prompt: String) -> Plan? {
        let text = prompt.lowercased()
        func says(_ phrases: [String]) -> Bool { phrases.contains { text.contains($0) } }

        if says(["install homebrew", "install brew", "get homebrew", "set up homebrew", "setup homebrew"]) {
            return Plan(summary: "I will install Homebrew with the official installer.",
                        steps: [Step(purpose: "I am installing Homebrew.",
                                     command: "NONINTERACTIVE=1 /bin/bash -c \"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\""),
                                Step(purpose: "I am checking that Homebrew is ready.",
                                     command: "({ /opt/homebrew/bin/brew --version || /usr/local/bin/brew --version; } 2>&1)")])
        }
        if says(["disk space", "free space", "free storage", "storage left", "how much space"]) {
            return Plan(summary: "I will check the free space on the Mac.",
                        steps: [Step(purpose: "I am checking the free space.", command: "df -h /"),
                                Step(purpose: "I am checking the Henge folder size.", command: "du -sh ~/Henge 2>/dev/null || true")])
        }
        if says(["macos version", "os version", "system version", "which macos", "mac version", "about this mac", "what version"]) {
            return Plan(summary: "I will check which macOS this Mac runs.",
                        steps: [Step(purpose: "I am checking the macOS version.", command: "sw_vers"),
                                Step(purpose: "I am checking the Mac hardware.", command: "uname -a"),
                                Step(purpose: "I am checking the free space.", command: "df -h /")])
        }
        if says(["system info", "system information", "specs", "how much memory", "show memory"]) {
            return Plan(summary: "I will show a short summary of this Mac.",
                        steps: [Step(purpose: "I am reading the hardware summary.", command: "system_profiler SPHardwareDataType 2>/dev/null | head -30"),
                                Step(purpose: "I am checking the free space.", command: "df -h /")])
        }
        if says(["list files", "list my files", "show files", "what files", "files in my folder", "files in the folder"]) {
            return Plan(summary: "I will list the files in the Henge folder.",
                        steps: [Step(purpose: "I am listing the Henge folder.", command: "ls -la ~/Henge"),
                                Step(purpose: "I am listing files inside it.", command: "find ~/Henge -maxdepth 2 -type f 2>/dev/null | head -40")])
        }
        if says(["what time", "what date", "what day", "current time", "current date", "today's date", "todays date", "what is the date", "what is the time"]) {
            return Plan(summary: "I will read the date and time on the Mac.",
                        steps: [Step(purpose: "I am reading the Mac clock.", command: "date")])
        }
        if says(["who am i", "user name", "username", "which user", "hostname"]) {
            return Plan(summary: "I will show the user and the Mac name.",
                        steps: [Step(purpose: "I am reading the user name.", command: "whoami"),
                                Step(purpose: "I am reading the Mac name.", command: "hostname")])
        }
        if says(["where am i", "current folder", "working folder"]) {
            return Plan(summary: "I will show the current folder.",
                        steps: [Step(purpose: "I am reading the folder.", command: "pwd")])
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["hi", "hello", "hey", "hello there", "hi there"].contains(trimmed) || trimmed.contains("say hello") {
            return Plan(summary: "I will say hello from your Mac.",
                        steps: [Step(purpose: "I am saying hello from the Mac.", command: "echo \"Hello from your Mac.\"")])
        }
        return nil
    }
}

/// Slot for a future on-device llama.cpp style model. The file is imported from Files and kept in
/// Application Support. This version does not load or download any model.
enum VibeLocalModelStore {
    private static let nameKey = "vibe.localModelName"
    private static let sizeKey = "vibe.localModelSize"
    private static let dateKey = "vibe.localModelDate"

    static let advice = "A small quantized model from 1.5B to 8B parameters fits on this iPhone. A 4-bit file is about 1 to 5 GB. Keep 4 to 8 GB free because the hidden Mac shares the phone's memory. Do not download huge models; this version does not load a local model yet."

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DeveloperOS/Models", isDirectory: true)
    }

    static var fileURL: URL { folder.appendingPathComponent("model.gguf") }

    static var isImported: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    static var displayName: String {
        if let name = UserDefaults.standard.string(forKey: nameKey), !name.isEmpty { return name }
        return isImported ? "model.gguf" : ""
    }

    static var sizeText: String {
        var bytes = Int64(UserDefaults.standard.double(forKey: sizeKey))
        if bytes <= 0, let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize {
            bytes = Int64(size)
        }
        return bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : ""
    }

    static var summaryText: String {
        guard isImported else { return "No model file imported." }
        let size = sizeText
        return size.isEmpty ? "Imported: \(displayName)" : "Imported: \(displayName), \(size)"
    }

    static func importFile(from source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appendingPathComponent("model-import.tmp")
        try? fm.removeItem(at: temp)
        try fm.copyItem(at: source, to: temp)
        let size = (try? temp.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0 else {
            try? fm.removeItem(at: temp)
            throw NSError(domain: "DeveloperOS", code: 20, userInfo: [NSLocalizedDescriptionKey: "That model file is empty. Pick a model file such as a GGUF file."])
        }
        if fm.fileExists(atPath: fileURL.path) { try fm.removeItem(at: fileURL) }
        try fm.moveItem(at: temp, to: fileURL)
        UserDefaults.standard.set(source.lastPathComponent, forKey: nameKey)
        UserDefaults.standard.set(Double(size), forKey: sizeKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: dateKey)
    }

    static func remove() {
        try? FileManager.default.removeItem(at: fileURL)
        UserDefaults.standard.removeObject(forKey: nameKey)
        UserDefaults.standard.removeObject(forKey: sizeKey)
        UserDefaults.standard.removeObject(forKey: dateKey)
    }
}
