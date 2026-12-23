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

// MARK: - 2048-bit modular arithmetic (SRP, RFC 5054, SHA-256)

private struct Mod2048 {
    static let n = 64
    let m: [UInt32]
    let m0inv: UInt32
    let r2: [UInt32]

    init(modulusHex: String) {
        let mv = Mod2048.limbs(fromHex: modulusHex)
        m = mv
        let first = mv.first ?? 0
        var inv: UInt32 = 1
        for _ in 0..<5 { inv = inv &* (2 &- first &* inv) }
        m0inv = 0 &- inv
        var r = [UInt32](repeating: 0, count: Mod2048.n)
        r[0] = 1
        for _ in 0..<(2 * Mod2048.n * 32) { r = Mod2048.doubleMod(r, m) }
        r2 = r
    }

    static func limbs(fromHex hex: String) -> [UInt32] {
        var s = hex.filter { !$0.isWhitespace }
        if s.isEmpty { return [UInt32](repeating: 0, count: n) }
        if s.count % 8 != 0 { s = String(repeating: "0", count: 8 - s.count % 8) + s }
        if s.count > n * 8 { s = String(s.suffix(n * 8)) }
        var out = [UInt32](repeating: 0, count: n)
        var i = s.startIndex
        var k = 0
        while i < s.endIndex, k < n {
            guard let j = s.index(i, offsetBy: 8, limitedBy: s.endIndex), j > i else { break }
            out[k] = UInt32(s[i..<j], radix: 16) ?? 0
            i = j
            k += 1
        }
        return Array(out.reversed())
    }

    static func limbs(from bytes: Data) -> [UInt32] {
        var b = [UInt8](bytes)
        if b.count > n * 4 { b = Array(b.suffix(n * 4)) }
        var out = [UInt32](repeating: 0, count: n)
        var idx = b.count - 1
        var k = 0
        while idx >= 0, k < n {
            var v: UInt32 = 0
            for shift in 0..<4 {
                v |= UInt32(b[idx]) << (8 * shift)
                idx -= 1
                if idx < 0 { break }
            }
            out[k] = v
            k += 1
        }
        return out
    }

    static func bytes(_ a: [UInt32]) -> Data {
        var out = Data(count: n * 4)
        for k in 0..<n {
            let idx = n - 1 - k
            let v = idx >= 0 && idx < a.count ? a[idx] : 0
            out[k * 4] = UInt8(v >> 24)
            out[k * 4 + 1] = UInt8((v >> 16) & 0xff)
            out[k * 4 + 2] = UInt8((v >> 8) & 0xff)
            out[k * 4 + 3] = UInt8(v & 0xff)
        }
        return out
    }

    static func isZero(_ a: [UInt32]) -> Bool { a.allSatisfy { $0 == 0 } }

    static func cmp(_ a: [UInt32], _ b: [UInt32]) -> Int {
        for i in stride(from: n - 1, through: 0, by: -1) where a[i] != b[i] {
            return a[i] < b[i] ? -1 : 1
        }
        return 0
    }

    static func subInPlace(_ a: inout [UInt32], _ b: [UInt32]) {
        var borrow: Int64 = 0
        for i in 0..<n {
            let v = Int64(a[i]) - Int64(b[i]) - borrow
            a[i] = UInt32(truncatingIfNeeded: v)
            borrow = v < 0 ? 1 : 0
        }
    }

    static func doubleMod(_ a: [UInt32], _ m: [UInt32]) -> [UInt32] {
        var r = a
        var carry: UInt32 = 0
        for i in 0..<n {
            let next = r[i] >> 31
            r[i] = (r[i] << 1) | carry
            carry = next
        }
        if carry != 0 || cmp(r, m) >= 0 { subInPlace(&r, m) }
        return r
    }

    static func addMod(_ a: [UInt32], _ b: [UInt32], _ m: [UInt32]) -> [UInt32] {
        var r = a
        var carry: UInt64 = 0
        for i in 0..<n {
            let v = UInt64(r[i]) + UInt64(b[i]) + carry
            r[i] = UInt32(truncatingIfNeeded: v)
            carry = v >> 32
        }
        if carry != 0 || cmp(r, m) >= 0 { subInPlace(&r, m) }
        return r
    }

