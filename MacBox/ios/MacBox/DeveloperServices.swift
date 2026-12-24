import Foundation
import CryptoKit
import CommonCrypto
import Security

/// Talks to Apple's developer services with a free Apple ID, the same way Get More RAM does:
/// anisette from an anisette server, GrandSlam sign-in with SRP and two-factor code, then the
/// developer services v1 JSON:API for teams, App IDs and the INCREASED_MEMORY_LIMIT capability.
/// Nothing goes through a signing server. The Apple ID and password stay in this app's keychain
/// and are never logged.
enum DeveloperServicesError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let m): return m }
    }
}

// MARK: - Models

struct DevTeam: Identifiable, Hashable {
    let id: String      // the team id, also the seed id: ABCDE12345
    let name: String
}

struct DevAppID: Identifiable, Hashable {
    let id: String          // the App ID record id in the developer portal
    let identifier: String  // com.andrew.macbox.ABCDE12345
    let name: String
    let hasIncreasedMemory: Bool
}

struct DeveloperSession {
    let appleID: String
    let dsid: String
    let gsToken: String
    var anisette: AnisetteHeaders
    /// Cookies from the idmsa web sign-in (name -> value). Empty for GrandSlam sessions.
    var idmsaCookies: [String: String] = [:]
    /// Plain name of the sign-in method, for result lines. Empty for old sessions.
    var authMethod: String = ""
    /// Where the anisette headers came from, for result lines. Empty for old sessions.
    var anisetteSource: String = ""
    /// True when the developer portal uses the idmsa cookies instead of a GrandSlam token.
    var isIdmsa: Bool { !idmsaCookies.isEmpty && gsToken.isEmpty }
}

/// A sign-in that is waiting for the two-factor code (GrandSlam or idmsa flow).
struct PendingTwoFactor {
    let appleID: String
    let password: String
    let dsid: String
    let idmsToken: String
    let anisette: AnisetteHeaders
    let server: String
    let importedIdentity: Bool
    // idmsa continuation state. Empty for GrandSlam sign-ins.
    var idmsaCookies: [String: String] = [:]
    var idmsaSessionID: String = ""
    var idmsaScnt: String = ""
    var idmsaServiceKey: String = ""
    var idmsaPhoneID: Int? = nil
    var idmsaPhoneMode: String = ""
    var idmsaAuthAttributes: String = ""
    var idmsaFrameID: String = ""
    var idmsaSessionToken: String = ""
    var idmsaTrustToken: String = ""
    var idmsaAccountCountry: String = ""
    var isIdmsa: Bool { !idmsaSessionID.isEmpty }
}

// MARK: - GrandSlam and developer services

enum DeveloperServices {
    static let servicesBase = "https://developerservices2.apple.com/services/v1"
    static let gsaBase = "https://gsa.apple.com"
    /// The Mac identity Apple's GrandSlam edge accepts (SideSign / SideStore #1745).
    static let gsaClientInfo = SideSignAuth.defaultClientInfo
    static let gsaUserAgent = SideSignAuth.gsaUserAgent

    static func clientInfo(_ anisette: AnisetteHeaders) -> String { anisette.clientInfo }

    static func log(_ line: String) { HengeLog.log("onboarding", line) }

    // MARK: plist requests

