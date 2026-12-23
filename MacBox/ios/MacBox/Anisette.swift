import Foundation
import CryptoKit
import CommonCrypto
import Security

// Anisette server settings, headers and providers (moved from DeveloperServices.swift).

// MARK: - Anisette server settings

enum AnisetteSettings {
    /// SideStore's public anisette server. Andrew can change it in Settings.
    static let defaultServer = "https://ani.sidestore.io"
    static let serverKey = "macbox.anisette.server"
    static let preferOnDeviceKey = "macbox.anisette.preferOnDevice"
    static let identityIdentifierKey = "macbox.anisette.identifier"
    static let identityAdiBlobKey = "macbox.anisette.adiBlob"

    /// The full list SideStore syncs from its default source, https://servers.sidestore.io/servers.json.
    /// It is kept here too, so sign-in can try every server when the list source cannot be reached.
    static let sideStoreServers: [String] = [
        "https://ani.sidestore.io",
        "https://ani.sidestore.app",
        "https://ani.sidestore.zip",
        "https://ani.846969.xyz",
        "https://new.ani.sidestore.io",
        "https://mac-ani.jkcoxson.com",
        "https://ani.jkcoxson.com",
        "https://win.ani.sidestore.io",
        "https://ani.npeg.us",
        "http://5.249.163.88:6969",
        "https://anisette.wedotstud.io",
        "https://ani.xu30.top",
        "https://ani.owoellen.rocks",
        "https://ani.idevicehacked.com",
        "https://ani.neoarz.com",
        "https://ani3server.fly.dev",
        "https://ani.jaydenha.uk",
        "https://anisette.crystall1ne.dev",
        "https://omni.ethxn.xyz",
        "https://ani.sjwon0368.dpdns.org",
        "https://ani.uwucloud.fun",
        "https://anisette.lillq.me",
    ]

    /// The server from Settings first, then every server in SideStore's list, with no duplicates.
    static var signInServers: [String] {
        let configured = normalizedURLString(server)
        var seen = Set<String>()
        return ([configured] + sideStoreServers).filter { seen.insert($0.lowercased()).inserted }
    }

    static var server: String {
        get {
            let s = UserDefaults.standard.string(forKey: serverKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return s.isEmpty ? defaultServer : s
        }
        set {
            let s = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { UserDefaults.standard.removeObject(forKey: serverKey) }
            else { UserDefaults.standard.set(s, forKey: serverKey) }
        }
    }

    /// Off by default. On-device AuthKit anisette is not called in this build: it crashed on release.
    static var preferOnDevice: Bool {
        get { UserDefaults.standard.bool(forKey: preferOnDeviceKey) }
        set { UserDefaults.standard.set(newValue, forKey: preferOnDeviceKey) }
    }

    /// SideStore PR 1842 resetIdentity: clear both parts of the provisioned anisette identity
    /// (identifier and ADI blob) and cached answers. The next fetch then asks for a new identity.
    static func resetIdentity() {
        UserDefaults.standard.removeObject(forKey: identityIdentifierKey)
        UserDefaults.standard.removeObject(forKey: identityAdiBlobKey)
        SideConfImport.clearAnisetteIdentity()
        URLCache.shared.removeAllCachedResponses()
        HTTPCookieStorage.shared.removeCookies(since: .distantPast)
    }

    static func normalizedURLString(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return defaultServer }
        let lower = s.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return s }
        return "https://" + s
    }
}

// MARK: - Anisette (from an anisette server)

struct AnisetteHeaders {
    let machineID: String
    let oneTimePassword: String
    let routingInfo: String
    let deviceUniqueIdentifier: String
    let localUserID: String
    let serialNumber: String
    var serverClientInfo: String = ""
    var serverUserAgent: String = ""
    var serverClientTime: String = ""
    var serverTimeZone: String = ""
    var serverLocale: String = ""
    /// Empty headers, for when AuthKit has no anisette. The sign-in still tries, so Apple can give a clear error.
    static let unavailable = AnisetteHeaders(machineID: "", oneTimePassword: "", routingInfo: "0",
                                             deviceUniqueIdentifier: UUID().uuidString,
                                             localUserID: UUID().uuidString, serialNumber: "0")

    var clientTime: String {
        if !serverClientTime.isEmpty { return serverClientTime }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return f.string(from: Date())
    }
    var locale: String {
        if !serverLocale.isEmpty { return serverLocale }
        return Locale.current.identifier.replacingOccurrences(of: "-", with: "_")
    }
    var timeZone: String {
        if !serverTimeZone.isEmpty { return serverTimeZone }
        return TimeZone.current.identifier
    }

    /// The Mac client info for GrandSlam. Keep the server's identity, but Apple's edge
    /// rejects the "macOS;" OS label and the old 10.12.6 build, so fix both.
    var clientInfo: String {
        let raw = serverClientInfo.trimmingCharacters(in: .whitespacesAndNewlines)
        var base = raw.isEmpty ? DeveloperServices.gsaClientInfo : raw
        base = base.replacingOccurrences(of: "macOS;", with: "Mac OS X;")
        base = base.replacingOccurrences(of: "10.12.6;16G29", with: "26.6;25F84")
        return base
    }

