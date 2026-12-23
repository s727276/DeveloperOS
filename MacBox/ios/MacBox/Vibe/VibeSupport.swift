import Foundation
import Security
import SwiftUI
import UIKit

/// Secrets stay on this iPhone in the keychain. They are never written to a file or to a log.
enum VibeKeychain {
    private static let service = "com.andrew.macbox"

    /// The app's own keychain group. Ask for it by name so items saved before MacBox added
    /// the keychain-access-groups entitlement (and Red Store's shared group) are still found,
    /// even when the first listed group is not the app ID.
    private static var appGroup: String? {
        guard let value = Entitlements.string("application-identifier"), !value.isEmpty else { return nil }
        return value
    }

    private static func baseQuery(account: String) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        if let group = appGroup {
            query[kSecAttrAccessGroup as String] = group
        }
        return query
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

enum VibeSettings {
    static let macPasswordAccount = "mac-password"
    static let appleIDAccount = "apple-id"
    static let applePasswordAccount = "apple-password"
    static let appleTwoFactorAccount = "apple-2fa"
    static let setupFullNameAccount = "setup-full-name"
    static let setupAccountNameAccount = "setup-account-name"
    static let setupPasswordAccount = "setup-password"
    static let setupLanguageKey = "vibe.setup.language"
    static let setupRegionKey = "vibe.setup.region"
    static let defaultSetupLanguage = "English"
    static let defaultSetupRegion = "United States"
    static let proximityLockKey = "vibe.proximityLock"

    // Return key and Type key behavior (1.6.0). On by default.
    static let returnLineBreakKey = "vibe.keyboard.returnLineBreak"

    // Trackpad color on the Mac tab. Teal by default, so the trackpad is clear against the page.
    static let trackpadColorKey = "vibe.trackpad.color"
    static let defaultTrackpadColorName = "Teal"

    /// The saved trackpad color name. The name is spoken by VoiceOver; the color is a visual aid.
    static var trackpadColorName: String {
        get {
            let value = UserDefaults.standard.string(forKey: trackpadColorKey) ?? ""
            return VibeTrackpadColor.named(value).title
        }
        set { UserDefaults.standard.set(newValue, forKey: trackpadColorKey) }
    }

    /// When on, the Return key types the text into the Mac, then presses Return once.
    /// When off, the Return key types the text with no Return in the Mac.
    static var returnSendsLineBreak: Bool {
        get { UserDefaults.standard.object(forKey: returnLineBreakKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: returnLineBreakKey) }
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

    static var macPassword: String { VibeKeychain.read(account: macPasswordAccount) }
    static var hasMacPassword: Bool { !macPassword.isEmpty }
    static var appleID: String { VibeKeychain.read(account: appleIDAccount) }
    static var applePassword: String { VibeKeychain.read(account: applePasswordAccount) }
    static var hasAppleID: Bool { !appleID.isEmpty }
    static var hasApplePassword: Bool { !applePassword.isEmpty }
    /// Mac account details for the single-user account setup. Kept in the keychain and never shown or logged.
    /// Saving the password also updates the Mac password used to unlock the Mac.
    static var setupFullName: String { VibeKeychain.read(account: setupFullNameAccount) }
    static var setupAccountName: String { VibeKeychain.read(account: setupAccountNameAccount) }
    static var setupPassword: String { VibeKeychain.read(account: setupPasswordAccount) }
    static var hasSetupPassword: Bool { !setupPassword.isEmpty }
    static var hasSetupAccount: Bool { !setupFullName.isEmpty && !setupAccountName.isEmpty && !setupPassword.isEmpty }

    /// The Mac's language and region for its first start (2.6.0). Chosen in Settings, Mac
    /// account. Not secrets, so they live in this app's settings, not the keychain.
    static var setupLanguage: String {
        get {
            let value = UserDefaults.standard.string(forKey: setupLanguageKey) ?? ""
            return VibeMacLanguage.all.contains { $0.title == value } ? value : defaultSetupLanguage
        }
        set { UserDefaults.standard.set(newValue, forKey: setupLanguageKey) }
    }

    static var setupRegion: String {
        get {
            let value = UserDefaults.standard.string(forKey: setupRegionKey) ?? ""
            return VibeMacRegion.all.contains { $0.title == value } ? value : defaultSetupRegion
        }
        set { UserDefaults.standard.set(newValue, forKey: setupRegionKey) }
    }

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

}

/// The trackpad background colors on the Mac tab. The name is saved and spoken; the color is
/// only a visual aid. Every color is dark enough for white text and clearly different from the
/// page (Desk.page).
enum VibeTrackpadColor: String, CaseIterable, Identifiable {
    case teal, navy, purple, green, plum, graphite, orange, rose

