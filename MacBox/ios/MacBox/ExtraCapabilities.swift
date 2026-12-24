import SwiftUI
import UIKit

/// The extra Apple capabilities MacBox asks for, the same way SideInstaller does
/// (rust-core/src/entitlements.rs `appid_enable`). Each one is requested on its
/// own, so one refusal does not block the other.
enum MemoryCapability: String, CaseIterable, Identifiable {
    case extendedVirtualAddressing = "EXTENDED_VIRTUAL_ADDRESSING"
    case increasedDebuggingMemoryLimit = "INCREASED_DEBUGGING_MEMORY_LIMIT"

    var id: String { rawValue }

    /// The entitlement key Apple puts in the signing profile when it accepts the capability.
    var entitlementKey: String {
        switch self {
        case .extendedVirtualAddressing:
            return "com.apple.developer.kernel.extended-virtual-addressing"
        case .increasedDebuggingMemoryLimit:
            return "com.apple.developer.kernel.increased-debugging-memory-limit"
        }
    }

    var title: String {
        switch self {
        case .extendedVirtualAddressing:
            return "Extended Virtual Addressing"
        case .increasedDebuggingMemoryLimit:
            return "Increased Debugging Memory Limit"
        }
    }
}

/// What Apple said about one capability.
struct CapabilityResult {
    let capability: MemoryCapability
    let ok: Bool
    let detail: String

    /// One plain short line for VoiceOver, for example
    /// "Extended Virtual Addressing: enabled by Apple" or "refused: ...".
    var line: String {
        if ok { return "\(capability.title): enabled by Apple" }
        let reason = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(capability.title): refused: \(reason.isEmpty ? "Apple did not say why." : reason)"
    }
}

/// The saved Apple ID session for the Developer Portal: only the idmsa cookies.
/// The password never goes in this store and is never logged.
enum DeveloperSessionStore {
    private static let cookiesAccount = "macbox.dev.cookies"

    static func save(_ session: DeveloperSession) {
        guard !session.idmsaCookies.isEmpty,
              let data = try? JSONEncoder().encode(session.idmsaCookies) else { return }
        VibeKeychain.saveData(data, account: cookiesAccount)
    }

    static func cookies() -> [String: String] {
        guard let data = VibeKeychain.readData(account: cookiesAccount),
              let cookies = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return cookies
    }
}

/// Developer Portal sign-in reuse, anisette fetch and App ID lookup for the
/// "Request extra memory capabilities from Apple" button.
@MainActor
enum ExtraCapabilities {
    struct Credentials {
        let appleID: String
        let password: String
    }

    struct AppIDSelection {
        let appID: DevAppID
        /// True when only the JIT helper App ID was found. The main app comes first.
        let isHelperOnly: Bool
    }

    /// The Apple ID and password the user already saved in MacBox. Onboarding
    /// saves its developer sign-in separately from the Settings Apple ID fields.
    static func savedCredentials() -> Credentials? {
        let onboardingID = VibeKeychain.read(account: OnboardingState.appleIDKey)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let onboardingPassword = VibeKeychain.read(account: OnboardingState.passwordKey)
        if !onboardingID.isEmpty, !onboardingPassword.isEmpty {
            return Credentials(appleID: onboardingID, password: onboardingPassword)
        }
        let settingsID = VibeSettings.appleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let settingsPassword = VibeSettings.applePassword
        if !settingsID.isEmpty, !settingsPassword.isEmpty {
            return Credentials(appleID: settingsID, password: settingsPassword)
        }
        let sideID = SideConfImport.savedEmail().trimmingCharacters(in: .whitespacesAndNewlines)
        let sidePassword = SideConfImport.savedPassword()
        if !sideID.isEmpty, !sidePassword.isEmpty {
            return Credentials(appleID: sideID, password: sidePassword)
        }
        return nil
    }

