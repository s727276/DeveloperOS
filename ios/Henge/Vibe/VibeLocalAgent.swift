import Foundation
import UIKit

/// The short Settings test for the local model. It loads the model, asks for a tiny answer and
/// says plainly if the model answered. No agent turn, no Mac action and no cloud request.
@MainActor
enum VibeLocalAgent {
    static func testModel() async -> String {
        guard VibeLocalModelStore.isReady else {
            return "No local model is ready. Download a model or import a GGUF file first."
        }
        guard !VibeLocalModelRunner.shared.isBusy else {
            return "The local model is already answering. Wait for it to finish, then test again."
        }
        let message = "Reply with the single word: ready."
        let prompt = VibeLocalBrain.prompt(userMessage: message, system: "You are a small test. Reply with one word only.")
        do {
            let raw = try await VibeLocalModelRunner.shared.generate(prompt: prompt, maxTokens: 12, temperature: 0)
            VibeLocalModelRunner.shared.unloadIfStorageHeavy()
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty {
                return "The model answered, but its reply was empty."
            }
            let short = clean.count > 80 ? String(clean.prefix(80)) + "..." : clean
            return "The model answered: \(short)"
        } catch {
            VibeLocalModelRunner.shared.unloadIfStorageHeavy()
            return "The model did not answer. \(VibeLocalModelRunner.spoken(error))"
        }
    }
}