    var id: String { rawValue }

    var title: String {
        switch self {
        case .teal: return "Teal"
        case .navy: return "Navy"
        case .purple: return "Purple"
        case .green: return "Green"
        case .plum: return "Plum"
        case .graphite: return "Graphite"
        case .orange: return "Burnt orange"
        case .rose: return "Rose"
        }
    }

    var color: Color {
        switch self {
        case .teal: return Color(red: 14 / 255, green: 92 / 255, blue: 100 / 255)
        case .navy: return Color(red: 28 / 255, green: 64 / 255, blue: 142 / 255)
        case .purple: return Color(red: 86 / 255, green: 54 / 255, blue: 140 / 255)
        case .green: return Color(red: 28 / 255, green: 108 / 255, blue: 70 / 255)
        case .plum: return Color(red: 104 / 255, green: 40 / 255, blue: 96 / 255)
        case .graphite: return Color(red: 64 / 255, green: 72 / 255, blue: 88 / 255)
        case .orange: return Color(red: 150 / 255, green: 82 / 255, blue: 24 / 255)
        case .rose: return Color(red: 140 / 255, green: 42 / 255, blue: 72 / 255)
        }
    }

    static let all: [VibeTrackpadColor] = [.teal, .navy, .purple, .green, .plum, .graphite, .orange, .rose]

    static func named(_ name: String) -> VibeTrackpadColor {
        all.first { $0.title == name || $0.rawValue == name } ?? .teal
    }
}

/// The Mac's language for the first start. A short fixed list keeps the values written to
/// macOS valid; the title is also what Settings shows and speaks.
struct VibeMacLanguage: Identifiable, Equatable {
    let id: String      // the code written to AppleLanguages, for example "en"
    let title: String

    static let all: [VibeMacLanguage] = [
        VibeMacLanguage(id: "en", title: "English"),
        VibeMacLanguage(id: "es", title: "Spanish"),
        VibeMacLanguage(id: "fr", title: "French"),
        VibeMacLanguage(id: "de", title: "German"),
        VibeMacLanguage(id: "it", title: "Italian"),
        VibeMacLanguage(id: "pt", title: "Portuguese"),
        VibeMacLanguage(id: "nl", title: "Dutch"),
        VibeMacLanguage(id: "ja", title: "Japanese"),
        VibeMacLanguage(id: "zh", title: "Chinese, Simplified")
    ]

    static func named(_ title: String) -> VibeMacLanguage {
        all.first { $0.title == title } ?? all[0]
    }
}

/// The Mac's region for the first start. The id is the country part of the locale
/// ("US" gives en_US with English), and the title is what Settings shows and speaks.
struct VibeMacRegion: Identifiable, Equatable {
    let id: String
    let title: String

    static let all: [VibeMacRegion] = [
        VibeMacRegion(id: "US", title: "United States"),
        VibeMacRegion(id: "GB", title: "United Kingdom"),
        VibeMacRegion(id: "AU", title: "Australia"),
        VibeMacRegion(id: "CA", title: "Canada"),
        VibeMacRegion(id: "IE", title: "Ireland"),
        VibeMacRegion(id: "IN", title: "India"),
        VibeMacRegion(id: "NZ", title: "New Zealand"),
        VibeMacRegion(id: "SG", title: "Singapore")
    ]

    static func named(_ title: String) -> VibeMacRegion {
        all.first { $0.title == title } ?? all[0]
    }
}

/// A full-screen black loading view, used while the app gets ready.
struct VibeLoadingView: View {
    var title = "MacBox"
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
