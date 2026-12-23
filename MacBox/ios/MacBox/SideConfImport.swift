import Foundation
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers
import SideSign

/// Reads a SideStore account export (.sideconf). The file holds the Apple ID, an optional
/// Apple ID password, the signing certificate and key (PKCS#12), and the anisette identity
/// (identifier and ADI blob). It has no team ID, session token, provisioning profile or
/// anisette server. All secrets go to this app's keychain and are never written to a log.
enum SideConfImport {
    struct AnisetteIdentity: Codable {
        let identifier: String
        let adiBlob: String
    }

    struct Summary {
        let email: String
        let hasApplePassword: Bool
        let hasCertificate: Bool
        let hasAnisette: Bool
        let message: String
    }

    enum Failure: LocalizedError {
        case needsPassword
        case message(String)
        var errorDescription: String? {
            switch self {
            case .needsPassword:
                return "Type the password you used to export the SideStore account file."
            case .message(let text):
                return text
            }
        }
    }

    private static let anisetteAccount = "sideconf.anisette"
    private static let emailAccount = "sideconf.appleid"
    private static let passwordAccount = "sideconf.applepassword"
    static let signingIdentityAccount = "sideconf.signing.identity"

    private struct StoredSigningIdentity: Codable {
        let p12: Data
        let serial: String
    }

    private struct SideStoreAccount: Decodable {
        let version: String?
        let email: String
        let password: String?
        let certificateData: Data?
        let certType: String?
        let certificatePassword: String?
        let anisetteIdentifier: String?
        let anisetteAdiBlob: String?
        // Older export keys.
        let cert: Data?
        let certpass: String?
        let local_user: String?
        let adiPB: String?

        var p12: Data? { certificateData ?? cert }

        var p12Password: String? {
            if let value = certificatePassword, !value.isEmpty { return value }
            if let value = certpass, !value.isEmpty { return value }
            return nil
        }

