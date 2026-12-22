import Compression
import Foundation

/// Reads the bundle id, version and name from an IPA in the shared folder (2.6.0), so
/// Install with pairing file works for any IPA Andrew copies from the Mac desktop, not
/// only for the app's own test build. It reads the zip's central directory and the one
/// Info.plist at Payload/<name>.app/Info.plist; stored or deflated entries are supported
/// (the two methods zips use for a plist). The file stays on this iPhone and is never
/// uploaded or logged.
struct VibeIPAInfo: Equatable {
    let bundleID: String
    let version: String
    let name: String

    struct ReadError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func read(from url: URL) throws -> VibeIPAInfo {
        let size: Int
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let bytes = values.fileSize {
            size = bytes
        } else {
            throw ReadError(message: "The IPA file could not be read.")
        }
        guard size > 22 else { throw ReadError(message: "The IPA file is empty or damaged.") }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw ReadError(message: "The IPA file could not be opened.")
        }
        defer { try? handle.close() }

        // The end-of-central-directory record sits in the last 65,557 bytes (22 + a 65,535 comment).
        let tailSize = min(size, 65_557)
        try handle.seek(toOffset: UInt64(size - tailSize))
        guard let tailData = try handle.read(upToCount: tailSize) else {
            throw ReadError(message: "The IPA file could not be read.")
        }
        let tail = [UInt8](tailData)
        var eocd = -1
        if tail.count >= 22 {
            for i in stride(from: tail.count - 22, through: 0, by: -1) {
                if tail[i] == 0x50 && tail[i + 1] == 0x4b && tail[i + 2] == 0x05 && tail[i + 3] == 0x06 {
                    eocd = i
                    break
                }
            }
        }
        guard eocd >= 0 else {
            throw ReadError(message: "The file is not an IPA (zip) file. Pick an .ipa file.")
        }
        let cdSize = u32(tail, eocd + 12)
        let cdOffset = u32(tail, eocd + 16)
        guard cdSize > 0, cdOffset >= 0, cdSize <= size, cdOffset + cdSize <= size else {
            throw ReadError(message: "The IPA file is damaged. Copy it to the Shared folder again.")
        }
        try handle.seek(toOffset: UInt64(cdOffset))
        guard let cdData = try handle.read(upToCount: cdSize) else {
            throw ReadError(message: "The IPA file could not be read.")
        }
        let cd = [UInt8](cdData)

        var entry: (method: Int, compressed: Int, uncompressed: Int, localOffset: Int)?
        var pos = 0
        while pos + 46 <= cd.count && cd[pos] == 0x50 && cd[pos + 1] == 0x4b && cd[pos + 2] == 0x01 && cd[pos + 3] == 0x02 {
            let method = u16(cd, pos + 10)
            let compressed = u32(cd, pos + 20)
            let uncompressed = u32(cd, pos + 24)
            let nameLen = u16(cd, pos + 28)
            let extraLen = u16(cd, pos + 30)
            let commentLen = u16(cd, pos + 32)
            let localOffset = u32(cd, pos + 42)
            let nameStart = pos + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= cd.count else { break }
            let name = String(decoding: cd[nameStart..<nameEnd], as: UTF8.self)
            let parts = name.split(separator: "/")
            if parts.count == 3, parts[0] == "Payload", parts[1].hasSuffix(".app"), parts[2] == "Info.plist" {
                entry = (method, compressed, uncompressed, localOffset)
                break
            }
            pos = nameEnd + extraLen + commentLen
        }
        guard let entry else {
            throw ReadError(message: "The IPA has no app inside Payload. The file may not be a complete IPA.")
        }
        guard entry.compressed > 0, entry.uncompressed > 0, entry.uncompressed <= 64 << 20,
              entry.localOffset >= 0, entry.localOffset + 30 <= size else {
            throw ReadError(message: "The IPA Info.plist could not be read. The file may be damaged.")
        }
        try handle.seek(toOffset: UInt64(entry.localOffset))
        guard let localData = try handle.read(upToCount: 30) else {
            throw ReadError(message: "The IPA file could not be read.")
        }
        let local = [UInt8](localData)
        guard local.count == 30, local[0] == 0x50 && local[1] == 0x4b && local[2] == 0x03 && local[3] == 0x04 else {
            throw ReadError(message: "The IPA file is damaged. Copy it to the Shared folder again.")
        }
        let dataStart = entry.localOffset + 30 + u16(local, 26) + u16(local, 28)
        guard dataStart >= 0, dataStart + entry.compressed <= size else {
            throw ReadError(message: "The IPA file is damaged. Copy it to the Shared folder again.")
        }
        try handle.seek(toOffset: UInt64(dataStart))
        guard let packed = try handle.read(upToCount: entry.compressed), packed.count == entry.compressed else {
            throw ReadError(message: "The IPA file could not be read.")
        }

        let plistData: Data
        switch entry.method {
        case 0:
            plistData = packed
        case 8:
            guard let inflated = inflate(packed, expected: entry.uncompressed) else {
                throw ReadError(message: "The IPA Info.plist could not be unpacked. The file may be damaged.")
            }
            plistData = inflated
        default:
            throw ReadError(message: "The IPA uses a compression type this app cannot read.")
        }
        guard let raw = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let plist = raw as? [String: Any] else {
            throw ReadError(message: "The app Info.plist in the IPA could not be read.")
        }
        let bundleID = (plist["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !bundleID.isEmpty else {
            throw ReadError(message: "The IPA has no bundle identifier in its Info.plist.")
        }
        let shortVersion = (plist["CFBundleShortVersionString"] as? String) ?? ""
        let buildVersion = (plist["CFBundleVersion"] as? String) ?? ""
        let version = !shortVersion.isEmpty ? shortVersion : (!buildVersion.isEmpty ? buildVersion : "1.0")
        let display = (plist["CFBundleDisplayName"] as? String) ?? (plist["CFBundleName"] as? String) ?? ""
        let name = display.isEmpty ? "The app" : display
        return VibeIPAInfo(bundleID: bundleID, version: version, name: name)
    }

    private static func u16(_ bytes: [UInt8], _ index: Int) -> Int {
        Int(bytes[index]) | Int(bytes[index + 1]) << 8
    }

    private static func u32(_ bytes: [UInt8], _ index: Int) -> Int {
        Int(bytes[index]) | Int(bytes[index + 1]) << 8 | Int(bytes[index + 2]) << 16 | Int(bytes[index + 3]) << 24
    }

    /// Raw DEFLATE (zip method 8) through Apple's Compression framework.
    private static func inflate(_ packed: Data, expected: Int) -> Data? {
        guard expected > 0, expected <= 64 << 20 else { return nil }
        var out = [UInt8](repeating: 0, count: expected)
        let written = packed.withUnsafeBytes { source -> Int in
            guard let base = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(&out, out.count, base, packed.count, nil, COMPRESSION_ZLIB)
        }
        guard written > 0 else { return nil }
        return Data(out.prefix(min(written, out.count)))
    }
}