    /// A newly fetched anisette header set. The one-time password expires, so the
    /// caller gets a new one for every capability request.
    static func freshAnisette() async throws -> AnisetteHeaders {
        let servers = AnisetteSettings.signInServers
        if let imported = SideConfImport.anisetteIdentity() {
            for server in servers {
                if let headers = try? await RemoteAnisette.fetchImported(server: server, identity: imported) {
                    return headers
                }
            }
        }
        var lastError: Error = DeveloperServicesError.message("No anisette server answered.")
        for server in servers {
            do {
                return try await RemoteAnisette.fetch(server: server)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// Reuse the saved idmsa cookies when Apple still accepts them. Returns nil
    /// when there are no cookies or Apple no longer accepts the session. The
    /// app's live Apple cookies from the onboarding sign-in count too.
    static func reuseSavedSession(appleID: String) async -> DeveloperSession? {
        var cookies = DeveloperSessionStore.cookies()
        if cookies.isEmpty { cookies = IdmsaAuth.appleCookies() }
        guard !cookies.isEmpty else { return nil }
        do {
            let anisette = try await freshAnisette()
            let session = DeveloperSession(appleID: appleID, dsid: "", gsToken: "",
                                           anisette: anisette, idmsaCookies: cookies)
            _ = try await DeveloperServices.teams(session)
            HengeLog.log("onboarding", "capabilities: saved developer session is still good")
            return session
        } catch {
            HengeLog.log("onboarding", "capabilities: saved developer session was not accepted, signing in again")
            return nil
        }
    }

    static func resolveTeam(session: DeveloperSession) async throws -> DevTeam {
        let teams = try await DeveloperServices.teams(session)
        if let saved = UserDefaults.standard.string(forKey: OnboardingState.teamKey),
           let match = teams.first(where: { $0.id == saved }) {
            return match
        }
        if let bundle = Bundle.main.bundleIdentifier,
           let match = teams.first(where: { bundle.uppercased().hasSuffix("." + $0.id.uppercased()) }) {
            return match
        }
        if teams.count == 1, let only = teams.first { return only }
        throw DeveloperServicesError.message("MacBox found more than one developer team for this Apple ID. Run onboarding again and choose your team, then tap the button again.")
    }

    static func resolveAppID(session: DeveloperSession, team: DevTeam) async throws -> AppIDSelection {
        let ids = try await DeveloperServices.appIDs(session, team: team)
        let wanted = DeveloperServices.macBoxIdentifiers(team: team)
        let helpers = Set(wanted.filter { $0.uppercased().hasSuffix(".JITHELPER") }.map { $0.lowercased() })
        let mains = wanted.filter { !helpers.contains($0.lowercased()) }
        for identifier in mains {
            if let match = ids.first(where: { $0.identifier.caseInsensitiveCompare(identifier) == .orderedSame }) {
                return AppIDSelection(appID: match, isHelperOnly: false)
            }
        }
        for identifier in wanted where helpers.contains(identifier.lowercased()) {
            if let match = ids.first(where: { $0.identifier.caseInsensitiveCompare(identifier) == .orderedSame }) {
                return AppIDSelection(appID: match, isHelperOnly: true)
            }
        }
        throw DeveloperServicesError.message("MacBox did not find its App ID in team \(team.id). Install MacBox with SideStore with this Apple ID first, then tap the button again.")
    }
}

// MARK: - Developer Portal capability request and profile checks

extension DeveloperServices.ProfileContents {
    /// True when the profile grants this entitlement key.
    func grants(_ key: String) -> Bool {
        if let b = entitlements[key] as? Bool { return b }
        if let s = entitlements[key] as? String { return (s as NSString).boolValue }
        if let n = entitlements[key] as? NSNumber { return n.boolValue }
        return false
    }
    var hasExtendedAddressing: Bool { grants("com.apple.developer.kernel.extended-virtual-addressing") }
    var hasIncreasedDebuggingMemory: Bool { grants("com.apple.developer.kernel.increased-debugging-memory-limit") }
}

extension DeveloperServices {
    /// No cookies and no cache: the capability PATCH carries the portal cookies
    /// from the session, and each call gets a freshly fetched anisette header.
    private static let capabilityURLSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    /// PATCH one capability on the App ID, the same body SideInstaller sends.
    /// Never throws: Apple's answer (accepted or refused with its detail) comes
    /// back as one CapabilityResult, so one refusal does not stop the next one.
    static func requestCapability(_ capability: MemoryCapability, appID: DevAppID, team: DevTeam,
                                  session: DeveloperSession) async -> CapabilityResult {
        let capabilityEntry: [String: Any] = [
            "type": "bundleIdCapabilities",
            "attributes": ["enabled": true, "settings": []] as [String: Any],
            "relationships": [
                "capability": [
                    "data": ["type": "capabilities", "id": capability.rawValue] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
        ]
        let payload: [String: Any] = [
            "data": [
                "type": "bundleIds",
                "id": appID.id,
                "attributes": [
                    "name": appID.name,
                    "identifier": appID.identifier,
                    "teamId": team.id,
                    "seedId": team.id,
                    "bundleType": "bundle",
                    "hasExclusiveManagedCapabilities": false,
                ] as [String: Any],
                "relationships": [
                    "bundleIdCapabilities": [
                        "data": [capabilityEntry],
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
        ]
        let encodedID = appID.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? appID.id
        guard let url = URL(string: servicesBase + "/bundleIds/" + encodedID) else {
            return CapabilityResult(capability: capability, ok: false, detail: "MacBox could not make the request address.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.timeoutInterval = 30
        do {
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        } catch {
            return CapabilityResult(capability: capability, ok: false, detail: "MacBox could not make the request.")
        }
        for (k, v) in capabilityHeaders(session, team: team, appID: appID) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await capabilityURLSession.data(for: req)
        } catch {
            log("capability request: \(capability.rawValue) network failed")
            return CapabilityResult(capability: capability, ok: false,
                                    detail: "Could not reach Apple. Check the network and try again.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let body = json(data)
        log("capability request: \(capability.rawValue) HTTP \(status)")
        if (200..<300).contains(status) {
            return CapabilityResult(capability: capability, ok: true, detail: "")
        }
        return CapabilityResult(capability: capability, ok: false, detail: capabilityDetail(body, status))
    }

    private static func capabilityHeaders(_ session: DeveloperSession, team: DevTeam, appID: DevAppID) -> [String: String] {
        if !session.isIdmsa {
            var h = session.anisette.httpHeaders.filter { !$0.value.isEmpty }
            h["Content-Type"] = "application/vnd.api+json"
            h["Accept"] = "application/vnd.api+json"
            h["X-MMe-Client-Info"] = session.anisette.clientInfo
            h["User-Agent"] = gsaUserAgent
            h["X-Xcode-Version"] = "14.2 (14C18)"
            h["X-Apple-App-Info"] = "com.apple.gs.xcode.auth"
            h["X-Apple-GS-Token"] = session.gsToken
            h["X-Apple-I-Identity-Id"] = session.dsid
            h["X-Apple-I-Tenant"] = team.id
            return h
        }
        var h: [String: String] = [:]
        for (k, v) in session.anisette.httpHeaders where !v.isEmpty { h[k] = v }
        h["Accept"] = "application/vnd.api+json"
        h["Content-Type"] = "application/vnd.api+json"
        h["Accept-Language"] = "en-US,en;q=0.9"
        h["User-Agent"] = IdmsaAuth.userAgent
        h["X-Requested-With"] = "XMLHttpRequest"
        h["Origin"] = "https://developer.apple.com"
        h["X-Apple-I-Tenant"] = team.id
        let encodedBundle = appID.identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? appID.identifier
        h["Referer"] = "https://developer.apple.com/account/resources/identifiers/bundleId/edit/" + encodedBundle
        h["Cookie"] = IdmsaAuth.cookieHeader(session.idmsaCookies)
        return h
    }

    private static func capabilityDetail(_ body: [String: Any], _ status: Int) -> String {
        if let errors = body["errors"] as? [[String: Any]] {
            var parts: [String] = []
            for error in errors {
                if let detail = error["detail"] as? String, !detail.isEmpty { parts.append(detail) }
                else if let title = error["title"] as? String, !title.isEmpty { parts.append(title) }
            }
            if !parts.isEmpty { return String(parts.joined(separator: "; ").prefix(240)) }
        }
        return String(errorText(body, status).prefix(240))
    }
}

@MainActor
final class ExtraCapabilitiesModel: ObservableObject {
    @Published var busy = false
    @Published var lines: [String] = []
    @Published var status = ""
    @Published var needsCode = false
    @Published var code = ""
    @Published var showPanel = false
    private var pending: PendingTwoFactor?

    private func log(_ line: String) { HengeLog.log("onboarding", "capabilities: \(line)") }

    private func announce(_ text: String) {
        guard !text.isEmpty else { return }
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private func finish(_ line: String) {
        lines.append(line)
        status = line
        busy = false
        announce(line)
    }

    /// Starts from the Settings button. The password stays in local variables and
    /// is never shown, published or logged.
    func start() {
        showPanel = true
        guard !busy else { return }
        busy = true
        lines = []
        status = "Signing in to Apple…"
        needsCode = false
        code = ""
        pending = nil
        log("start")
        announce("Requesting extra memory capabilities from Apple.")
        Task { await run() }
    }

    func submitCode() {
        guard !busy, let p = pending else { return }
        let clean = code.filter { $0.isNumber }
        guard clean.count == 6 else {
            status = "The code has six digits. Type them all."
            announce(status)
            return
        }
        busy = true
        status = "Checking the code…"
        announce(status)
        Task {
            do {
                let session = try await DeveloperServices.submitCode(clean, pending: p)
                pending = nil
                needsCode = false
                code = ""
                DeveloperSessionStore.save(session)
                log("two-factor ok")
                await requestAndReinstall(session: session)
            } catch {
                busy = false
                status = error.localizedDescription
                announce(status)
                log("two-factor failed")
            }
        }
    }

    private func run() async {
        guard let credentials = ExtraCapabilities.savedCredentials() else {
            finish("Save your Apple ID and password in Settings first.")
            return
        }
        var session: DeveloperSession?
        session = await ExtraCapabilities.reuseSavedSession(appleID: credentials.appleID)
        if session == nil {
            do {
                let result = try await DeveloperServices.signIn(appleID: credentials.appleID,
                                                                  password: credentials.password)
                if let signedIn = result.session {
                    DeveloperSessionStore.save(signedIn)
                    session = signedIn
                } else if let p = result.pending {
                    pending = p
                    needsCode = true
                    busy = false
                    status = result.message ?? "Apple sent a six-digit code. Type it, then tap Continue."
                    announce(status)
                    log("two-factor required")
                    return
                } else {
                    finish("Apple did not finish the sign in. Try again.")
                    return
                }
            } catch {
                finish("Could not sign in to Apple. \(error.localizedDescription)")
                log("sign in failed")
                return
            }
        }
        guard let session else { return }
        await requestAndReinstall(session: session)
    }

    private func requestAndReinstall(session initial: DeveloperSession) async {
        var session = initial
        do {
            let team = try await ExtraCapabilities.resolveTeam(session: session)
            let selection = try await ExtraCapabilities.resolveAppID(session: session, team: team)
            let appID = selection.appID
            status = "Asking Apple about \(appID.identifier)…"
            announce(status)
            log("app id \(appID.identifier) for team \(team.id)")
            var accepted: [MemoryCapability] = []
            for capability in MemoryCapability.allCases {
                let fresh: AnisetteHeaders
                do {
                    fresh = try await ExtraCapabilities.freshAnisette()
                } catch {
                    let line = CapabilityResult(capability: capability, ok: false,
                                                detail: "Could not get anisette data from any server.").line
                    lines.append(line)
                    announce(line)
                    log("\(capability.rawValue): refused, no anisette")
                    continue
                }
                session.anisette = fresh
                let result = await DeveloperServices.requestCapability(capability, appID: appID,
                                                                        team: team, session: session)
                lines.append(result.line)
                announce(result.line)
                log("\(capability.rawValue): \(result.ok ? "enabled" : "refused")")
                if result.ok { accepted.append(capability) }
            }
            guard !accepted.isEmpty else {
                status = "Apple did not enable an extra capability for \(appID.identifier)."
                announce(status)
                busy = false
                return
            }
            if selection.isHelperOnly {
                status = "MacBox found only its JIT helper App ID. Install MacBox with SideStore with this Apple ID first, then try again."
                announce(status)
                busy = false
                return
            }
            guard VibePairingFileStore.isReady else {
                status = "Apple accepted the request. To use it, import your pairing file in Settings, then tap the button again."
                announce(status)
                busy = false
                return
            }
            status = "Apple accepted the request. Signing and installing MacBox again…"
            announce(status)
            let keys = accepted.map { $0.entitlementKey }
            do {
                _ = try await SelfReinstall.reinstall(appID: appID, team: team, session: session,
                                                      extraEntitlementKeys: keys) { _ in }
                let names = accepted.map { $0.title }.joined(separator: " and ")
                let done = "MacBox was signed and installed again with \(names). Close MacBox fully and open it again."
                lines.append(done)
                status = done
                announce(done)
                OnboardingState.shared.awaitingReinstall = true
                log("reinstall done with \(keys.joined(separator: ", "))")
            } catch {
                let line = "MacBox did not finish the reinstall. \(error.localizedDescription)"
                lines.append(line)
                status = line
                announce(line)
                log("reinstall failed")
            }
            busy = false
        } catch {
            finish(error.localizedDescription)
        }
    }
}

/// Always visible at the bottom of the Settings tab, above the tab bar. One
/// VoiceOver-labelled button; tapping it starts the request and opens the result panel.
struct ExtraCapabilitiesSettingsBar: View {
    @StateObject private var model = ExtraCapabilitiesModel()

    var body: some View {
        VStack(spacing: 6) {
            Button("Request extra memory capabilities from Apple") {
                model.start()
            }
            .buttonStyle(VibeButtonStyle(compact: true))
            .disabled(model.busy)
            .accessibilityLabel("Request extra memory capabilities from Apple")
            .accessibilityHint("Asks Apple to turn on Extended Virtual Addressing and Increased Debugging Memory Limit for the MacBox App ID. If Apple accepts, MacBox signs and installs itself again.")
            if !model.status.isEmpty && !model.showPanel {
                Text(model.status)
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(model.status)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Desk.card)
        .sheet(isPresented: $model.showPanel) { ExtraCapabilitiesPanel(model: model) }
    }
}

struct ExtraCapabilitiesPanel: View {
    @ObservedObject var model: ExtraCapabilitiesModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Request extra memory capabilities from Apple") {
                        model.start()
                    }
                    .disabled(model.busy)
                    .accessibilityLabel("Request extra memory capabilities from Apple")
                    .accessibilityHint("Asks Apple for the extra capabilities, then signs and installs MacBox again if Apple accepts one.")
                    if model.busy {
                        HStack(spacing: 10) {
                            ProgressView().tint(Desk.accentLight)
                            Text("Talking to Apple…").font(.system(size: 17)).foregroundStyle(Desk.dim)
                        }
                        .accessibilityLabel("Talking to Apple")
                    }
                    if !model.status.isEmpty {
                        Text(model.status)
                            .font(.footnote)
                            .foregroundStyle(Desk.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(model.status)
                    }
                } header: {
                    Text("Extra memory capabilities").font(.headline).foregroundStyle(Desk.text)
                }
                .listRowBackground(Desk.card)

                if model.needsCode {
                    Section {
                        SecureField("Two-factor code", text: $model.code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .accessibilityLabel("Two-factor code")
                            .accessibilityHint("The six-digit code Apple sent to your trusted devices or phone.")
                        Button("Continue") { model.submitCode() }
                            .disabled(model.busy)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Desk.accentLight)
                            .accessibilityLabel("Continue with the two-factor code")
                    } header: {
                        Text("Apple sign-in code").font(.headline).foregroundStyle(Desk.text)
                    }
                    .listRowBackground(Desk.card)
                }

                if !model.lines.isEmpty {
                    Section {
                        ForEach(Array(model.lines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.footnote)
                                .foregroundStyle(Desk.text)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel(line)
                        }
                    } header: {
                        Text("Results").font(.headline).foregroundStyle(Desk.text)
                    }
                    .listRowBackground(Desk.card)
                }

                Section {
                    Text("MacBox asks Apple to turn on Extended Virtual Addressing and Increased Debugging Memory Limit for the MacBox App ID, one at a time. If Apple accepts one, MacBox gets a new signing profile that carries it, signs itself again and installs itself again with the pairing file. Your Apple ID and password stay in the keychain and are never shown or logged. The secret two-factor code is never logged.")
                        .font(.footnote)
                        .foregroundStyle(Desk.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .listRowBackground(Desk.card)
            }
            .scrollContentBackground(.hidden)
            .background(Desk.page.ignoresSafeArea())
            .navigationTitle("Extra memory capabilities")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Desk.tabBar, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityLabel("Close extra memory capabilities")
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