        var identifier: String {
            (anisetteIdentifier ?? local_user ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var adiBlob: String {
            (anisetteAdiBlob ?? adiPB ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    // MARK: Import

    static func importFile(url: URL, password: String) throws -> Summary {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw Failure.message("MacBox could not read that file.")
        }
        let account = try decode(data, password: password)
        let email = account.email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty else {
            throw Failure.message("The SideStore account file has no Apple ID.")
        }
        guard let identifier = normalizedIdentifier(account.identifier), !account.adiBlob.isEmpty else {
            throw Failure.message("The SideStore account file has no complete anisette identity.")
        }

        // Read the certificate before anything is saved, so a bad file leaves old data in place.
        var stored: StoredSigningIdentity?
        if let p12 = account.p12, !p12.isEmpty {
            do {
                let keyStore = try SideSign.KeyStore(p12Data: p12, password: account.p12Password ?? "")
                let exported = try keyStore.exportP12()
                stored = StoredSigningIdentity(p12: exported, serial: keyStore.certificate.serialNumber)
            } catch {
                throw Failure.message("The SideStore certificate in the file could not be read.")
            }
        }

        let hasPassword = !(account.password ?? "").isEmpty
        let identity = AnisetteIdentity(identifier: identifier, adiBlob: account.adiBlob)
        guard let identityData = try? JSONEncoder().encode(identity) else {
            throw Failure.message("MacBox could not save the SideStore anisette identity.")
        }

        VibeKeychain.save(email, account: emailAccount)
        VibeKeychain.save(hasPassword ? (account.password ?? "") : "", account: passwordAccount)
        VibeKeychain.saveData(identityData, account: anisetteAccount)
        if let stored, let signingData = try? JSONEncoder().encode(stored) {
            VibeKeychain.saveData(signingData, account: signingIdentityAccount)
        }

        let hasCert = stored != nil
        HengeLog.log("onboarding", "sideconf: imported (password \(hasPassword ? "yes" : "no"), certificate \(hasCert ? "yes" : "no"), anisette yes)")
        var parts = ["SideStore account imported for \(email)."]
        if hasPassword {
            parts.append("The Apple ID password is saved in the keychain.")
        } else {
            parts.append("The file has no Apple ID password. Type it to sign in.")
        }
        if hasCert {
            parts.append("The certificate is saved in the keychain for MacBox reinstall.")
        } else {
            parts.append("The file has no certificate. MacBox will use or make one at reinstall.")
        }
        parts.append("The file has no team ID, session token or provisioning profile. Sign in still gets those from Apple.")
        return Summary(email: email, hasApplePassword: hasPassword, hasCertificate: hasCert,
                       hasAnisette: true, message: parts.joined(separator: " "))
    }

    private static func decode(_ data: Data, password: String) throws -> SideStoreAccount {
        if let account = try? JSONDecoder().decode(SideStoreAccount.self, from: data) {
            return account
        }
        guard !password.isEmpty else { throw Failure.needsPassword }
        guard data.count > 16 + 28 else {
            throw Failure.message("The SideStore account file is damaged.")
        }
        let salt = Data(data.prefix(16))
        let combined = Data(data.dropFirst(16))
        guard let keyData = SideSignCrypto.pbkdf2SHA256(password: Data(password.utf8), salt: salt,
                                                       rounds: 10000, outputLength: 32) else {
            throw Failure.message("MacBox could not decode the SideStore account file.")
        }
        let sealed: AES.GCM.SealedBox
        do {
            sealed = try AES.GCM.SealedBox(combined: combined)
        } catch {
            throw Failure.message("The SideStore account file is damaged.")
        }
        guard let plain = try? AES.GCM.open(sealed, using: SymmetricKey(data: keyData)),
              let account = try? JSONDecoder().decode(SideStoreAccount.self, from: plain) else {
            throw Failure.message("The file password is wrong, or the file is damaged.")
        }
        return account
    }

    // MARK: Stored values

    static func anisetteIdentity() -> AnisetteIdentity? {
        guard let data = VibeKeychain.readData(account: anisetteAccount),
              let identity = try? JSONDecoder().decode(AnisetteIdentity.self, from: data),
              !identity.identifier.isEmpty, !identity.adiBlob.isEmpty else { return nil }
        return identity
    }

    static func uuid(for identity: AnisetteIdentity) -> UUID? {
        if let uuid = UUID(uuidString: identity.identifier) { return uuid }
        // SideStore can store the identifier as 16 base64 bytes.
        guard let data = Data(base64Encoded: identity.identifier), data.count == 16 else { return nil }
        let b = [UInt8](data)
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private static func normalizedIdentifier(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let uuid = UUID(uuidString: text) { return uuid.uuidString }
        if let data = Data(base64Encoded: text), data.count == 16 {
            let b = [UInt8](data)
            return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                               b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])).uuidString
        }
        return nil
    }

    static func savedEmail() -> String {
        VibeKeychain.read(account: emailAccount)
    }

    static func savedPassword() -> String {
        VibeKeychain.read(account: passwordAccount)
    }

    static var statusText: String {
        let email = savedEmail()
        guard !email.isEmpty else { return "Not imported" }
        let cert = VibeKeychain.readData(account: signingIdentityAccount) != nil ? "certificate saved" : "no certificate"
        let anisette = anisetteIdentity() != nil ? "anisette saved" : "no anisette identity"
        return "Imported: \(email), \(cert), \(anisette)"
    }

    /// Drop the imported anisette identity, as SideStore PR 1842 does after Apple error -29004.
    /// The certificate and Apple ID stay, so self-reinstall still works.
    static func clearAnisetteIdentity() {
        VibeKeychain.saveData(Data(), account: anisetteAccount)
        SideSign.AnisetteDataManager.shared.clearCache()
    }
}

/// File picker button for the SideStore account export. It asks for the file password only
/// when the file is encrypted, and it never shows or logs the password or file contents.
struct SideConfImportButton: View {
    let title: String
    let onImported: (SideConfImport.Summary) -> Void

    @State private var picking = false
    @State private var pendingURL: URL?
    @State private var password = ""
    @State private var askingPassword = false
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(title) { picking = true }
                .buttonStyle(VibeButtonStyle(compact: true))
                .accessibilityLabel(title)
                .accessibilityHint("Opens the Files picker. Pick a SideStore account file. MacBox saves the anisette identity and certificate in the keychain.")
            if let errorText {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(Desk.bad)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(errorText)
            }
        }
        .fileImporter(isPresented: $picking,
                      allowedContentTypes: [UTType(filenameExtension: "sideconf") ?? .data, .json]) { result in
            switch result {
            case .success(let url):
                importFile(url, password: "")
            case .failure(let failure):
                errorText = "The SideStore account file was not imported: \(failure.localizedDescription)"
            }
        }
        .alert("SideStore file password", isPresented: $askingPassword) {
            SecureField("File password", text: $password)
            Button("Import") {
                if let url = pendingURL { importFile(url, password: password) }
            }
            Button("Cancel", role: .cancel) {
                pendingURL = nil
                password = ""
            }
        } message: {
            Text("Type the password you used when you exported the SideStore account file.")
        }
    }

    private func importFile(_ url: URL, password: String) {
        do {
            let summary = try SideConfImport.importFile(url: url, password: password)
            errorText = nil
            self.password = ""
            pendingURL = nil
            onImported(summary)
        } catch SideConfImport.Failure.needsPassword {
            pendingURL = url
            self.password = ""
            askingPassword = true
        } catch {
            errorText = error.localizedDescription
        }
    }
}
