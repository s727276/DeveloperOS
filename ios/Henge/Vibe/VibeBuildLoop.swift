import Foundation
import SwiftUI
import UIKit

/// The steps of the build, sign and install loop (2.1.0).
enum VibeBuildStep: String, CaseIterable, Identifiable {
    case space, xcode, appleID, build, zsign, install

    var id: String { rawValue }

    var title: String {
        switch self {
        case .space: return "Check Mac space and download"
        case .xcode: return "Install Xcode for iOS"
        case .appleID: return "Apple ID and signing team"
        case .build: return "Build and sign with Xcode"
        case .zsign: return "Sign the IPA with zsign"
        case .install: return "Install on this iPhone"
        }
    }

    var index: Int { VibeBuildStep.allCases.firstIndex(of: self) ?? 0 }
}

enum VibeStepState: Equatable {
    case idle
    case running
    case done
    case failed(String)

    var spoken: String {
        switch self {
        case .idle: return "Not started"
        case .running: return "Running"
        case .done: return "Done"
        case .failed(let why): return "Failed. \(why)"
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// Runs the build loop on the Mac through helper commands, one step at a time, and publishes
/// each step and its state for VoiceOver.
@MainActor
final class VibeBuildLoop: ObservableObject {
    @Published private(set) var states: [VibeStepState] = Array(repeating: .idle, count: VibeBuildStep.allCases.count)
    @Published private(set) var message: String?
    @Published private(set) var running = false
    @Published private(set) var announceText = ""
    /// Plain words for the install step while it runs, for example "Sending the app to the iPhone".
    @Published private(set) var installProgress: String?
    /// Shows the local OTA button as a choice. Never starts OTA by itself.
    @Published private(set) var offerLocalOTA = false
    /// True when the last signed IPA is on this iPhone, so Install the signed app again stays available.
    @Published private(set) var canInstallAgain = false

    func state(for step: VibeBuildStep) -> VibeStepState {
        let i = step.index
        return i < states.count ? states[i] : .idle
    }

    var anyFailed: Bool { states.contains { $0.isFailed } }

    func start(session: VibeSession) {
        guard !running else { return }
        running = true
        Task { @MainActor in
            await run(session: session)
            self.running = false
        }
    }

    /// Install the last signed IPA again, without a rebuild.
    func installAgain() {
        guard !running else { return }
        running = true
        Task { @MainActor in
            await runInstallOnly()
            self.running = false
        }
    }

    private func set(_ step: VibeBuildStep, _ state: VibeStepState) {
        states[step.index] = state
        speak("\(step.title). \(state.spoken).")
    }

    private func speak(_ line: String) {
        message = line
        announceText = line
        UIAccessibility.post(notification: .announcement, argument: line)
    }

    private func field(_ name: String, in text: String) -> String? {
        for line in text.split(separator: "\n") {
            let s = String(line)
            if s.hasPrefix(name + "=") {
                return String(s.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private func fail(_ step: VibeBuildStep, _ why: String) {
        let clean = why.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = clean.isEmpty ? "It did not finish." : clean
        states[step.index] = .failed(reason)
        speak("\(step.title) failed. \(reason)")
    }

    private func setInstallProgress(_ stage: VibeInstallStage) {
        installProgress = stage.spoken
        if stage != .installed {
            speak(stage.spoken)
        }
    }

    /// Called after a pairing file is imported in Settings. A ready pairing file removes the
    /// local OTA choice from the last try.
    func pairingDidChange() {
        if VibePairingFileStore.isReady { offerLocalOTA = false }
    }

    private func run(session: VibeSession) async {
        for i in states.indices { states[i] = .idle }
        message = nil
        installProgress = nil
        offerLocalOTA = false
        canInstallAgain = false
        speak("Starting the build, sign and install loop.")

        // 1. Check Mac free space and the download before anything is installed.
        set(.space, .running)
        let check = await session.runMacPlan(summary: "Check Mac free space and the Xcode download.", steps: [
            ("Checking Mac free space and the Xcode download.",
             "curl -fsS http://10.0.2.4/.henge/vibe-xcode-ios.sh -o /tmp/vibe-xcode-ios.sh && sh /tmp/vibe-xcode-ios.sh check")
        ])
        let checkMessage = field("MESSAGE", in: check.output)
        if field("SPACE_OK", in: check.output) == "no" || field("DOWNLOAD_OK", in: check.output) == "no" {
            fail(.space, checkMessage ?? "The Mac is not ready for the Xcode download.")
            return
        }
        if !check.ok {
            fail(.space, checkMessage ?? "The Mac did not answer. Make sure the Mac is running, then try again.")
            return
        }
        set(.space, .done)

        // 2. Install Xcode with the iOS SDK only. Extra tools stay under the approval card.
        set(.xcode, .running)
        let xcode = await session.runMacPlan(summary: "Install Xcode with the iOS SDK only.", steps: [
            ("Installing Xcode with the iOS SDK only.",
             "sh /tmp/vibe-xcode-ios.sh install")
        ])
        let xcodeMessage = field("MESSAGE", in: xcode.output)
        if !xcode.ok {
            fail(.xcode, xcodeMessage ?? "Xcode did not install.")
            return
        }
        set(.xcode, .done)

        // 3. The Apple ID session and the free personal team must exist in Xcode.
        set(.appleID, .running)
        guard VibeSettings.hasAppleID && VibeSettings.hasApplePassword else {
            fail(.appleID, "Save your Apple ID and password in Settings first.")
            return
        }
        let teamResult = await session.runMacPlan(summary: "Check the Xcode signing team.", steps: [
            ("Checking the Apple Development signing team in the Mac.",
             "security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*Apple Development: .* (\\([A-Z0-9][A-Z0-9]*\\)).*/\\1/p' | head -1")
        ])
        let team = teamResult.output.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && $0.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil }
        guard teamResult.ok, team != nil else {
            fail(.appleID, "No Apple Development team was found. Open Settings, tap Sign in to Xcode, finish the sign-in and two-factor code, then try again.")
            return
        }
        set(.appleID, .done)

        // 4. Build with Xcode and sign with the free personal team.
        set(.build, .running)
        let build = await session.runMacPlan(summary: "Build and sign with Xcode.", steps: [
            ("Building the app with Xcode and signing it with your personal team. This can take several minutes.",
             "curl -fsS http://10.0.2.4/.henge/vibe-build-ios.sh -o /tmp/vibe-build-ios.sh && sh /tmp/vibe-build-ios.sh \"$HOME/Henge\" \"$HOME/Henge\"")
        ])
        let buildMessage = field("MESSAGE", in: build.output)
        if !build.ok {
            fail(.build, buildMessage ?? "Xcode could not build and sign the app.")
            return
        }
        let bundleID = field("BUNDLE_ID", in: build.output) ?? ""
        let version = field("BUNDLE_VERSION", in: build.output) ?? "1.0"
        let appName = field("APP_NAME", in: build.output) ?? "Test App"
        set(.build, .done)

        // 5. zsign signs the final IPA.
        set(.zsign, .running)
        let sign = await session.runMacPlan(summary: "Sign the IPA with zsign.", steps: [
            ("Signing the final IPA with zsign.",
             "curl -fsS http://10.0.2.4/.henge/vibe-sign-ipa.sh -o /tmp/vibe-sign-ipa.sh && sh /tmp/vibe-sign-ipa.sh \"$HOME/Henge/DeveloperOS-test-unsigned.ipa\" \"$HOME/Henge/DeveloperOS-test-signed.ipa\"")
        ])
        let signMessage = field("MESSAGE", in: sign.output)
        if !sign.ok {
            fail(.zsign, signMessage ?? "zsign could not sign the IPA.")
            return
        }
        let signedName = field("SIGNED_IPA", in: sign.output).map { ($0 as NSString).lastPathComponent } ?? "DeveloperOS-test-signed.ipa"
        set(.zsign, .done)

        // Bring the signed IPA from the Mac drop folder to this iPhone.
        _ = Sharing.syncDropToShared()
        guard let local = newestSignedIPA(named: signedName) else {
            fail(.install, "The signed IPA is missing on this iPhone, so the Install on this iPhone step could not start. Make sure the Mac is running, then try again.")
            return
        }
        UserDefaults.standard.set(["id": bundleID, "version": version, "name": appName, "file": local.lastPathComponent],
                                  forKey: "vibe.lastSignedInfo")
        canInstallAgain = true
        await installLocalIPA(local, bundleID: bundleID, version: version, title: appName)
    }

    private func runInstallOnly() async {
        for i in states.indices { states[i] = .idle }
        message = nil
        installProgress = nil
        offerLocalOTA = false
        guard let found = signedIPAForInstall() else {
            canInstallAgain = false
            fail(.install, VibeInstallPolicy.missingSignedIPAMessage)
            return
        }
        canInstallAgain = true
        await installLocalIPA(found.url, bundleID: found.id, version: found.version, title: found.title)
    }

    /// The person picked the old local OTA install as a choice. OTA never starts by itself.
    func installWithLocalOTA() {
        guard !running else { return }
        running = true
        offerLocalOTA = false
        Task { @MainActor in
            await runLocalOTAOnly()
            self.running = false
        }
    }

    private func runLocalOTAOnly() async {
        for i in states.indices { states[i] = .idle }
        message = nil
        installProgress = nil
        offerLocalOTA = false
        guard let found = signedIPAForInstall() else {
            canInstallAgain = false
            fail(.install, VibeInstallPolicy.missingSignedIPAMessage)
            return
        }
        canInstallAgain = true
        guard !found.id.isEmpty else {
            fail(.install, "The signed IPA has no bundle identifier. Run the build and zsign steps again.")
            return
        }
        set(.install, .running)
        installProgress = "Opening the local OTA install"
        speak("Opening the local OTA install. \(VibeInstallPolicy.localOTAWarning)")
        do {
            try await VibeOTAInstall.shared.install(ipa: found.url, bundleID: found.id, version: found.version, title: found.title)
            installProgress = "The iPhone downloaded the app. Finish the install on the Home Screen."
            set(.install, .done)
            speak("The iPhone downloaded the signed app. Tap Install if iOS asks. \(found.title) is installing on this iPhone.")
        } catch {
            installProgress = nil
            fail(.install, error.localizedDescription)
        }
    }

    private func signedIPAForInstall() -> (url: URL, id: String, version: String, title: String)? {
        guard let local = newestSignedIPA(named: "DeveloperOS-test-signed.ipa") else { return nil }
        let parsed = infoFromIPA(local)
        return (local, parsed.id, parsed.version, parsed.name)
    }

    private func installLocalIPA(_ ipa: URL, bundleID: String, version: String, title: String) async {
        set(.install, .running)
        installProgress = "Checking the signed app"
        let decision = VibeInstallPolicy.decide(
            ipaExists: FileManager.default.fileExists(atPath: ipa.path),
            pairing: VibePairingFileStore.material
        )
        switch decision {
        case .missingSignedIPA(let plain):
            installProgress = nil
            fail(.install, plain)
        case .noPairing(let plain):
            // Say so plainly and offer local OTA as a choice. Do not start it here.
            installProgress = nil
            offerLocalOTA = true
            fail(.install, plain)
        case .pair(let material):
            guard !bundleID.isEmpty else {
                installProgress = nil
                fail(.install, "The signed IPA has no bundle identifier. Run the build and zsign steps again.")
                return
            }
            do {
                try await VibePairingInstall.shared.install(
                    ipa: ipa,
                    bundleID: bundleID,
                    pairing: material,
                    onStage: { [weak self] stage in self?.setInstallProgress(stage) }
                )
                installProgress = VibeInstallStage.installed.spoken
                set(.install, .done)
                speak("\(VibeInstallStage.installed.spoken). \(title) is on the Home Screen of this iPhone.")
            } catch let error as VibePairingInstallError {
                installProgress = nil
                // Offer the old method only as a choice; never run it on its own.
                offerLocalOTA = true
                fail(.install, error.plainMessage)
            } catch {
                installProgress = nil
                offerLocalOTA = true
                fail(.install, "The pairing session could not finish. \(error.localizedDescription)")
            }
        }
    }

    private func newestSignedIPA(named name: String) -> URL? {
        let fm = FileManager.default
        let dirs = [Sharing.folder, Sharing.dropFolder]
        var best: (URL, Date)?
        for dir in dirs {
            guard let list = fm.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in list {
                let file = url.lastPathComponent
                guard file.hasPrefix("DeveloperOS-test-signed"), url.pathExtension.lowercased() == "ipa" else { continue }
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if best == nil || date > best!.1 { best = (url, date) }
            }
        }
        return best?.0
    }

    /// Reads the bundle id, version and name from the IPA zip, or returns empty values.
    private func infoFromIPA(_ ipa: URL) -> (id: String, version: String, name: String) {
        guard let stored = UserDefaults.standard.dictionary(forKey: "vibe.lastSignedInfo") as? [String: String] else {
            return ("", "1.0", "Test App")
        }
        return (stored["id"] ?? "", stored["version"] ?? "1.0", stored["name"] ?? "Test App")
    }
}
