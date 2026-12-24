import Foundation

/// Turns on Increased Memory Limit for the MacBox App ID, gets a fresh provisioning
/// profile that carries the permission, and installs MacBox again on this iPhone
/// through the pairing file. This replaces the old SideStore reinstall step, because
/// SideStore drops the entitlement when it renews its App IDs each week.
enum SelfReinstall {
    enum Failure: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let m): return m }
        }
    }

    struct Prepared {
        let appID: DevAppID
        let profile: DeveloperServices.ProvisioningProfile
        let contents: DeveloperServices.ProfileContents
        let pairing: VibePairingMaterial
    }

    private static func log(_ line: String) { HengeLog.log("onboarding", line) }

    /// Step 1: make sure the capability is on for this App ID and fetch a fresh profile.
    /// Step 2: read the profile and check that it really includes the entitlement.
    static func prepareProfile(appID: DevAppID, team: DevTeam, session: DeveloperSession,
                               extraEntitlementKeys: [String] = []) async throws -> Prepared {
        log("reinstall: checking the App ID and capability")
        let ids = try await DeveloperServices.appIDs(session, team: team)
        guard let fresh = ids.first(where: { $0.identifier.caseInsensitiveCompare(appID.identifier) == .orderedSame }) else {
            throw Failure.message("MacBox did not find its App ID (\(appID.identifier)) in this team any more. Sign in again and try again.")
        }
        if !fresh.hasIncreasedMemory {
            log("reinstall: capability is off, asking Apple to enable it")
            try await DeveloperServices.enableIncreasedMemory(fresh, team: team, session: session)
        } else {
            log("reinstall: capability is already on for the App ID")
        }
        log("reinstall: downloading a fresh provisioning profile")
        let profile = try await DeveloperServices.downloadTeamProvisioningProfile(appID: fresh, team: team, session: session)
        let contents = try DeveloperServices.inspectProfile(profile.data)
        let expiryText: String
        if let expires = profile.expires {
            expiryText = ISO8601DateFormatter().string(from: expires)
        } else {
            expiryText = "not reported"
        }
        log("reinstall: profile has increased memory limit \(contents.hasIncreasedMemory ? "yes" : "no"), extended virtual addressing \(contents.hasExtendedAddressing ? "yes" : "no"), debugging memory limit \(contents.hasIncreasedDebuggingMemory ? "yes" : "no"), devices \(contents.provisionedDevices.count), certificates \(contents.developerCertificateCount), expiry \(expiryText)")
        var seenKeys = Set<String>()
        let requiredKeys = (["com.apple.developer.kernel.increased-memory-limit"] + extraEntitlementKeys)
            .filter { seenKeys.insert($0).inserted }
        let missingKeys = requiredKeys.filter { !contents.grants($0) }
        if missingKeys.contains("com.apple.developer.kernel.increased-memory-limit") {
            throw Failure.message("The new provisioning profile from Apple does not include the Increased Memory Limit permission yet. Wait a minute, then tap Reinstall MacBox again.")
        }
        if !missingKeys.isEmpty {
            let names = missingKeys.map { displayName(forEntitlementKey: $0) }.joined(separator: ", ")
            throw Failure.message("The new provisioning profile from Apple does not include \(names) yet. Wait a minute, then tap Request extra memory capabilities from Apple again.")
        }
        let suffix = "." + fresh.identifier
        guard contents.applicationIdentifier.isEmpty || contents.applicationIdentifier.hasSuffix(suffix) else {
            throw Failure.message("Apple sent a provisioning profile for another App ID (\(contents.applicationIdentifier)). Try again.")
        }
        if let expires = contents.expirationDate ?? profile.expires, expires < Date() {
            throw Failure.message("Apple sent a provisioning profile that has run out. Try again.")
        }
        let material: VibePairingMaterial
        if let saved = VibePairingFileStore.material {
            material = saved
        } else {
            throw Failure.message("No pairing file is saved. Import your pairing file from Files first, then tap Reinstall MacBox again.")
        }
        return Prepared(appID: fresh, profile: profile, contents: contents, pairing: material)
    }

    private static func displayName(forEntitlementKey key: String) -> String {
        if let capability = MemoryCapability.allCases.first(where: { $0.entitlementKey == key }) {
            return capability.title
        }
        if key == "com.apple.developer.kernel.increased-memory-limit" { return "Increased Memory Limit" }
        return key
    }

    /// Step 3: sign the MacBox IPA with the fresh profile and install it over this app.
    /// Returns the installed bundle identifier.
    static func reinstall(appID: DevAppID, team: DevTeam, session: DeveloperSession,
                          extraEntitlementKeys: [String] = [],
                          onStage: @escaping @MainActor (VibeInstallStage) -> Void) async throws -> String {
        let prepared = try await prepareProfile(appID: appID, team: team, session: session,
                                                extraEntitlementKeys: extraEntitlementKeys)
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            throw Failure.message("MacBox does not know its own bundle identifier, so it cannot install itself again.")
        }
        log("reinstall: pairing file is ready, starting sign")
        let signed: URL
        do {
            signed = try await SelfIPASigner.signCurrentApp(appID: appID,
                                                            profileData: prepared.profile.data,
                                                            contents: prepared.contents,
                                                            bundleID: bundleID,
                                                            team: team,
                                                            session: session,
                                                            extraEntitlementKeys: extraEntitlementKeys)
        } catch {
            log("reinstall: sign failed: \(error.localizedDescription)")
            throw Failure.message("MacBox could not sign itself again. \(error.localizedDescription)")
        }
        log("reinstall: signed IPA is ready, installing with the pairing file")
        do {
            try await VibePairingInstall.shared.install(ipa: signed, bundleID: bundleID, pairing: prepared.pairing, onStage: onStage)
        } catch {
            log("reinstall: install failed: \(error.localizedDescription)")
            throw Failure.message("MacBox could not install itself again. \(error.localizedDescription)")
        }
        log("reinstall: install finished")
        return bundleID
    }
}