    /// The User-Agent from this server's own client info, with the macOS label fixed.
    var userAgent: String {
        let raw = serverUserAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = raw.isEmpty ? DeveloperServices.gsaUserAgent : raw
        return base.replacingOccurrences(of: "macOS;", with: "Mac OS X;")
    }

    /// The `cpd` dictionary GrandSlam takes in its request body (same keys as SideSign).
    var cpd: [String: Any] {
        [
            "bootstrap": true,
            "icscrec": true,
            "pbe": false,
            "prkgen": true,
            "svct": "iCloud",
            "loc": locale,
            "X-Apple-Locale": locale,
            "X-Apple-I-Client-Time": clientTime,
            "X-Apple-I-TimeZone": timeZone,
            "X-Mme-Device-Id": deviceUniqueIdentifier,
            "X-Apple-I-MD": oneTimePassword,
            "X-Apple-I-MD-M": machineID,
            "X-Apple-I-MD-LU": localUserID,
            "X-Apple-I-MD-RINFO": routingInfo,
            "X-Apple-I-SRL-NO": serialNumber,
        ]
    }

    /// The anisette headers for developer services and App Store Connect requests.
    var httpHeaders: [String: String] {
        [
            "X-Apple-I-MD": oneTimePassword,
            "X-Apple-I-MD-M": machineID,
            "X-Apple-I-MD-LU": localUserID,
            "X-Apple-I-MD-RINFO": routingInfo,
            "X-Mme-Device-Id": deviceUniqueIdentifier,
            "X-MMe-Client-Info": clientInfo,
            "User-Agent": userAgent,
            "X-Apple-I-Client-Time": clientTime,
            "X-Apple-I-TimeZone": timeZone,
            "X-Apple-Locale": locale,
            "X-Apple-I-Locale": locale,
            "X-Apple-I-SRL-NO": serialNumber,
        ]
    }
}

