import Foundation
import Security
import UIKit
import SideSign
import CodeSignKit

/// Signs the running MacBox app with Red Store's signer (the SideStore/SideSign package)
/// and the fresh provisioning profile, then saves the signed IPA in Documents.
///
/// Red Store keeps the on-device certificate and key in the Keychain as a PKCS#12 blob under
/// service "com.andrew.redstore", account "signing.identity". Its entitlements file is empty,
/// so the item's access group is Red Store's default group: "<TEAMID>.com.andrew.redstore".
/// MacBox declares that group in its entitlements so it can read the same certificate.
/// The key never leaves the Keychain or memory and is never written to a file or a log.
enum SelfIPASigner {
    private static let redStoreService = "com.andrew.redstore"
    private static let redStoreAccount = "signing.identity"
    private static let redStoreBundleID = "com.andrew.redstore"
    private static let macBoxIdentityAccount = "signing.identity"

    private struct StoredSigningIdentity: Codable {
        let p12: Data
        let serial: String
    }

    private static func log(_ line: String) { HengeLog.log("onboarding", line) }

    /// Stage this app, sign it with the fresh profile, pack it and move the IPA to Documents.
    /// Returns the signed IPA in Documents.
    static func signCurrentApp(appID: DevAppID, profileData: Data, contents: DeveloperServices.ProfileContents,
                               bundleID: String, team: DevTeam, session: DeveloperSession,
                               extraEntitlementKeys: [String] = []) async throws -> URL {
        let fm = FileManager.default
        var profileEntitlements = contents.entitlements
        let sideTeam = SideSign.Team(identifier: team.id, name: team.name, type: .free)
        let sideSession = makeSession(session)
        let portal = SideSign.DeveloperPortal.shared

        var signingProfile: SideSign.ProvisioningProfile
        do {
            signingProfile = try SideSign.ProvisioningProfile(data: profileData)
        } catch {
            throw SelfReinstall.Failure.message("MacBox could not read the new provisioning profile for signing. \(error.localizedDescription)")
        }
        guard signingProfile.bundleIdentifier.caseInsensitiveCompare(bundleID) == .orderedSame else {
            throw SelfReinstall.Failure.message("The new provisioning profile is for \(signingProfile.bundleIdentifier), not \(bundleID). Try again.")
        }

        let keyStore = try await loadOrCreateIdentity(
            portal: portal,
            sideTeam: sideTeam,
            sideSession: sideSession,
            team: team,
            session: session,
            profileEntitlements: contents.entitlements
        )

        // A newly made certificate is not in a profile downloaded before it. Get a new
        // profile that names the certificate, and keep the memory limit check.
        if !profileHasCertificate(signingProfile, serial: keyStore.certificate.serialNumber) {
            log("sign: the profile does not name the signing certificate, getting a fresh profile")
            let refreshed = try await DeveloperServices.downloadTeamProvisioningProfile(appID: appID, team: team, session: session)
            let freshContents = try DeveloperServices.inspectProfile(refreshed.data)
            if !freshContents.hasIncreasedMemory {
                throw SelfReinstall.Failure.message("The new provisioning profile from Apple does not include the Increased Memory Limit permission yet. Wait a minute, then tap Reinstall MacBox again.")
            }
            let missingExtras = extraEntitlementKeys.filter { !freshContents.grants($0) }
            if !missingExtras.isEmpty {
                let names = missingExtras.map { key in
                    MemoryCapability.allCases.first(where: { $0.entitlementKey == key })?.title ?? key
                }.joined(separator: ", ")
                throw SelfReinstall.Failure.message("The new provisioning profile from Apple does not include \(names) yet. Wait a minute, then tap Request extra memory capabilities from Apple again.")
            }
            profileEntitlements = freshContents.entitlements
            do {
                signingProfile = try SideSign.ProvisioningProfile(data: refreshed.data)
            } catch {
                throw SelfReinstall.Failure.message("MacBox could not read the new provisioning profile for signing. \(error.localizedDescription)")
            }
            guard profileHasCertificate(signingProfile, serial: keyStore.certificate.serialNumber) else {
                throw SelfReinstall.Failure.message("Apple's new provisioning profile does not include the signing certificate yet. Wait a minute, then tap Reinstall MacBox again.")
            }
        }

        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("MacBox-reinstall-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingRoot) }

        let sourceApp = Bundle.main.bundleURL.standardizedFileURL
        let stagedName = sourceApp.pathExtension.lowercased() == "app" ? sourceApp.lastPathComponent : "MacBox.app"
        let stagedApp = stagingRoot.appendingPathComponent(stagedName, isDirectory: true)
        log("sign: copying the running app to the staging folder")
        do {
            try fm.copyItem(at: sourceApp, to: stagedApp)
        } catch {
            throw SelfReinstall.Failure.message("MacBox could not copy its own app to sign it again. \(error.localizedDescription)")
        }

        // SideSign keeps only the profile entitlements the app already has. Add the
        // newly accepted capability keys to the staged app's entitlements first.
        try addSigningEntitlements(extraEntitlementKeys, to: stagedApp, profileEntitlements: profileEntitlements)

        log("sign: signing the app with Red Store's signer")
        let signer = SideSign.AppBundleSigner(team: sideTeam, keyStore: keyStore)
        do {
            try await signer.signApp(at: stagedApp, provisioningProfiles: [signingProfile])
        } catch {
            throw SelfReinstall.Failure.message("MacBox could not sign itself again. \(error.localizedDescription)")
        }
        if !extraEntitlementKeys.isEmpty {
            let signedEntitlements = entitlementsDictionary(from: SideSign.AppBundle(fileURL: stagedApp)?.entitlementsString ?? "")
            let missingKeys = extraEntitlementKeys.filter { (signedEntitlements[$0] as? Bool) != true }
            if !missingKeys.isEmpty {
                throw SelfReinstall.Failure.message("MacBox signed itself, but the new permissions are not in the signature yet. Wait a minute, then try again.")
            }
        }

        log("sign: packing the signed IPA")
        let packed: URL
        do {
            packed = try fm.zipAppBundle(at: stagedApp, compressionLevel: .none)
        } catch {
            throw SelfReinstall.Failure.message("MacBox signed itself, but could not pack the IPA. \(error.localizedDescription)")
        }

        let documents: URL
        do {
            documents = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        } catch {
            throw SelfReinstall.Failure.message("MacBox could not open its Documents folder for the signed IPA. \(error.localizedDescription)")
        }
        let savedIPA = documents.appendingPathComponent("MacBox-resigned.ipa")
        do {
            if fm.fileExists(atPath: savedIPA.path) { try fm.removeItem(at: savedIPA) }
            try fm.moveItem(at: packed, to: savedIPA)
            try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                  ofItemAtPath: savedIPA.path)
        } catch {
            throw SelfReinstall.Failure.message("MacBox could not save the signed IPA in Documents. \(error.localizedDescription)")
        }
        log("sign: signed IPA saved in Documents/MacBox-resigned.ipa")
        return savedIPA
    }

