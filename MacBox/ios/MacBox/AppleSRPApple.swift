import Foundation
import CryptoKit
import CommonCrypto
import Security

// 2048-bit modular arithmetic for the SRP proofs (moved from DeveloperServices.swift).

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