    private static func plistData(_ object: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
    }
    private static func plistObject(_ data: Data) -> [String: Any] {
        if let p = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] {
            return p
        }
        // Some answers are JSON, not an XML plist.
        if let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return j
        }
        return [:]
    }
    private static func bodyDict(_ root: [String: Any]) -> [String: Any] {
        (root["Response"] as? [String: Any]) ?? root
    }
    static func intValue(_ v: Any?) -> Int? {
        if let n = v as? NSNumber { return n.intValue }
        if let i = v as? Int { return i }
        if let s = v as? String { return Int(s) }
        return nil
    }
    private static func statusDict(_ root: [String: Any], _ body: [String: Any]) -> [String: Any]? {
        if let s = body["Status"] as? [String: Any] { return s }
        if let s = root["Status"] as? [String: Any] { return s }
        return nil
    }
    private static func statusCode(_ root: [String: Any], _ body: [String: Any]) -> Int? {
        let status = statusDict(root, body)
        if let v = status?["ec"], let ec = intValue(v) { return ec }
        if let v = body["ec"], let ec = intValue(v) { return ec }
        if let v = root["ec"], let ec = intValue(v) { return ec }
        return nil
    }
    private static func statusMessage(_ root: [String: Any], _ body: [String: Any]) -> String {
        let status = statusDict(root, body)
        return (status?["em"] as? String) ?? (body["em"] as? String) ?? (root["em"] as? String) ?? ""
    }

    static func makeURL(_ string: String) throws -> URL {
        guard let url = URL(string: string) else {
            throw DeveloperServicesError.message("MacBox could not make the request address.")
        }
        return url
    }

    private static func gsaHeaders(_ anisette: AnisetteHeaders, extra: [String: String] = [:]) -> [String: String] {
        var h = anisette.httpHeaders.filter { !$0.value.isEmpty }
        h["Content-Type"] = "text/x-xml-plist"
        h["Accept"] = "*/*"
        h["X-MMe-Client-Info"] = clientInfo(anisette)
        h["User-Agent"] = gsaUserAgent
        h["Connection"] = "close"
        for (k, v) in extra { h[k] = v }
        return h
    }

    private static func gsaInit(appleID: String, A: Data, challenge: String, anisette: AnisetteHeaders) -> [String: Any] {
        [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "A2k": A,
                "ps": ["s2k", "s2k_fo"],
                "cpd": anisette.cpd,
                "u": appleID,
                "o": "init",
                "c": challenge,
            ] as [String: Any],
        ]
    }

    private static func gsaComplete(appleID: String, challenge: String, M1: Data, anisette: AnisetteHeaders) -> [String: Any] {
        [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "c": challenge,
                "M1": M1,
                "cpd": anisette.cpd,
                "u": appleID,
                "o": "complete",
            ] as [String: Any],
        ]
    }

    // MARK: Sign in

    struct SignInResult {
        let session: DeveloperSession?
        let pending: PendingTwoFactor?
        let message: String?
        var method: String = ""
        var anisetteSource: String = ""
    }

    /// First step: Apple ID and password. Uses Apple's idmsa web sign-in first (IdmsaAuth.swift).
    /// GrandSlam (SideSignAuth.swift) is the fallback when idmsa cannot be reached.
    static func signIn(appleID: String, password: String) async throws -> SignInResult {
        do {
            return try await IdmsaAuth.signIn(appleID: appleID, password: password)
        } catch let fallback as IdmsaAuth.Fallback {
            log("sign in: idmsa not available (\(fallback.reason)); trying GrandSlam")
            return try await SideSignAuth.signIn(appleID: appleID, password: password)
        }
    }

    /// Second step: validate the six-digit code and get the session.
    static func submitCode(_ code: String, pending: PendingTwoFactor) async throws -> DeveloperSession {
        if pending.isIdmsa { return try await IdmsaAuth.submitCode(code, pending: pending) }
        return try await SideSignAuth.submitCode(code, pending: pending)
    }


    static func stringField(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }
    private static func dataField(_ v: Any?) -> Data? {
        if let d = v as? Data { return d }
        if let s = v as? String, let d = Data(base64Encoded: s, options: .ignoreUnknownCharacters) { return d }
        return nil
    }

    // MARK: Developer services headers

    private static func servicesHeaders(_ session: DeveloperSession, team: DevTeam? = nil) -> [String: String] {
        var h = session.anisette.httpHeaders
        h["Content-Type"] = "application/vnd.api+json"
        h["Accept"] = "application/json, text/plain, */*"
        h["Accept-Language"] = "en-us"
        h["User-Agent"] = "Xcode/26.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15"
        h["X-Apple-App-Info"] = "com.apple.gs.xcode.auth"
        h["X-Xcode-Version"] = "26.0"
        h["X-Apple-I-Identity-Id"] = session.dsid
        h["X-Apple-GS-Token"] = session.gsToken
        h["X-Apple-I-Locale"] = session.anisette.locale
        if let team { h["X-Apple-I-Tenant"] = team.id }
        return h
    }

    static func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
    static func errorText(_ body: [String: Any], _ status: Int) -> String {
        var detail = ""
        if let errors = body["errors"] as? [[String: Any]], let first = errors.first {
            detail = (first["detail"] as? String) ?? (first["title"] as? String) ?? ""
        }
        if detail.isEmpty, let e = body["error"] as? String { detail = e }
        if detail.isEmpty, let e = body["userString"] as? String { detail = e }
        detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.isEmpty { return "HTTP \(status): Apple did not say why." }
        return "HTTP \(status): \(String(detail.prefix(240)))"
    }

    // MARK: Teams

    static func teams(_ session: DeveloperSession) async throws -> [DevTeam] {
        if session.isIdmsa { return try await idmsaTeams(session) }
        // v1 JSON:API first.
        if let teams = try? await teamsV1(session), !teams.isEmpty { return teams }
        return try await teamsLegacy(session)
    }

    private static func teamsV1(_ session: DeveloperSession) async throws -> [DevTeam] {
        var req = URLRequest(url: try makeURL(servicesBase + "/teams"))
        req.httpMethod = "GET"
        for (k, v) in servicesHeaders(session) { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw DeveloperServicesError.message(errorText(json(data), status)) }
        let body = json(data)
        let items = body["data"] as? [[String: Any]] ?? []
        var out: [DevTeam] = []
        for item in items {
            let id = stringField(item["id"]) ?? ""
            let attrs = item["attributes"] as? [String: Any] ?? [:]
            let name = (attrs["name"] as? String) ?? (attrs["teamName"] as? String) ?? id
            if !id.isEmpty { out.append(DevTeam(id: id, name: name)) }
        }
        if out.isEmpty { throw DeveloperServicesError.message("No developer team was found for this Apple ID.") }
        log("teams: \(out.count) found")
        return out
    }

    /// The older QH65B2 developer portal call AltSign uses, as a fallback.
    private static func teamsLegacy(_ session: DeveloperSession) async throws -> [DevTeam] {
        var req = URLRequest(url: try makeURL("https://developerservices2.apple.com/services/QH65B2/listTeams.action?clientId=XABBG36SBA"))
        req.httpMethod = "POST"
        var h = gsaHeaders(session.anisette)
        h["Content-Type"] = "text/x-xml-plist"
        h["Accept"] = "text/x-xml-plist"
        h["User-Agent"] = "Xcode"
        h["X-Apple-I-Identity-Id"] = session.dsid
        h["X-Apple-GS-Token"] = session.gsToken
        for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }
        let plist: [String: Any] = [
            "clientId": "XABBG36SBA",
            "protocolVersion": "QH65B2",
            "requestId": UUID().uuidString,
        ]
        req.httpBody = try plistData(plist)
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let root = plistObject(data)
        let failureResult = root["result"] as? [String: Any] ?? root
        let failureMessage = ((failureResult["userString"] as? String) ?? (failureResult["errorString"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard (200..<300).contains(status) else {
            let extra = failureMessage.isEmpty ? "Apple did not say why." : String(failureMessage.prefix(240))
            throw DeveloperServicesError.message("HTTP \(status) for the team list: \(extra)")
        }
        let list = root["teams"] as? [[String: Any]] ?? []
        let out = list.compactMap { t -> DevTeam? in
            let id = (t["teamId"] as? String) ?? (t["teamIdentifier"] as? String) ?? ""
            let name = (t["name"] as? String) ?? (t["teamName"] as? String) ?? id
            return id.isEmpty ? nil : DevTeam(id: id, name: name)
        }
        if out.isEmpty {
            let result = root["result"] as? [String: Any] ?? root
            let message = (result["userString"] as? String) ?? (result["errorString"] as? String) ?? "No developer team was found for this Apple ID."
            throw DeveloperServicesError.message(message)
        }
        log("teams (legacy): \(out.count) found")
        return out
    }

    // MARK: App IDs

    static func appIDs(_ session: DeveloperSession, team: DevTeam) async throws -> [DevAppID] {
        if session.isIdmsa { return try await idmsaAppIDs(session, team: team) }
        var all: [DevAppID] = []
        var url = try makeURL(servicesBase + "/bundleIds?limit=200&include=bundleIdCapabilities")
        var pages = 0
        while pages < 20 {
            pages += 1
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            for (k, v) in servicesHeaders(session, team: team) { req.setValue(v, forHTTPHeaderField: k) }
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw DeveloperServicesError.message(errorText(json(data), status)) }
            let body = json(data)
            // The list request asks for include=bundleIdCapabilities. Each included
            // resource says which capability it is and whether it is enabled.
            var enabledIncreasedMemory: Set<String> = []
            for inc in body["included"] as? [[String: Any]] ?? [] {
                let type = (inc["type"] as? String) ?? ""
                guard let id = stringField(inc["id"]), !id.isEmpty else { continue }
                let attrs = inc["attributes"] as? [String: Any] ?? [:]
                let rel = (inc["relationships"] as? [String: Any])?["capability"] as? [String: Any]
                let capId = ((rel?["data"] as? [String: Any])?["id"] as? String) ?? (attrs["capability"] as? String) ?? (type == "capabilities" ? id : "")
                let enabled: Bool
                if let b = attrs["enabled"] as? Bool { enabled = b }
                else if let s = attrs["enabled"] as? String { enabled = (s as NSString).boolValue }
                else { enabled = true }
                if enabled && capId.uppercased() == "INCREASED_MEMORY_LIMIT" { enabledIncreasedMemory.insert(id) }
            }
            for item in body["data"] as? [[String: Any]] ?? [] {
                let id = stringField(item["id"]) ?? ""
                let attrs = item["attributes"] as? [String: Any] ?? [:]
                let identifier = (attrs["identifier"] as? String) ?? ""
                let name = (attrs["name"] as? String) ?? identifier
                let rel = (item["relationships"] as? [String: Any])?["bundleIdCapabilities"] as? [String: Any]
                let capList = rel?["data"] as? [[String: Any]] ?? []
                var has = false
                for c in capList {
                    let cType = (c["type"] as? String) ?? "bundleIdCapabilities"
                    guard cType == "bundleIdCapabilities" || cType == "capabilities" else { continue }
                    if let cid = stringField(c["id"]), enabledIncreasedMemory.contains(cid) || cid.uppercased() == "INCREASED_MEMORY_LIMIT" {
                        has = true
                    }
                }
                if !has, let capId = (attrs["capability"] as? String), capId.uppercased() == "INCREASED_MEMORY_LIMIT" { has = true }
                if !id.isEmpty, !identifier.isEmpty { all.append(DevAppID(id: id, identifier: identifier, name: name, hasIncreasedMemory: has)) }
            }
            if let next = body["links"] as? [String: Any], let nextStr = next["next"] as? String {
                let nextURL: URL?
                if nextStr.hasPrefix("http") { nextURL = URL(string: nextStr) }
                else { nextURL = URL(string: servicesBase + "/" + nextStr.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) }
                guard let nextURL, nextURL != url else { break }
                url = nextURL
            } else { break }
        }
        log("app ids: \(all.count) found for team \(team.id)")
        return all
    }

    /// The App ID MacBox is signed with: com.andrew.macbox.<TEAMID> (the JIT helper sits under it).
    static func macBoxIdentifiers(team: DevTeam) -> [String] {
        let base = Bundle.main.bundleIdentifier ?? "com.andrew.macbox"
        var out: [String] = []
        if base.hasSuffix("." + team.id) {
            out.append(base)
            out.append(base + ".JITHelper")
        } else {
            out.append(base + "." + team.id)
            out.append(base + "." + team.id + ".JITHelper")
            out.append("com.andrew.macbox." + team.id)
            out.append("com.andrew.macbox." + team.id + ".JITHelper")
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    // MARK: Enable INCREASED_MEMORY_LIMIT

    /// PATCH v1/bundleIds/<record>, ported from SideInstaller's entitlements.rs and
    /// isideload app_ids.rs. It sends the full bundleIds attributes and one
    /// bundleIdCapabilities entry with the INCREASED_MEMORY_LIMIT capability enabled.
    static func enableIncreasedMemory(_ appID: DevAppID, team: DevTeam, session: DeveloperSession) async throws {
        guard !appID.identifier.uppercased().hasSuffix(".JITHELPER") else { return }
        if session.isIdmsa {
            try await idmsaEnableIncreasedMemory(appID, team: team, session: session)
            return
        }
        let url = try makeURL(servicesBase + "/bundleIds/" + appID.id)
        let capability: [String: Any] = [
            "type": "bundleIdCapabilities",
            "attributes": ["settings": [], "enabled": true],
            "relationships": ["capability": ["data": ["id": "INCREASED_MEMORY_LIMIT", "type": "capabilities"]]],
        ]
        let payload: [String: Any] = [
            "data": [
                "type": "bundleIds",
                "id": appID.id,
                "attributes": [
                    "hasExclusiveManagedCapabilities": false,
                    "teamId": team.id,
                    "bundleType": "bundle",
                    "identifier": appID.identifier,
                    "seedId": team.id,
                    "name": appID.name,
                ],
                "relationships": ["bundleIdCapabilities": ["data": [capability]]],
            ],
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        for (k, v) in patchHeaders(session) { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let body = json(data)
        log("enable capability: HTTP \(status), keys \(body.keys.sorted())")
        // SideInstaller treats any 2xx as success; Apple sometimes answers with an empty body.
        guard (200..<300).contains(status) else {
            log("enable capability: failed for \(appID.identifier)")
            throw DeveloperServicesError.message("Apple did not enable the capability for \(appID.identifier): \(errorText(body, status))")
        }
        log("enable capability: done for \(appID.identifier)")
    }

    /// The headers SideInstaller sends on the capability PATCH: GrandSlam base headers,
    /// the developer session headers, the anisette headers and JSON:API types.
    private static func patchHeaders(_ session: DeveloperSession) -> [String: String] {
        var h = session.anisette.httpHeaders.filter { !$0.value.isEmpty }
        h["Content-Type"] = "application/vnd.api+json"
        h["Accept"] = "application/vnd.api+json"
        h["X-MMe-Client-Info"] = clientInfo(session.anisette)
        h["User-Agent"] = gsaUserAgent
        h["X-Xcode-Version"] = "14.2 (14C18)"
        h["X-Apple-App-Info"] = "com.apple.gs.xcode.auth"
        h["X-Apple-GS-Token"] = session.gsToken
        h["X-Apple-I-Identity-Id"] = session.dsid
        return h
    }

    // MARK: Provisioning profile

    struct ProvisioningProfile {
        let data: Data
        let uuid: String
        let name: String
        let expires: Date?
    }

    /// A fresh development provisioning profile for the App ID, from Apple's QH65B2
    /// portal, the same call isideload's download_team_provisioning_profile makes.
    static func downloadTeamProvisioningProfile(appID: DevAppID, team: DevTeam, session: DeveloperSession) async throws -> ProvisioningProfile {
        if session.isIdmsa {
            return try await idmsaDownloadTeamProvisioningProfile(appID: appID, team: team, session: session)
        }
        let url = try makeURL("https://developerservices2.apple.com/services/QH65B2/ios/downloadTeamProvisioningProfile.action?clientId=XABBG36SBA")
        let body: [String: Any] = [
            "clientId": "XABBG36SBA",
            "protocolVersion": "QH65B2",
            "requestId": UUID().uuidString.uppercased(),
            "userLocale": ["en_US"],
            "teamId": team.id,
            "appIdId": appID.id,
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        var h = session.anisette.httpHeaders.filter { !$0.value.isEmpty }
        h["Content-Type"] = "text/x-xml-plist"
        h["Accept"] = "text/x-xml-plist"
        h["X-MMe-Client-Info"] = clientInfo(session.anisette)
        h["User-Agent"] = gsaUserAgent
        h["X-Xcode-Version"] = "14.2 (14C18)"
        h["X-Apple-App-Info"] = "com.apple.gs.xcode.auth"
        h["X-Apple-GS-Token"] = session.gsToken
        h["X-Apple-I-Identity-Id"] = session.dsid
        h["Connection"] = "close"
        for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try plistData(body)
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let root = plistObject(data)
        let result = root["result"] as? [String: Any] ?? root
        log("profile: HTTP \(status), keys \(root.keys.sorted())")
        let resultMessage = ((result["userString"] as? String) ?? (result["errorString"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = resultMessage.isEmpty ? "Apple did not say why." : String(resultMessage.prefix(240))
        if let code = intValue(result["resultCode"]), code != 0 {
            throw DeveloperServicesError.message("Apple did not give a new provisioning profile for \(appID.identifier) (HTTP \(status), code \(code)): \(detail)")
        }
        guard (200..<300).contains(status) else {
            throw DeveloperServicesError.message("Apple did not give a new provisioning profile for \(appID.identifier) (HTTP \(status)): \(detail)")
        }
        let profile = root["provisioningProfile"] as? [String: Any] ?? [:]
        guard let encoded = profile["encodedProfile"] as? Data, !encoded.isEmpty else {
            log("profile: no encodedProfile in the answer")
            throw DeveloperServicesError.message("Apple sent no provisioning profile for \(appID.identifier). Try again in a minute.")
        }
        let dateText = (profile["dateExpire"] as? String) ?? ""
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let expires = formatter.date(from: dateText) ?? (profile["dateExpire"] as? Date)
        log("profile: got \(encoded.count) bytes for \(appID.identifier)")
        return ProvisioningProfile(data: encoded,
                                   uuid: (profile["UUID"] as? String) ?? (profile["uuid"] as? String) ?? "",
                                   name: (profile["name"] as? String) ?? "",
                                   expires: expires)
    }

    /// What a provisioning profile grants, read from the plist inside its CMS wrapper.
    struct ProfileContents {
        let entitlements: [String: Any]
        let applicationIdentifier: String
        let teamIdentifier: String
        let provisionedDevices: [String]
        let expirationDate: Date?
        let developerCertificateCount: Int
        var hasIncreasedMemory: Bool {
            if let b = entitlements["com.apple.developer.kernel.increased-memory-limit"] as? Bool { return b }
            if let s = entitlements["com.apple.developer.kernel.increased-memory-limit"] as? String { return (s as NSString).boolValue }
            return false
        }
    }

    /// Reads the XML plist embedded in the profile's CMS data.
    static func inspectProfile(_ profileData: Data) throws -> ProfileContents {
        let start = Data("<?xml".utf8)
        let end = Data("</plist>".utf8)
        guard let startRange = profileData.range(of: start), let endRange = profileData.range(of: end, options: [], in: startRange.lowerBound..<profileData.endIndex) else {
            throw DeveloperServicesError.message("The new provisioning profile could not be read. Try again.")
        }
        let xml = profileData[startRange.lowerBound..<endRange.upperBound]
        guard let root = (try? PropertyListSerialization.propertyList(from: Data(xml), options: [], format: nil)) as? [String: Any] else {
            throw DeveloperServicesError.message("The new provisioning profile could not be read. Try again.")
        }
        let entitlements = root["Entitlements"] as? [String: Any] ?? [:]
        let appId = (entitlements["application-identifier"] as? String) ?? (root["application-identifier"] as? String) ?? ""
        let team = (root["TeamIdentifier"] as? [String])?.first ?? (root["TeamIdentifier"] as? String) ?? ""
        let certs = root["DeveloperCertificates"] as? [Any] ?? []
        return ProfileContents(entitlements: entitlements,
                               applicationIdentifier: appId,
                               teamIdentifier: team,
                               provisionedDevices: root["ProvisionedDevices"] as? [String] ?? [],
                               expirationDate: root["ExpirationDate"] as? Date,
                               developerCertificateCount: certs.count)
    }
}
