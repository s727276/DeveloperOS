import Foundation

/// The pairing file used by the pairing-file install in Build and install. It is stored
/// only in this phone's keychain. Its contents are never shown or logged.
enum VibePairingFileStore {
    private static let account = "vibe-pairing-file"

    /// A usable pairing file is saved, or one is already saved for JIT.
    static var material: VibePairingMaterial? {
        if let saved = VibeKeychain.readData(account: account),
           let parsed = try? VibePairingFileParser.parse(data: saved) {
            return parsed
        }
        if let jit = try? JITPairingFileStore.data(),
           let parsed = try? VibePairingFileParser.parse(data: jit) {
            return parsed
        }
        return nil
    }

    static var isReady: Bool { material != nil }

    static func importFile(from source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let data: Data
        do {
            data = try Data(contentsOf: source)
        } catch {
            throw VibePairingFileError(message: "The pairing file could not be opened. Pick it again from Files and try again.")
        }
        let parsed = try VibePairingFileParser.parse(data: data)
        guard let xml = parsed.content.data(using: .utf8) else {
            throw VibePairingFileError(message: "The pairing file could not be saved. Pick it again and try again.")
        }
        VibeKeychain.saveData(xml, account: account)
    }
}