    // MARK: - Signing entitlements

    /// Add the capability keys Apple accepted to the staged app's existing
    /// entitlements. SideSign signs with the profile entitlements only where the
    /// app already has the key, so this pre-sign step makes the new keys stick.
    private static func addSigningEntitlements(_ keys: [String], to appURL: URL,
                                               profileEntitlements: [String: Any]) throws {
        guard !keys.isEmpty else { return }
        guard let bundle = SideSign.AppBundle(fileURL: appURL) else {
            throw SelfReinstall.Failure.message("MacBox could not read its own entitlements before signing.")
        }
        var main = entitlementsDictionary(from: bundle.entitlementsString)
        var changed = false
        for key in keys {
            let granted: Bool
            if let b = profileEntitlements[key] as? Bool { granted = b }
            else if let s = profileEntitlements[key] as? String { granted = (s as NSString).boolValue }
            else { granted = false }
            guard granted else {
                throw SelfReinstall.Failure.message("The new provisioning profile does not include all requested permissions yet. Wait a minute, then try again.")
            }
            if (main[key] as? Bool) != true {
                main[key] = true
                changed = true
            }
        }
        guard changed else { return }
        let mainXML: String
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: main, format: .xml, options: 0)
            mainXML = String(decoding: data, as: UTF8.self)
        } catch {
            throw SelfReinstall.Failure.message("MacBox could not prepare its signing entitlements. \(error.localizedDescription)")
        }
        var extensionXML: [String: String] = [:]
        for ext in bundle.appExtensions {
            extensionXML[relativePath(of: ext.fileURL, in: appURL)] = ext.entitlementsString
        }
        let provider: (String) -> String = { path in
            let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if trimmed.isEmpty { return mainXML }
            if let xml = extensionXML[trimmed] { return xml }
            for (rel, xml) in extensionXML where trimmed.hasSuffix("/" + rel) || rel.hasSuffix("/" + trimmed) {
                return xml
            }
            return ""
        }
        log("sign: adding entitlement keys \(keys.joined(separator: ", ")) to the staged app before signing")
        do {
            try CodeSigner.signAdHoc(appPath: appURL.path, entitlementProvider: provider, progress: {})
        } catch {
            throw SelfReinstall.Failure.message("MacBox could not prepare its signing entitlements. \(error.localizedDescription)")
        }
    }

    private static func entitlementsDictionary(from xml: String) -> [String: Any] {
        guard !xml.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(from: Data(xml.utf8), options: [], format: nil),
              let dict = plist as? [String: Any] else { return [:] }
        return dict
    }

    private static func relativePath(of child: URL, in root: URL) -> String {
        let rootPath = root.resolvingSymlinksInPath().path
        let childPath = child.resolvingSymlinksInPath().path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        if childPath.hasPrefix(prefix) { return String(childPath.dropFirst(prefix.count)) }
        return child.lastPathComponent
    }

    // MARK: - SideSign session

    private static func makeSession(_ session: DeveloperSession) -> SideSign.Session {
        let a = session.anisette
        let anisette = SideSign.AnisetteData(
            machineID: a.machineID,
            oneTimePassword: a.oneTimePassword,
            localUserID: a.localUserID,
            routingInfo: a.routingInfo,
            deviceID: a.deviceUniqueIdentifier,
            serialNumber: a.serialNumber,
            clientInfo: a.clientInfo,
            userAgent: DeveloperServices.gsaUserAgent,
            clientTime: a.clientTime,
            locale: a.locale,
            timeZone: a.timeZone
        )
        return SideSign.Session(
            dsid: session.dsid,
            authToken: session.gsToken,
            anisetteData: anisette,
            xcodeVersion: "26.0"
        )
    }

    // MARK: - Certificate identity

    /// Use Andrew's existing Red Store identity when the keychain group is allowed and the
    /// item is readable. If not, use a certificate MacBox made before, or make a new one.
    private static func loadOrCreateIdentity(
        portal: SideSign.DeveloperPortal,
        sideTeam: SideSign.Team,
        sideSession: SideSign.Session,
        team: DevTeam,
        session: DeveloperSession,
        profileEntitlements: [String: Any]
    ) async throws -> SideSign.KeyStore {
        let teamID = team.id
        let portalCertificates: [DeveloperServices.PortalCertificate]
        do {
            if session.isIdmsa {
                portalCertificates = try await DeveloperServices.portalCertificates(session: session, team: team)
            } else {
                let fetched = try await portal.fetchCertificates(for: sideTeam, session: sideSession)
                portalCertificates = fetched.map {
                    DeveloperServices.PortalCertificate(id: $0.identifier ?? $0.serialNumber, serial: $0.serialNumber, name: $0.name)
                }
            }
        } catch {
            log("sign: could not read the team certificates")
            throw SelfReinstall.Failure.message("MacBox could not read the Apple Development certificates for this team. \(error.localizedDescription)")
        }

        func isCurrent(_ saved: (keyStore: SideSign.KeyStore, serial: String)) -> Bool {
            let cert = saved.keyStore.certificate
            if cert.expiryDate <= Date() { return false }
            return portalCertificates.contains { $0.serial.caseInsensitiveCompare(saved.serial) == .orderedSame }
        }

        if let saved = importedIdentity() {
            if isCurrent(saved) {
                log("sign: using the imported SideStore certificate")
                return saved.keyStore
            }
            log("sign: the imported SideStore certificate is expired or not in this team")
        }

        if keychainGroupAllowed(profileEntitlements, teamID: teamID) {
            if let saved = redStoreIdentity(teamID: teamID) {
                if isCurrent(saved) {
                    log("sign: using the existing Red Store certificate from the keychain")
                    return saved.keyStore
                }
                log("sign: the Red Store certificate is expired or not in this team")
            } else {
                log("sign: no readable Red Store certificate was found in the keychain")
            }
        } else {
            log("sign: the new profile does not allow the Red Store keychain group, so MacBox will make a new certificate")
        }

        if let saved = macBoxIdentity(), isCurrent(saved) {
            log("sign: using the certificate MacBox made before")
            return saved.keyStore
        }

        log("sign: creating a new Apple Development certificate")
        do {
            let machineName = "MacBox - \(UIDevice.current.name)"
            let created: SideSign.KeyStore
            if session.isIdmsa {
                // idmsa cookie session: make the CSR here and submit it to the Developer Portal.
                let request = try SideSign.CertificateRequest(machineName: machineName)
                let csr = String(decoding: request.csrData, as: UTF8.self)
                let issued = try await DeveloperServices.createDevelopmentCertificate(session: session, team: team, csrPEM: csr, machineName: request.machineName)
                guard let x509 = X509Certificate(data: issued.data, metadata: [:]) else {
                    throw SelfReinstall.Failure.message("Apple sent a certificate MacBox could not read. Try again.")
                }
                created = SideSign.KeyStore(certificate: x509, privateKey: request.privateKey)
            } else {
                created = try await portal.addCertificate(
                    machineName: machineName,
                    type: .development,
                    to: sideTeam,
                    session: sideSession
                )
            }
            saveMacBoxIdentity(created)
            return created
        } catch {
            log("sign: certificate creation failed")
            throw SelfReinstall.Failure.message("MacBox could not create a signing certificate. \(error.localizedDescription)")
        }
    }

    /// The fresh profile always has keychain-access-groups for a development team, usually
    /// "<TEAMID>.*". Check it really allows Red Store's group before reading that item.
    private static func keychainGroupAllowed(_ entitlements: [String: Any], teamID: String) -> Bool {
        let wanted = "\(teamID).\(redStoreBundleID)"
        guard let groups = entitlements["keychain-access-groups"] as? [String] else { return false }
        return groups.contains { group in
            if group.caseInsensitiveCompare(wanted) == .orderedSame { return true }
            if group.hasSuffix(".*") {
                return wanted.lowercased().hasPrefix(group.dropLast().lowercased())
            }
            return false
        }
    }

    private static func profileHasCertificate(_ profile: SideSign.ProvisioningProfile, serial: String) -> Bool {
        let certificates = profile.certificates
        guard !certificates.isEmpty else { return false }
        return certificates.contains { $0.serialNumber.caseInsensitiveCompare(serial) == .orderedSame }
    }

    // MARK: - Keychain items

    private static func redStoreIdentity(teamID: String) -> (keyStore: SideSign.KeyStore, serial: String)? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: redStoreService,
            kSecAttrAccount as String: redStoreAccount,
            kSecAttrAccessGroup as String: "\(teamID).\(redStoreBundleID)",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            log("sign: Red Store keychain read returned \(status)")
            return nil
        }
        guard let stored = try? JSONDecoder().decode(StoredSigningIdentity.self, from: data),
              let keyStore = try? SideSign.KeyStore(p12Data: stored.p12) else {
            log("sign: the Red Store keychain item could not be opened")
            return nil
        }
        return (keyStore, stored.serial)
    }

    private static func importedIdentity() -> (keyStore: SideSign.KeyStore, serial: String)? {
        guard let data = VibeKeychain.readData(account: SideConfImport.signingIdentityAccount),
              let stored = try? JSONDecoder().decode(StoredSigningIdentity.self, from: data),
              let keyStore = try? SideSign.KeyStore(p12Data: stored.p12) else {
            return nil
        }
        return (keyStore, stored.serial)
    }

    private static func macBoxIdentity() -> (keyStore: SideSign.KeyStore, serial: String)? {
        guard let data = VibeKeychain.readData(account: macBoxIdentityAccount),
              let stored = try? JSONDecoder().decode(StoredSigningIdentity.self, from: data),
              let keyStore = try? SideSign.KeyStore(p12Data: stored.p12) else {
            return nil
        }
        return (keyStore, stored.serial)
    }

    private static func saveMacBoxIdentity(_ keyStore: SideSign.KeyStore) {
        do {
            let p12 = try keyStore.exportP12()
            let stored = StoredSigningIdentity(p12: p12, serial: keyStore.certificate.serialNumber)
            let data = try JSONEncoder().encode(stored)
            VibeKeychain.saveData(data, account: macBoxIdentityAccount)
        } catch {
            log("sign: the new certificate could not be saved in the keychain")
        }
    }
}