    /// a * b * R^-1 mod m (CIOS Montgomery multiplication).
    func montMul(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        let n = Mod2048.n
        var t = [UInt32](repeating: 0, count: n + 2)
        for i in 0..<n {
            var carry: UInt64 = 0
            for j in 0..<n {
                let uv = UInt64(t[j]) + UInt64(a[i]) * UInt64(b[j]) + carry
                t[j] = UInt32(truncatingIfNeeded: uv)
                carry = uv >> 32
            }
            var uv = UInt64(t[n]) + carry
            t[n] = UInt32(truncatingIfNeeded: uv)
            t[n + 1] = UInt32(truncatingIfNeeded: uv >> 32)
            let u = t[0] &* m0inv
            carry = 0
            for j in 0..<n {
                let uv2 = UInt64(t[j]) + UInt64(u) * UInt64(m[j]) + carry
                t[j] = UInt32(truncatingIfNeeded: uv2)
                carry = uv2 >> 32
            }
            uv = UInt64(t[n]) + carry
            t[n] = UInt32(truncatingIfNeeded: uv)
            t[n + 1] = t[n + 1] &+ UInt32(truncatingIfNeeded: uv >> 32)
            for j in 0..<(n + 1) { t[j] = t[j + 1] }
            t[n + 1] = 0
        }
        var r = Array(t[0..<n])
        if t[n] != 0 || Mod2048.cmp(r, m) >= 0 { Mod2048.subInPlace(&r, m) }
        return r
    }

    func toMont(_ a: [UInt32]) -> [UInt32] { montMul(a, r2) }
    func fromMont(_ a: [UInt32]) -> [UInt32] {
        var one = [UInt32](repeating: 0, count: Mod2048.n)
        one[0] = 1
        return montMul(a, one)
    }

    func pow(_ base: [UInt32], _ exp: [UInt32]) -> [UInt32] {
        var one = [UInt32](repeating: 0, count: Mod2048.n)
        one[0] = 1
        var result = toMont(one)
        let b = toMont(base)
        for bit in stride(from: Mod2048.n * 32 - 1, through: 0, by: -1) {
            result = montMul(result, result)
            let limb = bit / 32
            let e: UInt32 = limb >= 0 && limb < exp.count ? exp[limb] : 0
            if (e >> UInt32(bit % 32)) & 1 == 1 { result = montMul(result, b) }
        }
        return fromMont(result)
    }
}

private enum AppleSRP {
    static let modulusHex = "AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050A37329CBB4A099ED8193E0757767A13DD52312AB4B03310DCD7F48A9DA04FD50E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B855F97993EC975EEAA80D740ADBF4FF747359D041D5C33EA71D281E446B14773BCA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748544523B524B0D57D5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB694B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73"
    static let mod = Mod2048(modulusHex: modulusHex)

    static func sha(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
    static func sha(_ string: String) -> Data { sha(Data(string.utf8)) }
    static func xor(_ a: Data, _ b: Data) -> Data { Data(zip(a, b).map { $0 ^ $1 }) }
    static func pad(_ data: Data) -> Data {
        if data.count >= 256 { return data }
        return Data(count: 256 - data.count) + data
    }
    static func randomExponent() -> [UInt32] {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        bytes[0] |= 0x80
        var limbs = Mod2048.limbs(from: Data(bytes))
        for i in 8..<Mod2048.n { limbs[i] = 0 }
        return limbs
    }
    static func pbkdf2(_ password: String, salt: Data, iterations: Int, length: Int = 32) -> Data {
        guard !password.isEmpty, !salt.isEmpty, iterations > 0, length > 0 else { return Data() }
        var out = [UInt8](repeating: 0, count: length)
        let pw = Array(password.utf8).map { Int8(bitPattern: $0) }
        let s = [UInt8](salt)
        guard !pw.isEmpty, !s.isEmpty else { return Data() }
        let status = s.withUnsafeBufferPointer { sp in
            pw.withUnsafeBufferPointer { pp in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pp.baseAddress, pw.count,
                                     sp.baseAddress, s.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                     UInt32(iterations), &out, length)
            }
        }
        return status == kCCSuccess ? Data(out) : Data()
    }

