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
    static func prepareProfile(appID: DevAppID, team: DevTeam, session: DeveloperSession) async throws -> Prepared {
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
        log("reinstall: profile has increased memory limit \(contents.hasIncreasedMemory ? "yes" : "no"), devices \(contents.provisionedDevices.count), certificates \(contents.developerCertificateCount), expiry \(expiryText)")
        guard contents.hasIncreasedMemory else {
            throw Failure.message("The new provisioning profile from Apple does not include the Increased Memory Limit permission yet. Wait a minute, then tap Reinstall MacBox again.")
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

    /// Step 3: sign the MacBox IPA with the fresh profile and install it over this app.
    /// Returns the installed bundle identifier.
    static func reinstall(appID: DevAppID, team: DevTeam, session: DeveloperSession,
                          onStage: @escaping @MainActor (VibeInstallStage) -> Void) async throws -> String {
        let prepared = try await prepareProfile(appID: appID, team: team, session: session)
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            throw Failure.message("MacBox does not know its own bundle identifier, so it cannot install itself again.")
        }
        log("reinstall: pairing file is ready, starting sign")
        let signed: URL
        do {
            signed = try await SelfIPASigner.signCurrentApp(profile: prepared.profile.data,
                                                            contents: prepared.contents,
                                                            bundleID: bundleID,
                                                            team: team,
                                                            session: session)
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

/// Signs this app's IPA with the fresh provisioning profile. The capability only reaches
/// the app through the profile that signs it, so the profile is embedded and the
/// entitlements from the profile are sealed into the signature.
///
/// Not ported yet. SideInstaller does this with its vendored apple-codesign-quick crate
/// (Mach-O CodeDirectory and CMS signature, nested bundles, IPA zip) and an Apple
/// Development certificate key. That port is the missing piece in this build.
enum SelfIPASigner {
    static func signCurrentApp(profile: Data, contents: DeveloperServices.ProfileContents,
                               bundleID: String, team: DevTeam, session: DeveloperSession) async throws -> URL {
        throw SelfReinstall.Failure.message("This build cannot sign its own IPA on the iPhone yet. Missing: the on-device code signer (Mach-O signature, CMS certificate signature and IPA zip) and the Apple Development certificate key. Apple has the capability on and the new profile has the permission.")
    }
}
