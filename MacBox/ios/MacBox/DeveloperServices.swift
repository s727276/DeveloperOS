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
    /// rejects the "macOS;" OS label since 2026-11-20, so rewrite it to "Mac OS X;".
    var clientInfo: String {
        let raw = serverClientInfo.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = raw.isEmpty ? DeveloperServices.gsaClientInfo : raw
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
            "X-Apple-I-Client-Time": clientTime,
            "X-Apple-I-TimeZone": timeZone,
            "X-Apple-Locale": locale,
            "X-Apple-I-Locale": locale,
            "X-Apple-I-SRL-NO": serialNumber,
        ]
    }
}

enum RemoteAnisette {
    /// Gets anisette headers from an anisette server (the same kind SideStore and AltStore use).
    /// AuthKit on this iPhone is not called: its XPC object release crashed the sign-in.
    static func fetch(server: String) async throws -> AnisetteHeaders {
        let base = AnisetteSettings.normalizedURLString(server)
        guard let url = URL(string: base) else {
            throw DeveloperServicesError.message("The anisette server address is not valid. Check Settings.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw DeveloperServicesError.message("The anisette server answered HTTP \(status).")
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DeveloperServicesError.message("The anisette server sent an answer MacBox could not read.")
        }
        if let result = root["result"] as? String, result == "GetHeadersError" {
            let why = (root["message"] as? String) ?? "the server refused the request"
            throw DeveloperServicesError.message("The anisette server refused the request: \(why).")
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
            throw DeveloperServicesError.message("The anisette server did not send the needed data.")
        }
        var routing = field("X-Apple-I-MD-RINFO")
        if let dot = routing.firstIndex(of: ".") { routing = String(routing[..<dot]) }
        if routing.isEmpty { routing = "0" }
        let deviceID = field("X-Mme-Device-Id")
        let localUser = field("X-Apple-I-MD-LU")
        let serial = field("X-Apple-I-SRL-NO")
        let serverClientInfo = field("X-MMe-Client-Info")
        let serverClientTime = field("X-Apple-I-Client-Time")
        let serverTimeZone = field("X-Apple-I-TimeZone")
        let serverLocale = field("X-Apple-Locale")
        let rewritten = serverClientInfo.contains("macOS;")
        HengeLog.log("onboarding", "anisette: server data ready\(serverClientInfo.isEmpty ? " (default client info)" : rewritten ? " (client info fixed)" : "")")
        return AnisetteHeaders(machineID: machine,
                               oneTimePassword: otp,
                               routingInfo: routing,
                               deviceUniqueIdentifier: deviceID.isEmpty ? UUID().uuidString : deviceID,
                               localUserID: localUser.isEmpty ? UUID().uuidString : localUser,
                               serialNumber: serial.isEmpty ? "0" : serial,
                               serverClientInfo: serverClientInfo,
                               serverClientTime: serverClientTime,
                               serverTimeZone: serverTimeZone,
                               serverLocale: serverLocale)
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

/// A sign-in that is waiting for the two-factor code.
struct PendingTwoFactor {
    let appleID: String
    let dsid: String
    let challenge: String
    let identityToken: String
    let anisette: AnisetteHeaders
    let suid: String?
}

// MARK: - GrandSlam and developer services

enum DeveloperServices {
    static let servicesBase = "https://developerservices2.apple.com/services/v1"
    static let gsaBase = "https://gsa.apple.com"
    /// The Mac identity Apple's GrandSlam edge accepts (SideSign / SideStore #1745).
    static let gsaClientInfo = "<MacBookPro16,1> <Mac OS X;10.15.7;19H2> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    static let gsaUserAgent = "AuthKit/1 (Macintosh; OS X 26.6) (com.apple.dt.Xcode/26.0)"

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

    /// First step: Apple ID and password. Returns a session, or a pending two-factor request with the code prompt.
    static func signIn(appleID: String, password: String) async throws -> SignInResult {
        guard !appleID.isEmpty, !password.isEmpty else {
            throw DeveloperServicesError.message("Type your Apple ID and password first.")
        }
        log("sign in: start")
        /* On-device AuthKit anisette is off: its XPC object release crashed. Use the anisette server. */
        let configured = AnisetteSettings.server
        log("sign in: anisette method server, prefer on-device \(AnisetteSettings.preferOnDevice ? "yes" : "no")")
        let anisette: AnisetteHeaders
        do {
            anisette = try await RemoteAnisette.fetch(server: configured)
        } catch {
            log("sign in: anisette server failed: \(error.localizedDescription)")
            if AnisetteSettings.normalizedURLString(configured) != AnisetteSettings.defaultServer {
                log("sign in: anisette method server fallback (default)")
                anisette = try await RemoteAnisette.fetch(server: AnisetteSettings.defaultServer)
            } else {
                throw DeveloperServicesError.message("Could not get anisette data: \(error.localizedDescription) Check the anisette server in Settings, or tap Skip for now.")
            }
        }
        log("sign in: SRP start")
        let start = try AppleSRP.start()
        log("sign in: GsService2 init request")
        var req = URLRequest(url: try makeURL(gsaBase + "/grandslam/GsService2"))
        req.timeoutInterval = 30
        req.httpMethod = "POST"
        req.httpBody = try plistData(gsaInit(appleID: appleID, A: start.A, challenge: start.challenge, anisette: anisette))
        for (k, v) in gsaHeaders(anisette) { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await URLSession.shared.data(for: req)
        let http = (response as? HTTPURLResponse)?.statusCode ?? 0
        let root = plistObject(data)
        let body = bodyDict(root)
        let ec = statusCode(root, body)
        log("sign in init: HTTP \(http), ec \(ec.map(String.init) ?? "none"), keys \(body.keys.sorted())")
        if let ec, ec != 0 {
            throw DeveloperServicesError.message(signInError(ec, root, body))
        }
        guard !root.isEmpty else {
            throw DeveloperServicesError.message("Apple answered with an error (HTTP \(http)).")
        }
        // The salt and B can be Data, or base64 strings in some responses.
        let salt = dataField(body["s"])
        let B = dataField(body["B"])
        let iterations = intValue(body["i"]) ?? 0
        let scheme = (body["sp"] as? String) ?? (body["protocol"] as? String) ?? (body["ps"] as? String) ?? "s2k"
        guard let salt, let B, !salt.isEmpty, !B.isEmpty, iterations > 0 else {
            throw DeveloperServicesError.message("Apple answered with an error (HTTP \(http)).")
        }
        guard iterations <= 5_000_000 else {
            throw DeveloperServicesError.message("Apple sent an unsupported sign-in round count (\(iterations)).")
        }
        log("sign in: SRP complete")
        let done = try AppleSRP.complete(appleID: appleID, password: password, a: start.a, A: start.A,
                                         salt: salt, iterations: iterations, B: B, scheme: scheme)
        log("sign in: GsService2 complete request")
        let challenge = (body["c"] as? String) ?? start.challenge
        var finish = URLRequest(url: try makeURL(gsaBase + "/grandslam/GsService2"))
        finish.timeoutInterval = 30
        finish.httpMethod = "POST"
        finish.httpBody = try plistData(gsaComplete(appleID: appleID, challenge: challenge, M1: done.M1, anisette: anisette))
        for (k, v) in gsaHeaders(anisette) { finish.setValue(v, forHTTPHeaderField: k) }
        let (data2, response2) = try await URLSession.shared.data(for: finish)
        let http2 = (response2 as? HTTPURLResponse)?.statusCode ?? 0
        let root2 = plistObject(data2)
        let body2 = bodyDict(root2)
        let ec2 = statusCode(root2, body2)
        log("sign in complete: HTTP \(http2), ec \(ec2.map(String.init) ?? "none"), keys \(body2.keys.sorted())")
        if let gsid = body2["gsid"] as? String, let adsid = stringField(body2["adsid"]) ?? stringField(body2["dsid"]) {
            log("sign in: signed in, DSID present")
            return SignInResult(session: DeveloperSession(appleID: appleID, dsid: adsid, gsToken: gsid, anisette: anisette), pending: nil, message: nil)
        }
        // Two-factor: Apple has pushed a code to the trusted devices. Ask for it.
        let adsid = stringField(body2["adsid"]) ?? stringField(body2["dsid"]) ?? ""
        let idms = stringField(body2["t"]) ?? stringField(body2["idms"]) ?? stringField(body2["idmsToken"]) ?? ""
        let token = Data("\(adsid):\(idms)".utf8).base64EncodedString()
        if let ec2, ec2 != 0 && ec2 != -21669 && ec2 != -20101 && ec2 != -22411 {
            throw DeveloperServicesError.message(signInError(ec2, root2, body2))
        }
        var push = URLRequest(url: try makeURL(gsaBase + "/auth/verify/trusteddevice"))
        push.timeoutInterval = 30
        push.httpMethod = "GET"
        for (k, v) in gsaHeaders(anisette, extra: ["X-Apple-Identity-Token": token]) { push.setValue(v, forHTTPHeaderField: k) }
        _ = try? await URLSession.shared.data(for: push)
        log("sign in: two-factor code requested on the trusted devices")
        let pending = PendingTwoFactor(appleID: appleID, dsid: adsid, challenge: challenge, identityToken: token,
                                       anisette: anisette, suid: stringField(body2["suid"]))
        return SignInResult(session: nil, pending: pending, message: "Apple sent a six-digit code to your trusted devices. Type it below.")
    }

    /// Second step: validate the six-digit code and get the session tokens.
    static func submitCode(_ code: String, pending: PendingTwoFactor) async throws -> DeveloperSession {
        let clean = code.filter { $0.isNumber }
        guard clean.count == 6 else { throw DeveloperServicesError.message("The code has six digits. Type them all.") }
        log("two-factor validate: request")
        var req = URLRequest(url: try makeURL(gsaBase + "/grandslam/GsService2/validate"))
        req.timeoutInterval = 30
        req.httpMethod = "POST"
        let body: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": ["c": pending.challenge, "u": pending.appleID, "o": "complete"],
        ]
        req.httpBody = try plistData(body)
        var headers = gsaHeaders(pending.anisette, extra: ["security-code": clean, "X-Apple-Identity-Token": pending.identityToken])
        headers["Content-Type"] = "text/x-xml-plist"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await URLSession.shared.data(for: req)
        let http = (response as? HTTPURLResponse)?.statusCode ?? 0
        let root = plistObject(data)
        let resp = bodyDict(root)
        let ec = statusCode(root, resp)
        log("two-factor validate: HTTP \(http), ec \(ec.map(String.init) ?? "none"), keys \(resp.keys.sorted())")
        if ec == -21669 { throw DeveloperServicesError.message("That code was not right. Try again.") }
        if let gsid = resp["gsid"] as? String, let adsid = stringField(resp["adsid"]) ?? stringField(resp["dsid"]) {
            return DeveloperSession(appleID: pending.appleID, dsid: adsid, gsToken: gsid, anisette: pending.anisette)
        }
        throw DeveloperServicesError.message(signInError(ec ?? http, root, resp))
    }

    private static func signInError(_ ec: Int, _ root: [String: Any], _ body: [String: Any]) -> String {
        let map: [Int: String] = [
            -22411: "Apple needs the two-factor code again.",
            -21669: "That code was not right. Try again.",
            -20101: "Apple did not accept the Apple ID or password. Check them and try again.",
            -20970: "Apple did not accept the Apple ID or password. Check them and try again.",
            -22406: "Apple did not accept the Apple ID or password. Check them and try again.",
            -20301: "That Apple ID or password is not right.",
            -20209: "Apple locked this Apple ID. Unlock it at iforgot.apple.com and try again.",
            -20751: "Apple locked this Apple ID. Unlock it at iforgot.apple.com and try again.",
            -20234: "Apple says this Apple ID cannot sign in here.",
            -80043: "Apple refused the anisette server's data. Try another anisette server in Settings.",
            -80045: "Apple refused the anisette data. The server identity does not match. Try another anisette server in Settings.",
            -80046: "Apple refused the anisette data. Try another anisette server in Settings.",
            -22410: "Apple refused the anisette data. The server identity does not match. Try another anisette server in Settings.",
            -22421: "Apple refused the anisette identity. Try again in a minute, or choose another anisette server in Settings.",
            -23782: "Apple asks for a newer Mac identity. Try again or choose another anisette server in Settings.",
            -20102: "Apple asked for more account information.",
            -22412: "The two-factor code is no longer valid. Try again.",
        ]
        let em = statusMessage(root, body).trimmingCharacters(in: .whitespacesAndNewlines)
        if let plain = map[ec] { return plain }
        if !em.isEmpty { return "Apple did not sign in (code \(ec)): \(em)" }
        return "Apple did not sign in (code \(ec)). Wait a moment and try again."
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
            var caps: [String: Bool] = [:]
            for inc in body["included"] as? [[String: Any]] ?? [] {
                guard (inc["type"] as? String) == "bundleIdCapabilities", let id = stringField(inc["id"]) else { continue }
                let attrs = inc["attributes"] as? [String: Any] ?? [:]
                let rel = (inc["relationships"] as? [String: Any])?["capability"] as? [String: Any]
                let capId = ((rel?["data"] as? [String: Any])?["id"] as? String) ?? (attrs["capability"] as? String) ?? ""
                let enabled: Bool
                if let b = attrs["enabled"] as? Bool { enabled = b }
                else if let s = attrs["enabled"] as? String { enabled = (s as NSString).boolValue }
                else { enabled = true }
                caps[id] = enabled && capId.uppercased() == "INCREASED_MEMORY_LIMIT"
            }
            for item in body["data"] as? [[String: Any]] ?? [] {
                let id = stringField(item["id"]) ?? ""
                let attrs = item["attributes"] as? [String: Any] ?? [:]
                let identifier = (attrs["identifier"] as? String) ?? ""
                let name = (attrs["name"] as? String) ?? identifier
                let rel = (item["relationships"] as? [String: Any])?["bundleIdCapabilities"] as? [String: Any]
                let capList = rel?["data"] as? [[String: Any]] ?? []
                var has = false
                for c in capList where c["type"] == nil || (c["type"] as? String) == "bundleIdCapabilities" {
                    if let cid = stringField(c["id"]), let b = caps[cid], b { has = true }
                    if let cid = stringField(c["id"]), caps[cid] == nil, capList.count == 1, caps.isEmpty {
                        // Without an included entry, only a capability named in the relationship counts.
                        _ = cid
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

    /// PATCH v1/bundleIds/<record> with the bundleIdCapabilities relationship, the same request Get More RAM sends.
    static func enableIncreasedMemory(_ appID: DevAppID, team: DevTeam, session: DeveloperSession) async throws {
        guard !appID.identifier.uppercased().hasSuffix(".JITHELPER") else { return }
        let url = try makeURL(servicesBase + "/bundleIds/" + appID.id)
        let capability: [String: Any] = [
            "type": "bundleIdCapabilities",
            "attributes": ["enabled": true, "settings": []],
            "relationships": ["capability": ["data": ["type": "capabilities", "id": "INCREASED_MEMORY_LIMIT"]]],
        ]
        let payload: [String: Any] = [
            "data": [
                "type": "bundleIds",
                "id": appID.id,
                "attributes": [
                    "identifier": appID.identifier,
                    "teamId": team.id,
                    "seedId": team.id,
                    "bundleType": "bundle",
                    "name": appID.name,
                    "hasExclusiveManagedCapabilities": false,
                ],
                "relationships": ["bundleIdCapabilities": ["data": [capability]]],
            ],
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        var h = servicesHeaders(session, team: team)
        h["Accept"] = "application/json, text/plain, */*"
        h["X-Apple-I-Locale"] = session.anisette.locale
        for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let body = json(data)
        guard (200..<300).contains(status), body["data"] is [String: Any] else {
            log("enable capability failed: HTTP \(status)")
            throw DeveloperServicesError.message("Apple did not enable the capability for \(appID.identifier): \(errorText(body, status))")
        }
        log("enable capability: done for \(appID.identifier)")
    }
}
