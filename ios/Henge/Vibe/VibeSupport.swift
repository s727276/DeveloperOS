import Foundation
import Security
import SwiftUI
import UIKit

/// Secrets stay on this iPhone in the keychain. They are never written to a file or to the chat history.
enum VibeKeychain {
    private static let service = "com.andrew.developeros"

    private static func baseQuery(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func save(_ value: String, account: String) {
        saveData(Data(value.utf8), account: account)
    }

    static func read(account: String) -> String {
        guard let data = readData(account: account), let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    static func saveData(_ data: Data, account: String) {
        let query = baseQuery(account: account)
        SecItemDelete(query as CFDictionary)
        guard !data.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func readData(account: String) -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, !data.isEmpty else { return nil }
        return data
    }
}

/// Which model does the planning. The default is Apple's free on-device model.
enum VibeModelSource: String, CaseIterable, Identifiable {
    case apple
    case network
    case local

    var id: String { rawValue }

    var title: String {
        switch self {
        case .apple: return "Free Apple model"
        case .network: return "Network model"
        case .local: return "Local model (coming later)"
        }
    }

    /// Plain words: cost, key and network.
    var plainSummary: String {
        switch self {
        case .apple:
            return "Free. No key. No network for the model. Runs on this iPhone with Apple Intelligence on iOS 26 or later. It plans the work and makes small code edits. If this iPhone or its language is not supported, it says so out loud and you can choose the Network model."
        case .network:
            return "Costs what your model provider charges. Needs an API key and an internet connection. The agent calls an OpenAI-compatible endpoint from inside the Mac. Best for large jobs and long tool loops."
        case .local:
            return "Free and private. No key. No network once the model file is on the iPhone. Coming later in this version. A small 4-bit model from 1.5B to 8B parameters fits; the file is about 1 to 5 GB. Keep 4 to 8 GB free. Apple's free model or the Network model are used for now."
        }
    }
}

enum VibeSettings {
    static let endpointKey = "vibe.endpoint"
    static let modelKey = "vibe.model"
    static let modelSourceKey = "vibe.modelSource"
    static let searchEndpointKey = "vibe.searchEndpoint"
    static let apiKeyAccount = "model-api-key"
    static let macPasswordAccount = "mac-password"
    static let appleIDAccount = "apple-id"
    static let applePasswordAccount = "apple-password"
    static let appleTwoFactorAccount = "apple-2fa"
    static let setupFullNameAccount = "setup-full-name"
    static let setupAccountNameAccount = "setup-account-name"
    static let setupPasswordAccount = "setup-password"
    static let proximityLockKey = "vibe.proximityLock"
    static let defaultEndpoint = "https://api.openai.com/v1"
    static let defaultModel = "gpt-5-mini"
    static let defaultSearchEndpoint = "https://lite.duckduckgo.com/lite/?q={query}"

    static var modelSource: VibeModelSource {
        get {
            guard let raw = UserDefaults.standard.string(forKey: modelSourceKey),
                  let value = VibeModelSource(rawValue: raw) else { return .apple }
            return value
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: modelSourceKey) }
    }

    static var endpoint: String {
        let value = UserDefaults.standard.string(forKey: endpointKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? defaultEndpoint : value
    }

    static var model: String {
        let value = UserDefaults.standard.string(forKey: modelKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? defaultModel : value
    }

    static var searchEndpoint: String {
        let value = UserDefaults.standard.string(forKey: searchEndpointKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? defaultSearchEndpoint : value
    }

    // The agent switch (1.5.0). On by default. When off, the agent never touches the Mac:
    // Andrew controls the Mac by hand with the phone keys, trackpad and web remote page.
    static let agentOnKey = "vibe.agent.on"

    /// Agent on or off. On by default.
    static var agentOn: Bool {
        get { UserDefaults.standard.object(forKey: agentOnKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: agentOnKey) }
    }

    // Return key and Type key behavior (1.6.0). On by default.
    static let returnLineBreakKey = "vibe.keyboard.returnLineBreak"

    /// When on, the Return key types the text into the Mac, then presses Return once.
    /// When off, the Return key types the text with no Return in the Mac.
    static var returnSendsLineBreak: Bool {
        get { UserDefaults.standard.object(forKey: returnLineBreakKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: returnLineBreakKey) }
    }

    // Setup Assistant belongs to Andrew (1.3.0). The automatic setup driver is off by default.
    static let setupAutoKey = "vibe.setup.auto"

    /// Automatic setup driver on Setup Assistant. Off by default: the app never touches Setup Assistant.
    static var setupAuto: Bool {
        get { UserDefaults.standard.bool(forKey: setupAutoKey) }
        set { UserDefaults.standard.set(newValue, forKey: setupAutoKey) }
    }

    // Keep awake and the web remote (1.2.0).
    static let keepAwakeKey = "vibe.keepAwake"
    static let webRemoteOnKey = "vibe.web.remoteOn"
    static let webPINKey = "vibe.web.pin"

    /// Silent audio loop keeps the app alive while the phone is locked. On by default.
    static var keepAwake: Bool {
        get { UserDefaults.standard.object(forKey: keepAwakeKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: keepAwakeKey) }
    }

    /// Web remote on the local Wi-Fi network. Off by default.
    static var webRemoteOn: Bool {
        get { UserDefaults.standard.bool(forKey: webRemoteOnKey) }
        set { UserDefaults.standard.set(newValue, forKey: webRemoteOnKey) }
    }

    /// PIN for the web remote page. Kept in a cookie on the iPad after the first visit.
    static var webPIN: String {
        get { UserDefaults.standard.string(forKey: webPINKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: webPINKey) }
    }

    static var apiKey: String { VibeKeychain.read(account: apiKeyAccount) }
    static var macPassword: String { VibeKeychain.read(account: macPasswordAccount) }
    static var hasAPIKey: Bool { !apiKey.isEmpty }
    static var hasMacPassword: Bool { !macPassword.isEmpty }
    static var appleID: String { VibeKeychain.read(account: appleIDAccount) }
    static var applePassword: String { VibeKeychain.read(account: applePasswordAccount) }
    static var hasAppleID: Bool { !appleID.isEmpty }
    static var hasApplePassword: Bool { !applePassword.isEmpty }
    /// Mac account details for Setup Assistant. Kept in the keychain so the agent never sees the
    /// password in chat. Saving the password also updates the Mac password used to unlock the Mac.
    static var setupFullName: String { VibeKeychain.read(account: setupFullNameAccount) }
    static var setupAccountName: String { VibeKeychain.read(account: setupAccountNameAccount) }
    static var setupPassword: String { VibeKeychain.read(account: setupPasswordAccount) }
    static var hasSetupPassword: Bool { !setupPassword.isEmpty }
    static var hasSetupAccount: Bool { !setupFullName.isEmpty && !setupAccountName.isEmpty && !setupPassword.isEmpty }

    static func saveSetupAccount(fullName: String, accountName: String, password: String) {
        let name = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { VibeKeychain.save(name, account: setupFullNameAccount) }
        if !account.isEmpty { VibeKeychain.save(account, account: setupAccountNameAccount) }
        if !password.isEmpty {
            VibeKeychain.save(password, account: setupPasswordAccount)
            VibeKeychain.save(password, account: macPasswordAccount)
        }
    }

    static func removeSetupAccount() {
        VibeKeychain.save("", account: setupFullNameAccount)
        VibeKeychain.save("", account: setupAccountNameAccount)
        VibeKeychain.save("", account: setupPasswordAccount)
    }

    /// Lid lock is on by default: covering the proximity sensor locks the Mac.
    static var proximityLockOn: Bool {
        get { UserDefaults.standard.object(forKey: proximityLockKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: proximityLockKey) }
    }

    static func save(endpoint: String, model: String, apiKey: String, searchEndpoint: String? = nil) {
        let cleanEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(cleanEndpoint.isEmpty ? defaultEndpoint : cleanEndpoint, forKey: endpointKey)
        UserDefaults.standard.set(cleanModel.isEmpty ? defaultModel : cleanModel, forKey: modelKey)
        if let searchEndpoint {
            let cleanSearch = searchEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(cleanSearch.isEmpty ? defaultSearchEndpoint : cleanSearch, forKey: searchEndpointKey)
        }
        VibeKeychain.save(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), account: apiKeyAccount)
    }
}

/// A tool install the agent asks for. The user approves or denies it in the app before it runs.
struct VibeInstallRequest: Equatable {
    var name: String
    var purpose: String
    var command: String
    var jobId: String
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
        return base.appendingPathComponent("DeveloperOS", isDirectory: true)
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
    var title = "Developer OS"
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
