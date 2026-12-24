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
    let status: Int?
    let detail: String

    /// One plain short line for VoiceOver. Each line starts with the request
    /// name and ok/failed, then Apple's HTTP status and short detail on failure.
    var line: String {
        let name = "\(capability.title) request"
        if ok { return "\(name): ok" }
        let reason = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let why = reason.isEmpty ? "Apple did not say why." : reason
        if let status, status > 0 {
            return "\(name): failed. HTTP \(status): \(why)"
        }
        return "\(name): failed. \(why)"
    }
}

/// The saved Apple ID session for the Developer Portal: idmsa cookies or a
/// GrandSlam developer token. The password never goes in this store and is never logged.
enum DeveloperSessionStore {
    private static let cookiesAccount = "macbox.dev.cookies"
    private static let grandSlamAccount = "macbox.dev.grandslam"

    struct GrandSlamSession: Codable {
        let appleID: String
        let dsid: String
        let gsToken: String
    }

    static func save(_ session: DeveloperSession) {
        if !session.idmsaCookies.isEmpty,
           let data = try? JSONEncoder().encode(session.idmsaCookies) {
            VibeKeychain.saveData(data, account: cookiesAccount)
        } else {
            VibeKeychain.saveData(Data(), account: cookiesAccount)
        }
        if !session.dsid.isEmpty, !session.gsToken.isEmpty,
           let data = try? JSONEncoder().encode(GrandSlamSession(appleID: session.appleID,
                                                                 dsid: session.dsid,
                                                                 gsToken: session.gsToken)) {
            VibeKeychain.saveData(data, account: grandSlamAccount)
        } else {
            VibeKeychain.saveData(Data(), account: grandSlamAccount)
        }
    }

    static func cookies() -> [String: String] {
        guard let data = VibeKeychain.readData(account: cookiesAccount),
              let cookies = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return cookies
    }

    static func grandSlam() -> GrandSlamSession? {
        guard let data = VibeKeychain.readData(account: grandSlamAccount),
              let saved = try? JSONDecoder().decode(GrandSlamSession.self, from: data) else { return nil }
        return saved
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

    struct AnisetteResult {
        let headers: AnisetteHeaders
        let source: String
    }

    struct SavedSessionOutcome {
        let session: DeveloperSession?
        let teams: [DevTeam]
        let lines: [String]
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

    static func anisetteHost(_ server: String) -> String {
        if let host = URL(string: AnisetteSettings.normalizedURLString(server))?.host, !host.isEmpty {
            return host
        }
        return server
    }

    static func anisetteSource(server: String, imported: Bool) -> String {
        if server == "none" { return "no anisette headers (on-device anisette is off in this build)" }
        let host = anisetteHost(server)
        return imported
            ? "imported SideStore identity on this iPhone, headers from server \(host)"
            : "server \(host)"
    }

    static func methodName(isIdmsa: Bool) -> String { isIdmsa ? "idmsa" : "GrandSlam" }

    static func sentence(_ text: String) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "" }
        if clean.hasSuffix(".") || clean.hasSuffix("!") || clean.hasSuffix("?") { return clean }
        return clean + "."
    }

    static func signInLine(method: String, status: String, detail: String = "") -> String {
        let base = "\(method): \(status)."
        let extra = sentence(detail)
        return extra.isEmpty ? base : "\(base) \(extra)"
    }

    /// A newly fetched anisette header set. The one-time password expires, so the
    /// caller gets a new one for every capability request. The source text names
    /// the server or the imported on-device SideStore identity, for result lines.
    static func freshAnisette() async throws -> AnisetteResult {
        let servers = AnisetteSettings.signInServers
        var lastFailure = ""
        if let imported = SideConfImport.anisetteIdentity() {
            for server in servers {
                let host = anisetteHost(server)
                do {
                    let headers = try await RemoteAnisette.fetchImported(server: server, identity: imported)
                    return AnisetteResult(headers: headers,
                                          source: "imported SideStore identity on this iPhone, headers from server \(host)")
                } catch {
                    lastFailure = "server \(host): \(error.localizedDescription)"
                }
            }
        }
        for server in servers {
            let host = anisetteHost(server)
            do {
                let headers = try await RemoteAnisette.fetch(server: server)
                return AnisetteResult(headers: headers, source: "server \(host)")
            } catch {
                lastFailure = "server \(host): \(error.localizedDescription)"
            }
        }
        if lastFailure.isEmpty {
            throw DeveloperServicesError.message("No anisette server answered. On-device anisette is off in this build.")
        }
        throw DeveloperServicesError.message("No anisette server answered. Last error: \(lastFailure). On-device anisette is off in this build.")
    }

