import Foundation
import UIKit

#if canImport(FoundationModels)
import FoundationModels
#endif

/// The free Apple model runs on the iPhone. It plans the work and writes small code edits as shell
/// commands. The commands then go to the hidden Mac's agent. No API key and no network are used.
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

    /// nil when the free Apple model can plan now; otherwise a short plain reason to speak.
    static var availabilityMessage: String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                break
            case .unavailable(.deviceNotEligible):
                return "The free Apple model is not available on this iPhone because this device does not support Apple Intelligence. Choose the Network model in Settings, or try on an iPhone that supports it."
            case .unavailable(.appleIntelligenceNotEnabled):
                return "The free Apple model needs Apple Intelligence. Turn on Apple Intelligence in iPhone Settings, then try again, or choose the Network model in Settings."
            case .unavailable(.modelNotReady):
                return "The free Apple model is not ready yet. Wait a moment and try again, or choose the Network model in Settings."
            @unknown default:
                return "The free Apple model is not available right now. Choose the Network model in Settings."
            }
            if !model.supportsLocale(Locale.current) {
                return "The free Apple model does not support this language yet. Use English, or choose the Network model in Settings."
            }
            return nil
        }
        #endif
        return "The free Apple model needs iOS 26 or later. This iPhone cannot use it. Choose the Network model in Settings."
    }

    static var statusText: String {
        availabilityMessage ?? "Ready. Free, no key, no network for the model."
    }

    static func plan(prompt: String) async throws -> Plan {
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPrompt.isEmpty else {
            throw PlanError(spoken: "Type a prompt first.")
        }
        if let why = availabilityMessage {
            throw PlanError(spoken: why)
        }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let instructions = """
            You plan shell work for a hidden macOS virtual Mac used by a blind user who talks by voice.
            You cannot run commands yourself. The hidden Mac's agent will run your commands in order inside ~/Henge, a private drop folder. The app copies finished files one way into the user's Files app. You cannot see or change the user's existing Documents.
            Return only one JSON object. No markdown and no text outside the JSON.
            The JSON shape is: {"summary":"one short plain sentence","steps":[{"purpose":"one short plain sentence","command":"one non-interactive zsh command"}]}
            Use at most 6 steps. Each command must be non-interactive. Use heredocs to write files. Do not sign IPAs. Do not ask for passwords, API keys or Apple Account details. For a small code edit, put the whole edit in one command. For facts that need the web, include a curl command to read the needed page or documentation.
            """
            do {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: cleanPrompt)
                let plan = try decodePlan(response.content)
                return plan
            } catch let error as PlanError {
                throw error
            } catch {
                throw PlanError(spoken: "The free Apple model could not make a plan just now. Try again, or choose the Network model in Settings.")
            }
        }
        #endif
        throw PlanError(spoken: "The free Apple model needs iOS 26 or later. Choose the Network model in Settings.")
    }

    private static func decodePlan(_ raw: String) throws -> Plan {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start <= end else {
            throw PlanError(spoken: "The free Apple model gave an answer I could not read. Try again, or choose the Network model in Settings.")
        }
        let json = String(text[start...end])
        guard let data = json.data(using: .utf8),
              let plan = try? JSONDecoder().decode(Plan.self, from: data) else {
            throw PlanError(spoken: "The free Apple model gave an answer I could not read. Try again, or choose the Network model in Settings.")
        }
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
