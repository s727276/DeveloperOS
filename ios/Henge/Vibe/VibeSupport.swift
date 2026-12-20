import Foundation
import Security
import SwiftUI
import UIKit

/// Secrets stay on this iPhone in the keychain. They are never written to a file or to the chat history.
enum VibeKeychain {
    private static let service = "com.henge.app.hengevibe"

    static func save(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func read(account: String) -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }
}

enum VibeSettings {
    static let endpointKey = "vibe.endpoint"
    static let modelKey = "vibe.model"
    static let apiKeyAccount = "model-api-key"
    static let macPasswordAccount = "mac-password"
    static let defaultEndpoint = "https://api.openai.com/v1"
    static let defaultModel = "gpt-5-mini"

    static var endpoint: String {
        let value = UserDefaults.standard.string(forKey: endpointKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? defaultEndpoint : value
    }

    static var model: String {
        let value = UserDefaults.standard.string(forKey: modelKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? defaultModel : value
    }

    static var apiKey: String { VibeKeychain.read(account: apiKeyAccount) }
    static var macPassword: String { VibeKeychain.read(account: macPasswordAccount) }
    static var hasAPIKey: Bool { !apiKey.isEmpty }
    static var hasMacPassword: Bool { !macPassword.isEmpty }

    static func save(endpoint: String, model: String, apiKey: String) {
        let cleanEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(cleanEndpoint.isEmpty ? defaultEndpoint : cleanEndpoint, forKey: endpointKey)
        UserDefaults.standard.set(cleanModel.isEmpty ? defaultModel : cleanModel, forKey: modelKey)
        VibeKeychain.save(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), account: apiKeyAccount)
    }
}

enum VibeRole: String, Codable {
    case user, agent
}

enum VibeKind: String, Codable {
    case said, status, result, command, output, error
}

struct VibeMessage: Identifiable, Codable, Equatable {
    var id = UUID()
    var role: VibeRole
    var kind: VibeKind
    var text: String
    var date = Date()

    /// What VoiceOver reads for one chat bubble.
    var spokenLabel: String {
        switch (role, kind) {
        case (.user, _): return "You said: \(text)"
        case (.agent, .status): return "Agent: \(text)"
        case (.agent, .result): return "Agent finished: \(text)"
        case (.agent, .command): return "Command: \(text)"
        case (.agent, .output): return "Output: \(text)"
        case (.agent, .error): return "Problem: \(text)"
        default: return "Agent: \(text)"
        }
    }
}

/// Chat history lives in Application Support, not in the shared folder.
enum VibeHistory {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Vibe", isDirectory: true)
    }
    static var file: URL { folder.appendingPathComponent("chat.json") }

    static func load() -> [VibeMessage] {
        guard let data = try? Data(contentsOf: file),
              let list = try? JSONDecoder().decode([VibeMessage].self, from: data) else { return [] }
        return Array(list.suffix(160))
    }

    static func save(_ messages: [VibeMessage]) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(Array(messages.suffix(160))) else { return }
        try? data.write(to: file, options: .atomic)
    }
}

/// A full-screen black loading view, used while the app gets ready.
struct VibeLoadingView: View {
    var title = "HengeVibe"
    var detail = "Getting ready."

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 20) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 56, weight: .semibold))
                    .foregroundStyle(Desk.accentLight)
                Text(title).font(.system(size: 32, weight: .bold)).foregroundStyle(.white)
                ProgressView().tint(Desk.accent).scaleEffect(1.25)
                Text(detail).font(.system(size: 19)).foregroundStyle(Desk.dim).multilineTextAlignment(.center)
            }
            .padding(32)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title). \(detail)")
    }
}

/// One big red button that reads clearly with VoiceOver.
struct VibeButtonStyle: ButtonStyle {
    var enabled = true
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 17 : 20, weight: .bold))
            .foregroundStyle(enabled ? Color.white : Desk.dim)
            .frame(maxWidth: .infinity)
            .frame(minHeight: compact ? 48 : 60)
            .padding(.horizontal, 14)
            .background(enabled ? Desk.accent : Desk.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