    /// Reuse the saved GrandSlam token or idmsa cookies when Apple still accepts
    /// them. A GrandSlam-only session counts as signed in. Returns the team list
    /// from the same request so no extra team request is needed. The app's live
    /// Apple cookies from the onboarding sign-in count too.
    static func reuseSavedSession(appleID: String) async -> SavedSessionOutcome {
        if let saved = DeveloperSessionStore.grandSlam(),
           saved.appleID.caseInsensitiveCompare(appleID) == .orderedSame,
           !saved.dsid.isEmpty, !saved.gsToken.isEmpty {
            let anisette: AnisetteResult
            do {
                anisette = try await freshAnisette()
            } catch {
                HengeLog.log("onboarding", "capabilities: saved GrandSlam session skipped, no anisette")
                return SavedSessionOutcome(session: nil, teams: [],
                                           lines: [signInLine(method: "GrandSlam", status: "failed", detail: error.localizedDescription),
                                                   "Signing in again."])
            }
            var session = DeveloperSession(appleID: appleID, dsid: saved.dsid, gsToken: saved.gsToken,
                                           anisette: anisette.headers)
            session.authMethod = "GrandSlam"
            session.anisetteSource = anisette.source
            do {
                let teams = try await DeveloperServices.teams(session)
                HengeLog.log("onboarding", "capabilities: saved GrandSlam session is still good")
                return SavedSessionOutcome(session: session, teams: teams,
                                           lines: [signInLine(method: "GrandSlam", status: "successfully authenticated"),
                                                   "Saved session accepted. Anisette: \(anisette.source)."])
            } catch {
                HengeLog.log("onboarding", "capabilities: saved GrandSlam session was not accepted, signing in again")
                return SavedSessionOutcome(session: nil, teams: [],
                                           lines: [signInLine(method: "GrandSlam", status: "failed", detail: error.localizedDescription),
                                                   "Signing in again."])
            }
        }
        var cookies = DeveloperSessionStore.cookies()
        let fromStore = !cookies.isEmpty
        if cookies.isEmpty { cookies = IdmsaAuth.appleCookies() }
        guard !cookies.isEmpty else { return SavedSessionOutcome(session: nil, teams: [], lines: []) }
        let anisette: AnisetteResult
        do {
            anisette = try await freshAnisette()
        } catch {
            HengeLog.log("onboarding", "capabilities: saved session skipped, no anisette")
            return SavedSessionOutcome(session: nil, teams: [],
                                       lines: [signInLine(method: "idmsa", status: "failed", detail: error.localizedDescription),
                                               "Signing in again."])
        }
        var session = DeveloperSession(appleID: appleID, dsid: "", gsToken: "",
                                       anisette: anisette.headers, idmsaCookies: cookies)
        session.authMethod = "idmsa"
        session.anisetteSource = anisette.source
        do {
            let teams = try await DeveloperServices.teams(session)
            let which = fromStore ? "saved idmsa cookies" : "Apple cookies from this app"
            HengeLog.log("onboarding", "capabilities: saved developer session is still good")
            return SavedSessionOutcome(session: session, teams: teams,
                                       lines: [signInLine(method: "idmsa", status: "successfully authenticated"),
                                               "Saved session accepted (\(which)). Anisette: \(anisette.source)."])
        } catch {
            HengeLog.log("onboarding", "capabilities: saved developer session was not accepted, signing in again")
            return SavedSessionOutcome(session: nil, teams: [],
                                       lines: [signInLine(method: "idmsa", status: "failed", detail: error.localizedDescription),
                                               "Signing in again."])
        }
    }