enum RemoteAnisette {
    /// No cache and no cookies: every call must get a newly made identity from the server.
    private static let fetchSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    /// Gets anisette headers from an anisette server (the same kind SideStore and AltStore use).
    /// AuthKit on this iPhone is not called: its XPC object release crashed the sign-in.
    static func fetch(server: String) async throws -> AnisetteHeaders {
        let base = AnisetteSettings.normalizedURLString(server)
        guard let url = URL(string: base) else {
            throw DeveloperServicesError.message("The anisette server address is not valid. Check Settings.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 8
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await fetchSession.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw DeveloperServicesError.message("HTTP \(status) at anisette data.")
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DeveloperServicesError.message("The server did not send JSON anisette data.")
        }
        if let result = root["result"] as? String, result == "GetHeadersError" {
            throw DeveloperServicesError.message("The anisette server refused the request (GetHeadersError).")
        }
        let body = (root["result"] as? [String: Any]) ?? root
        func field(_ key: String) -> String {
            let v = body[key] ?? root[key]
            if let s = v as? String { return s }
            if let n = v as? NSNumber { return n.stringValue }
            return ""
        }
        let machine = field("X-Apple-I-MD-M")
        let otp = field("X-Apple-I-MD")
        guard !machine.isEmpty, !otp.isEmpty else {
            throw DeveloperServicesError.message("The server did not send the needed anisette data.")
        }
        var routing = field("X-Apple-I-MD-RINFO")
        if routing.isEmpty { routing = SideSignAuth.defaultRoutingInfo }
        let deviceID = field("X-Mme-Device-Id")
        let localUser = field("X-Apple-I-MD-LU")
        let serial = field("X-Apple-I-SRL-NO")
        // SideStore servers publish their own X-MMe-Client-Info and User-Agent at /v3/client_info.
        let serverInfo = await fetchServerInfo(base: base)
        let rootClientInfo = field("X-MMe-Client-Info")
        let rootUserAgent = field("User-Agent")
        let serverClientInfo = serverInfo.clientInfo.isEmpty ? rootClientInfo : serverInfo.clientInfo
        let serverUserAgent = serverInfo.userAgent.isEmpty ? rootUserAgent : serverInfo.userAgent
        let serverClientTime = field("X-Apple-I-Client-Time")
        let serverTimeZone = field("X-Apple-I-TimeZone")
        let serverLocale = field("X-Apple-Locale")
        HengeLog.log("onboarding", "anisette: server data ready\(serverInfo.clientInfo.isEmpty && serverInfo.userAgent.isEmpty ? " (using server response headers)" : " (using the server's own client info and user agent)")")
        return AnisetteHeaders(machineID: machine,
                               oneTimePassword: otp,
                               routingInfo: routing,
                               deviceUniqueIdentifier: deviceID.isEmpty ? UUID().uuidString.uppercased() : deviceID,
                               localUserID: localUser.isEmpty ? SideSignAuth.defaultLocalUserID : localUser,
                               serialNumber: serial.isEmpty ? SideSignAuth.defaultSerialNumber : serial,
                               serverClientInfo: serverClientInfo,
                               serverUserAgent: serverUserAgent,
                               serverClientTime: serverClientTime,
                               serverTimeZone: serverTimeZone,
                               serverLocale: serverLocale)
    }

    /// Fresh anisette headers from a server for the anisette identity in an imported SideStore
    /// account file. This is SideStore's v3 flow: POST the identifier and ADI blob to
    /// /v3/get_headers. A server that does not know the blob answers with GetHeadersError;
    /// signIn then tries the next server, and then new identities.
    static func fetchImported(server: String, identity: SideConfImport.AnisetteIdentity) async throws -> AnisetteHeaders {
        let base = AnisetteSettings.normalizedURLString(server).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/v3/get_headers") else {
            throw DeveloperServicesError.message("The anisette server address is not valid. Check Settings.")
        }
        guard let uuid = SideConfImport.uuid(for: identity),
              let blob = Data(base64Encoded: identity.adiBlob, options: .ignoreUnknownCharacters),
              !blob.isEmpty else {
            throw DeveloperServicesError.message("The imported SideStore anisette identity is not valid. Import the .sideconf file again.")
        }
        let identifierHex = withUnsafeBytes(of: uuid.uuid) { bytes in
            bytes.map { String(format: "%02x", $0) }.joined()
        }
        let payload: [String: String] = ["identifier": identifierHex, "adi_pb": blob.base64EncodedString()]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        do {
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        } catch {
            throw DeveloperServicesError.message("MacBox could not make the anisette request.")
        }
        let (data, response) = try await fetchSession.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw DeveloperServicesError.message("HTTP \(status) at anisette data for the imported identity.")
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DeveloperServicesError.message("The server did not send JSON anisette data for the imported identity.")
        }
        if let result = root["result"] as? String, result == "GetHeadersError" {
            throw DeveloperServicesError.message("The anisette server did not accept the imported SideStore identity (GetHeadersError).")
        }
        let body = (root["result"] as? [String: Any]) ?? root
        func field(_ key: String) -> String {
            let v = body[key] ?? root[key]
            if let s = v as? String { return s }
            if let n = v as? NSNumber { return n.stringValue }
            return ""
        }
        let machine = field("X-Apple-I-MD-M")
        let otp = field("X-Apple-I-MD")
        guard !machine.isEmpty, !otp.isEmpty else {
            throw DeveloperServicesError.message("The server did not send the needed anisette data for the imported identity.")
        }
        var routing = field("X-Apple-I-MD-RINFO")
        if routing.isEmpty { routing = SideSignAuth.defaultRoutingInfo }
        let deviceID = field("X-Mme-Device-Id")
        let localUser = field("X-Apple-I-MD-LU")
        let serial = field("X-Apple-I-SRL-NO")
        let serverInfo = await fetchServerInfo(base: base)
        let serverClientInfo = serverInfo.clientInfo.isEmpty ? field("X-MMe-Client-Info") : serverInfo.clientInfo
        let serverUserAgent = serverInfo.userAgent.isEmpty ? field("User-Agent") : serverInfo.userAgent
        HengeLog.log("onboarding", "anisette: fresh headers for the imported SideStore identity are ready")
        return AnisetteHeaders(machineID: machine,
                               oneTimePassword: otp,
                               routingInfo: routing,
                               deviceUniqueIdentifier: deviceID.isEmpty ? uuid.uuidString.uppercased() : deviceID,
                               localUserID: localUser.isEmpty ? SideSignAuth.defaultLocalUserID : localUser,
                               serialNumber: serial.isEmpty ? SideSignAuth.defaultSerialNumber : serial,
                               serverClientInfo: serverClientInfo,
                               serverUserAgent: serverUserAgent,
                               serverClientTime: field("X-Apple-I-Client-Time"),
                               serverTimeZone: field("X-Apple-I-TimeZone"),
                               serverLocale: field("X-Apple-Locale"))
    }

    /// Fetch this server's own client info and User-Agent. Failure here is not fatal:
    /// the root answer or the default values are used instead.
    private static func fetchServerInfo(base: String) async -> (clientInfo: String, userAgent: String) {
        let trimmed = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed + "/v3/client_info") else { return ("", "") }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 5
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await fetchSession.data(for: req),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ("", "")
        }
        let body = (root["result"] as? [String: Any]) ?? root
        func value(_ keys: [String]) -> String {
            for key in keys {
                for source in [body, root] {
                    if let s = source[key] as? String, !s.isEmpty { return s }
                }
            }
            return ""
        }
        return (value(["client_info", "clientInfo", "X-MMe-Client-Info", "X-Mme-Client-Info"]),
                value(["user_agent", "userAgent", "User-Agent"]))
    }
}