    /// First GrandSlam request: A = g^a mod N, the challenge it asks for.
    static func start() throws -> (a: [UInt32], A: Data, challenge: String) {
        let a = randomExponent()
        var g = [UInt32](repeating: 0, count: Mod2048.n)
        g[0] = 2
        let A = mod.pow(g, a)
        var random = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, random.count, &random)
        let challenge = Data(random).base64EncodedString()
        return (a, Mod2048.bytes(A), challenge)
    }

    /// Second GrandSlam request: M1 from the server's salt s, iterations i and B.
    static func complete(appleID: String, password: String, a: [UInt32], A: Data, salt: Data, iterations: Int, B: Data, scheme: String) throws -> (M1: Data, K: Data) {
        guard !password.isEmpty, !salt.isEmpty, !B.isEmpty else {
            throw DeveloperServicesError.message("Apple sent an answer MacBox could not read. Try again.")
        }
        guard iterations > 0, iterations <= 5_000_000 else {
            throw DeveloperServicesError.message("Apple sent an unsupported sign-in round count (\(iterations)).")
        }
        let nBytes = Data(modulusHex.hexToBytes())
        var g = [UInt32](repeating: 0, count: Mod2048.n)
        g[0] = 2
        let gBytes = Mod2048.bytes(g)
        let k = Mod2048.limbs(from: sha(nBytes + pad(gBytes)))
        let BLimbs = Mod2048.limbs(from: B)
        let pbk = pbkdf2(password, salt: salt, iterations: iterations)
        guard !pbk.isEmpty else {
            throw DeveloperServicesError.message("MacBox could not make the sign-in key on this iPhone. Try again.")
        }
        var passwordKey = pbk
        if scheme.lowercased().contains("s2k_fo") {
            passwordKey = Data(pbk.map { String(format: "%02x", $0) }.joined().utf8)
        }
        let inner = sha(Data(appleID.utf8) + Data(":".utf8) + passwordKey)
        let x = Mod2048.limbs(from: sha(salt + inner))
        let u = Mod2048.limbs(from: sha(pad(A) + pad(B)))
        let v = mod.pow(g, x)
        let kvPlain = mod.fromMont(mod.montMul(mod.toMont(k), mod.toMont(v)))
        var base = BLimbs
        if Mod2048.cmp(base, kvPlain) < 0 {
            // base + N - kv
            var tmp = Mod2048.addMod(base, mod.m, mod.m)
            Mod2048.subInPlace(&tmp, kvPlain)
            base = tmp
        } else {
            Mod2048.subInPlace(&base, kvPlain)
        }
        let ux = mod.fromMont(mod.montMul(mod.toMont(u), mod.toMont(x)))
        let exp = Mod2048.addMod(a, ux, mod.m)
        let S = mod.pow(base, exp)
        let SBytes = Mod2048.bytes(S)
        let K = sha(SBytes)
        let hn = sha(nBytes)
        let hg = sha(gBytes)
        let hI = sha(Data(appleID.utf8))
        let M1 = sha(xor(hn, hg) + hI + salt + pad(A) + pad(B) + K)
        return (M1, K)
    }
}

private extension String {
    func hexToBytes() -> [UInt8] {
        var out: [UInt8] = []
        var i = startIndex
        while i < endIndex {
            let j = index(i, offsetBy: 2, limitedBy: endIndex) ?? endIndex
            if let b = UInt8(self[i..<j], radix: 16) { out.append(b) }
            i = j
        }
        return out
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
}

/// A sign-in that is waiting for the two-factor code (SideSign flow).
struct PendingTwoFactor {
    let appleID: String
    let password: String
    let dsid: String
    let idmsToken: String
    let anisette: AnisetteHeaders
    let server: String
    let importedIdentity: Bool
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
    private static func intValue(_ v: Any?) -> Int? {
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

    private static func makeURL(_ string: String) throws -> URL {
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
    }

    /// First step: Apple ID and password. Uses the SideSign flow (SideSignAuth.swift).
    static func signIn(appleID: String, password: String) async throws -> SignInResult {
        try await SideSignAuth.signIn(appleID: appleID, password: password)
    }

    /// Second step: validate the six-digit code and get the session tokens (SideSign flow).
    static func submitCode(_ code: String, pending: PendingTwoFactor) async throws -> DeveloperSession {
        try await SideSignAuth.submitCode(code, pending: pending)
    }


    private static func stringField(_ v: Any?) -> String? {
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

    private static func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
    private static func errorText(_ body: [String: Any], _ status: Int) -> String {
        if let errors = body["errors"] as? [[String: Any]], let first = errors.first {
            if let detail = first["detail"] as? String, !detail.isEmpty { return detail }
            if let title = first["title"] as? String, !title.isEmpty { return title }
        }
        if let e = body["error"] as? String { return e }
        if let e = body["userString"] as? String { return e }
        return "Apple answered HTTP \(status)."
    }

    // MARK: Teams

    static func teams(_ session: DeveloperSession) async throws -> [DevTeam] {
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
        guard (200..<300).contains(status) else { throw DeveloperServicesError.message("Apple answered HTTP \(status) for the team list.") }
        let root = plistObject(data)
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
        if let code = intValue(result["resultCode"]), code != 0 {
            let message = (result["userString"] as? String) ?? (result["errorString"] as? String) ?? "Apple answered result code \(code)."
            throw DeveloperServicesError.message("Apple did not give a new provisioning profile for \(appID.identifier): \(message)")
        }
        guard (200..<300).contains(status) else {
            let message = (result["userString"] as? String) ?? (result["errorString"] as? String) ?? "Apple answered HTTP \(status)."
            throw DeveloperServicesError.message("Apple did not give a new provisioning profile for \(appID.identifier): \(message)")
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