    static func chooseTeam(from teams: [DevTeam]) throws -> DevTeam {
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

    static func resolveTeam(session: DeveloperSession) async throws -> DevTeam {
        let teams = try await DeveloperServices.teams(session)
        return try chooseTeam(from: teams)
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
    /// Never throws: Apple's answer (accepted or refused with its HTTP status
    /// and detail) comes back as one CapabilityResult, so one refusal does not
    /// stop the next one.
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
            return CapabilityResult(capability: capability, ok: false, status: nil,
                                    detail: "MacBox could not make the request address.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.timeoutInterval = 30
        do {
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        } catch {
            return CapabilityResult(capability: capability, ok: false, status: nil,
                                    detail: "MacBox could not make the request.")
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
            let host = url.host ?? "developerservices2.apple.com"
            return CapabilityResult(capability: capability, ok: false, status: nil,
                                    detail: "Could not reach Apple (\(host)): \(error.localizedDescription)")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let body = json(data)
        log("capability request: \(capability.rawValue) HTTP \(status)")
        if (200..<300).contains(status) {
            return CapabilityResult(capability: capability, ok: true, status: status, detail: "")
        }
        return CapabilityResult(capability: capability, ok: false, status: status,
                                detail: capabilityDetail(body))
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

    private static func capabilityDetail(_ body: [String: Any]) -> String {
        if let errors = body["errors"] as? [[String: Any]] {
            var parts: [String] = []
            for error in errors {
                if let detail = error["detail"] as? String, !detail.isEmpty { parts.append(detail) }
                else if let title = error["title"] as? String, !title.isEmpty { parts.append(title) }
            }
            if !parts.isEmpty { return String(parts.joined(separator: "; ").prefix(240)) }
        }
        if let e = body["error"] as? String, !e.isEmpty { return String(e.prefix(240)) }
        if let e = body["userString"] as? String, !e.isEmpty { return String(e.prefix(240)) }
        if let e = body["detail"] as? String, !e.isEmpty { return String(e.prefix(240)) }
        return ""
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
    @Published var showWebSignIn = false
    private var pending: PendingTwoFactor?

    private func log(_ line: String) { HengeLog.log("onboarding", "capabilities: \(line)") }

    private func announce(_ text: String) {
        guard !text.isEmpty else { return }
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private func append(_ line: String) {
        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        lines.append(clean)
        status = clean
        announce(clean)
    }

    private func finish(_ line: String) {
        append(line)
        busy = false
    }

    /// The main button. Reuses a saved session when Apple still accepts it;
    /// when there is no saved session it opens the in-app Apple sign-in page.
    func start() {
        begin(preferWebSignIn: true)
    }

    /// The scripted idmsa sign-in (and GrandSlam fallback), kept as a second button.
    func startScripted() {
        begin(preferWebSignIn: false)
    }

    private func begin(preferWebSignIn: Bool) {
        showPanel = true
        guard !busy else { return }
        busy = true
        lines = []
        status = "Signing in to Apple…"
        needsCode = false
        code = ""
        pending = nil
        showWebSignIn = false
        log("start")
        announce("Requesting extra memory capabilities from Apple.")
        Task { await run(preferWebSignIn: preferWebSignIn) }
    }

    /// Opens the in-app Apple sign-in page directly.
    func startWebSignIn() {
        showPanel = true
        guard !busy else { return }
        lines = []
        needsCode = false
        code = ""
        pending = nil
        busy = false
        status = "Sign in to Apple in the app window."
        showWebSignIn = true
        log("web sign in: open")
        announce("Apple sign in page. Sign in to Apple in the app window.")
    }

    func submitCode() {
        guard !busy, let p = pending else { return }
        let clean = code.filter { $0.isNumber }
        guard clean.count == 6 else {
            status = "The code has six digits. Type them all."
            announce(status)
            return
        }
        let method = ExtraCapabilities.methodName(isIdmsa: p.isIdmsa)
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
                let source = session.anisetteSource.isEmpty
                    ? ExtraCapabilities.anisetteSource(server: p.server, imported: p.importedIdentity)
                    : session.anisetteSource
                append(ExtraCapabilities.signInLine(method: method, status: "successfully authenticated"))
                append("Anisette: \(source.isEmpty ? "not recorded" : source).")
                log("two-factor ok")
                let team: DevTeam
                do {
                    team = try await ExtraCapabilities.resolveTeam(session: session)
                } catch {
                    finish("List teams: failed. \(ExtraCapabilities.sentence(error.localizedDescription))")
                    return
                }
                append("List teams: ok. Team \(team.name) (\(team.id)).")
                await requestAndReinstall(session: session, team: team)
            } catch {
                busy = false
                append(ExtraCapabilities.signInLine(method: method, status: "failed", detail: error.localizedDescription))
                log("two-factor failed")
            }
        }
    }

    private func run(preferWebSignIn: Bool) async {
        let credentials = ExtraCapabilities.savedCredentials()
        if let credentials {
            let saved = await ExtraCapabilities.reuseSavedSession(appleID: credentials.appleID)
            for line in saved.lines { append(line) }
            if let savedSession = saved.session {
                do {
                    let team = try ExtraCapabilities.chooseTeam(from: saved.teams)
                    append("List teams: ok. Team \(team.name) (\(team.id)).")
                    await requestAndReinstall(session: savedSession, team: team)
                } catch {
                    finish("Choose team: failed. \(ExtraCapabilities.sentence(error.localizedDescription))")
                }
                return
            }
        }
        if preferWebSignIn {
            busy = false
            status = "Sign in to Apple in the app window."
            showWebSignIn = true
            log("web sign in: open")
            announce("Apple sign in page. Sign in to Apple in the app window.")
            return
        }
        guard let credentials else {
            finish("Sign in: failed. Save your Apple ID and password in Settings first.")
            return
        }
        guard let session = await signIn(credentials: credentials) else { return }
        do {
            let team = try await ExtraCapabilities.resolveTeam(session: session)
            append("List teams: ok. Team \(team.name) (\(team.id)).")
            await requestAndReinstall(session: session, team: team)
        } catch {
            finish("List teams: failed. \(ExtraCapabilities.sentence(error.localizedDescription))")
        }
    }

    /// Called with the apple.com cookies from the in-app Apple sign-in page.
    /// Saves them as the idmsa session and runs the existing portal and capability flow.
    func handleWebCookies(_ cookies: [String: String]) {
        showWebSignIn = false
        guard !cookies.isEmpty else {
            guard !busy else { return }
            finish(ExtraCapabilities.signInLine(method: "web sign in", status: "failed", detail: "Apple sent no session cookies. Try again."))
            log("web sign in: no cookies")
            return
        }
        guard !busy else { return }
        busy = true
        status = "Signing in to Apple…"
        announce(status)
        log("web sign in: captured \(cookies.count) cookies: \(cookies.keys.sorted().joined(separator: ", "))")
        Task {
            do {
                let fresh = try await ExtraCapabilities.freshAnisette()
                let appleID = ExtraCapabilities.savedCredentials()?.appleID ?? ""
                var session = DeveloperSession(appleID: appleID, dsid: "", gsToken: "",
                                               anisette: fresh.headers, idmsaCookies: cookies)
                session.authMethod = "web sign in"
                session.anisetteSource = fresh.source
                append(ExtraCapabilities.signInLine(method: "web sign in", status: "successfully authenticated"))
                append("Anisette: \(fresh.source).")
                log("web sign in ok")
                let team: DevTeam
                do {
                    team = try await ExtraCapabilities.resolveTeam(session: session)
                } catch {
                    finish("List teams: failed. \(ExtraCapabilities.sentence(error.localizedDescription))")
                    return
                }
                // Save the session only after Apple accepted it for the team list.
                DeveloperSessionStore.save(session)
                append("List teams: ok. Team \(team.name) (\(team.id)).")
                await requestAndReinstall(session: session, team: team)
            } catch {
                finish(ExtraCapabilities.signInLine(method: "web sign in", status: "failed", detail: error.localizedDescription))
                log("web sign in failed")
            }
        }
    }

    func handleWebSignInFailure(_ detail: String) {
        showWebSignIn = false
        guard !busy else { return }
        finish(ExtraCapabilities.signInLine(method: "web sign in", status: "failed", detail: detail))
        log("web sign in failed")
    }

    /// Sign in once with idmsa. If idmsa is unavailable (not a wrong password or
    /// locked account), try GrandSlam once. No other retries.
    private func signIn(credentials: ExtraCapabilities.Credentials) async -> DeveloperSession? {
        var result: DeveloperServices.SignInResult?
        var usedFallback = false
        var fallbackReason: String?
        do {
            result = try await IdmsaAuth.signIn(appleID: credentials.appleID,
                                                password: credentials.password,
                                                maxAttempts: 1)
        } catch let fallback as IdmsaAuth.Fallback {
            fallbackReason = fallback.reason
        } catch {
            let message = error.localizedDescription
            let lower = message.lowercased()
            if lower.contains("unable to sign you in") || lower.contains("try again later") {
                // Apple refused the web sign-in service for now. That is not a wrong password.
                fallbackReason = message
            } else {
                finish(ExtraCapabilities.signInLine(method: "idmsa", status: "failed", detail: message))
                log("idmsa sign in failed")
                return nil
            }
        }
        if let reason = fallbackReason {
            append(ExtraCapabilities.signInLine(method: "idmsa", status: "failed", detail: reason))
            log("sign in idmsa unavailable: \(reason)")
            do {
                result = try await SideSignAuth.signIn(appleID: credentials.appleID,
                                                       password: credentials.password,
                                                       maxAttempts: 1)
                usedFallback = true
            } catch {
                finish(ExtraCapabilities.signInLine(method: "GrandSlam", status: "failed", detail: error.localizedDescription))
                log("GrandSlam sign in failed")
                return nil
            }
        }
        guard let result else { return nil }
        return handleSignInResult(result, usedFallback: usedFallback)
    }

    private func handleSignInResult(_ result: DeveloperServices.SignInResult, usedFallback: Bool) -> DeveloperSession? {
        let method = usedFallback ? "GrandSlam" : "idmsa"
        if let signedIn = result.session {
            DeveloperSessionStore.save(signedIn)
            let source = !signedIn.anisetteSource.isEmpty ? signedIn.anisetteSource : result.anisetteSource
            append(ExtraCapabilities.signInLine(method: method, status: "successfully authenticated"))
            append("Anisette: \(source.isEmpty ? "not recorded" : source).")
            log("sign in ok with \(method)")
            return signedIn
        }
        if let p = result.pending {
            pending = p
            needsCode = true
            busy = false
            let source = !result.anisetteSource.isEmpty
                ? result.anisetteSource
                : ExtraCapabilities.anisetteSource(server: p.server, imported: p.importedIdentity)
            append(ExtraCapabilities.signInLine(method: method, status: "enter authentication code"))
            append("Anisette: \(source.isEmpty ? "not recorded" : source).")
            status = result.message ?? "Apple sent a six-digit code. Type it, then tap Continue."
            announce("Verification code from Apple. \(status)")
            log("two-factor required")
            return nil
        }
        finish(ExtraCapabilities.signInLine(method: method, status: "failed", detail: "Apple did not finish the sign in."))
        return nil
    }

    private func requestAndReinstall(session initial: DeveloperSession, team: DevTeam) async {
        var session = initial
        status = "Listing App IDs…"
        let selection: ExtraCapabilities.AppIDSelection
        do {
            selection = try await ExtraCapabilities.resolveAppID(session: session, team: team)
        } catch {
            finish("List App IDs: failed. \(ExtraCapabilities.sentence(error.localizedDescription))")
            return
        }
        let appID = selection.appID
        append("List App IDs: ok. Using \(appID.identifier)\(selection.isHelperOnly ? " (JIT helper)" : "").")
        let method = ExtraCapabilities.methodName(isIdmsa: session.isIdmsa)
        append("Request auth: \(method).")
        status = "Asking Apple about \(appID.identifier)…"
        announce(status)
        log("app id \(appID.identifier) for team \(team.id), auth \(method)")
        var accepted: [MemoryCapability] = []
        for capability in MemoryCapability.allCases {
            let fresh: ExtraCapabilities.AnisetteResult
            do {
                fresh = try await ExtraCapabilities.freshAnisette()
            } catch {
                append("\(capability.title) request: failed. \(ExtraCapabilities.sentence(error.localizedDescription))")
                log("\(capability.rawValue): no anisette")
                continue
            }
            append("Anisette: \(fresh.source).")
            session.anisette = fresh.headers
            let result = await DeveloperServices.requestCapability(capability, appID: appID,
                                                                    team: team, session: session)
            append(result.line)
            log("\(capability.rawValue): \(result.ok ? "enabled" : "refused"), HTTP \(result.status.map { String($0) } ?? "none")")
            if result.ok { accepted.append(capability) }
        }
        guard !accepted.isEmpty else {
            append("Result: Apple did not enable an extra capability for \(appID.identifier).")
            busy = false
            return
        }
        if selection.isHelperOnly {
            append("Result: MacBox found only its JIT helper App ID. Install MacBox with SideStore with this Apple ID first, then try again.")
            busy = false
            return
        }
        guard VibePairingFileStore.isReady else {
            append("Result: Apple accepted the request. To use it, import your pairing file in Settings, then tap the button again.")
            busy = false
            return
        }
        append("Apple accepted the request. Signing and installing MacBox again…")
        let keys = accepted.map { $0.entitlementKey }
        do {
            _ = try await SelfReinstall.reinstall(appID: appID, team: team, session: session,
                                                  extraEntitlementKeys: keys,
                                                  progress: { [weak self] (line: String) in self?.append(line) }) { _ in }
            let names = accepted.map { $0.title }.joined(separator: " and ")
            append("MacBox was signed and installed again with \(names). Close MacBox fully and open it again.")
            OnboardingState.shared.awaitingReinstall = true
            log("reinstall done with \(keys.joined(separator: ", "))")
        } catch let failure as SelfReinstall.Failure {
            let line = failure.reportLine
            append(line)
            log("reinstall failed: \(line)")
        } catch {
            let line = "Re-sign: failed. \(ExtraCapabilities.sentence(error.localizedDescription))"
            append(line)
            log("reinstall failed: \(error.localizedDescription)")
        }
        busy = false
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
    @FocusState private var codeFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                if !model.needsCode {
                    Section {
                        Button("Sign in to Apple in the app") {
                            model.startWebSignIn()
                        }
                        .disabled(model.busy)
                        .foregroundStyle(Desk.accentLight)
                        .accessibilityLabel("Sign in to Apple in the app")
                        .accessibilityHint("Opens Apple's sign-in page inside MacBox. Sign in there, then MacBox asks Apple for the extra capabilities.")
                    } header: {
                        Text("Web sign in").font(.headline).foregroundStyle(Desk.text)
                    }
                    .listRowBackground(Desk.card)
                }

                if model.needsCode {
                    Section {
                        TextField("Verification code from Apple", text: $model.code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .font(.system(size: 22))
                            .focused($codeFocused)
                            .accessibilityLabel("Verification code from Apple")
                            .accessibilityHint("Type the six digits Apple sent to your trusted devices or phone, then tap Continue.")
                        Button("Continue") { model.submitCode() }
                            .disabled(model.busy)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Desk.accentLight)
                            .accessibilityLabel("Continue with the verification code")
                    } header: {
                        Text("Apple sign-in code").font(.headline).foregroundStyle(Desk.text)
                    }
                    .listRowBackground(Desk.card)
                }

                Section {
                    Button("Request extra memory capabilities from Apple") {
                        model.start()
                    }
                    .disabled(model.busy)
                    .accessibilityLabel("Request extra memory capabilities from Apple")
                    .accessibilityHint("Asks Apple for the extra capabilities, then signs and installs MacBox again if Apple accepts one.")
                    Button("Sign in with scripted Apple web sign-in") {
                        model.startScripted()
                    }
                    .disabled(model.busy)
                    .accessibilityLabel("Sign in with scripted Apple web sign-in")
                    .accessibilityHint("Uses MacBox's own Apple sign-in steps instead of the in-app browser page. Try this only if the in-app page does not work.")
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
                    Text("MacBox asks Apple to turn on Extended Virtual Addressing and Increased Debugging Memory Limit for the MacBox App ID, one at a time. If Apple accepts one, MacBox gets a new signing profile that carries it, signs itself again and installs itself again with the pairing file. Each result line names the step and shows Apple's HTTP status and short detail. Your Apple ID and password stay in the keychain and are never shown or logged. The secret two-factor code is never logged.")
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
        .sheet(isPresented: $model.showWebSignIn) {
            AppleWebSignInView(onCookies: { model.handleWebCookies($0) },
                               onFailure: { model.handleWebSignInFailure($0) })
        }
        .onChange(of: model.needsCode) { needs in
            if needs {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    codeFocused = true
                    UIAccessibility.post(notification: .announcement,
                                         argument: "Verification code from Apple. Type the six-digit code, then tap Continue.")
                }
            } else {
                codeFocused = false
            }
        }
        .onAppear {
            if model.needsCode {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { codeFocused = true }
            }
        }
    }
}
