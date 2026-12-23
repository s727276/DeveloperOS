import SwiftUI
import UIKit

/// First-run state: the onboarding shows on the first launch and stays until it is done or
/// the user chooses to continue without the increased memory limit. Settings can run it again.
@MainActor
final class OnboardingState: ObservableObject {
    static let shared = OnboardingState()
    static let doneKey = "macbox.onboarding.done"
    static let awaitingKey = "macbox.onboarding.awaitingReinstall"
    static let teamKey = "macbox.onboarding.team"
    static let appleIDKey = "macbox.dev.appleid"
    static let passwordKey = "macbox.dev.password"

    /// Shown on first launch until onboarding is done.
    @Published var show = false
    /// True when the user ran onboarding again from Settings.
    @Published var rerun = false
    /// The step the onboarding is on. It lives here, not in the view, so a redraw
    /// or a sheet does not send the flow back to the welcome step.
    @Published var step: OnboardingView.Step = .welcome

    var done: Bool {
        get { UserDefaults.standard.bool(forKey: Self.doneKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.doneKey) }
    }
    /// The user reinstalled MacBox from SideStore and the app has not opened again yet.
    var awaitingReinstall: Bool {
        get { UserDefaults.standard.bool(forKey: Self.awaitingKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.awaitingKey) }
    }

    private init() {
        show = !done
        let increased = Entitlements.increasedMemory
        HengeLog.log("onboarding", "launch: done \(done ? "yes" : "no"), awaiting reinstall \(awaitingReinstall ? "yes" : "no"), increased memory limit \(increased ? "yes" : "no")")
        if show { Entitlements.logState("onboarding-launch") }
    }

    /// Settings › Run onboarding again.
    func restart() {
        rerun = true
        show = true
        step = .welcome
        HengeLog.log("onboarding", "restart from Settings")
    }

    /// The user closed onboarding after a Settings run.
    func closeRerun() {
        rerun = false
        show = false
        step = .welcome
    }
}

/// First-run onboarding: the increased memory limit entitlement, then JIT, then macOS, then Start Mac.
/// Plain VoiceOver text and large buttons. The Apple ID and password stay in this app's keychain.
struct OnboardingView: View {
    enum Step: Int {
        case welcome, signIn, team, capability, reinstall, verify, jit, install, startMac
    }

    @ObservedObject private var state = OnboardingState.shared
    @ObservedObject private var jit = JITCoordinator.shared
    @ObservedObject private var mac = VibeSession.shared
    @Environment(\.dismiss) private var dismiss

    /// The step is kept in OnboardingState so opening the JIT sheet, or any redraw
    /// of this view, never resets the flow to welcome.
    private var step: Step {
        get { state.step }
        nonmutating set { state.step = newValue }
    }
    @State private var started = false
    @State private var busy = false
    @State private var appleID = ""
    @State private var password = ""
    @State private var code = ""
    @State private var note: String?
    @State private var errorText: String?
    @State private var pending: PendingTwoFactor?
    @State private var devSession: DeveloperSession?
    @State private var teams: [DevTeam] = []
    @State private var team: DevTeam?
    @State private var appID: DevAppID?
    @State private var appIDEnabled = false
    @State private var showInstall = false
    @State private var importingPairing = false
    @State private var pairingNote: String?
    @State private var pairingReady = VibePairingFileStore.isReady

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch step {
                    case .welcome: welcome
                    case .signIn: signIn
                    case .team: teamPicker
                    case .capability: capability
                    case .reinstall: reinstall
                    case .verify: verify
                    case .jit: jitStep
                    case .install: installStep
                    case .startMac: startStep
                    }
                    if let errorText {
                        message(errorText, color: Desk.bad)
                    }
                    if let note {
                        message(note, color: Desk.good)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Desk.page.ignoresSafeArea())
            .navigationTitle("Welcome to MacBox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if state.rerun {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Close") { close() }
                            .accessibilityHint("Leaves onboarding. MacBox stays set up as it is.")
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        // Only this view presents JIT setup while onboarding is showing. RootView
        // presents it when onboarding is not showing. Two sheets on one state
        // dismissed and rebuilt onboarding and sent it back to welcome.
        .sheet(isPresented: Binding(
            get: { jit.showSetup && state.show },
            set: { if !$0 { jit.showSetup = false } }
        )) { JITSetupFlow() }
        .sheet(isPresented: $showInstall) { InstallView() }
        .fileImporter(isPresented: $importingPairing, allowedContentTypes: [.propertyList, .data]) { result in
            switch result {
            case .success(let url):
                importPairing(from: url)
            case .failure(let failure):
                pairingNote = "The pairing file was not imported: \(failure.localizedDescription)"
                UIAccessibility.post(notification: .announcement, argument: pairingNote ?? "")
            }
        }
        .onAppear { begin() }
        .onChange(of: mac.hasMachine) { _, installed in
            if installed, step == .install { say("macOS is installed. Tap Next to start the Mac.") }
        }
        .onChange(of: mac.jitReady) { _, on in
            if on, step == .jit { say("JIT is on. Tap Next.") }
        }
    }

    // MARK: Shared pieces

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 28, weight: .bold))
            .foregroundStyle(Desk.text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 19))
            .foregroundStyle(Desk.text)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 16))
            .foregroundStyle(Desk.dim)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func message(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(text)
    }

    private func bigButton(_ label: String, hint: String? = nil, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(VibeButtonStyle(enabled: enabled))
            .disabled(!enabled)
            .accessibilityLabel(label)
            .accessibilityHint(hint ?? "")
    }

    private func smallButton(_ label: String, hint: String? = nil, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(VibeButtonStyle(compact: true))
            .accessibilityLabel(label)
            .accessibilityHint(hint ?? "")
    }

    private func say(_ text: String) {
        note = text
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private func begin() {
        guard !started else { return }
        started = true
        if state.rerun {
            step = .welcome
            return
        }
        if state.awaitingReinstall {
            Entitlements.logState("onboarding-relaunch")
            if Entitlements.increasedMemory {
                state.done = true
                state.awaitingReinstall = false
                HengeLog.log("onboarding", "relaunch: increased memory limit is now on")
                step = .jit
                say("The increased memory limit is on. The reinstall worked. Next, turn on JIT.")
            } else {
                HengeLog.log("onboarding", "relaunch: increased memory limit still missing")
                step = .verify
                say("MacBox opened again, but the increased memory limit is still missing.")
            }
            return
        }
        // Keep the step already reached. A view redraw or a sheet must not send the
        // flow back to welcome after the memory-limit step is done.
        if state.step == .welcome, state.done, Entitlements.increasedMemory {
            step = .jit
        }
    }

    private func close() {
        jit.showSetup = false
        state.closeRerun()
        dismiss()
    }

    private func finish() {
        jit.showSetup = false
        state.done = true
        state.awaitingReinstall = false
        state.rerun = false
        state.show = false
        state.step = .welcome
        HengeLog.log("onboarding", "done")
        dismiss()
    }

    // MARK: 1. Welcome

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            title("Welcome to MacBox")
            paragraph("MacBox runs a real Mac on this iPhone. To give the Mac good speed, MacBox needs the Increased Memory Limit entitlement.")
            paragraph("The entitlement is a permission Apple puts in the app's signing profile, not a setting in iOS. SideStore drops it when it renews its App IDs each week. MacBox turns it on for your App ID, gets a new profile that has it, and installs itself again with your pairing file.")
            detail("This onboarding signs in to your Apple ID on this iPhone only, turns on Increased Memory Limit for the MacBox App ID, gets a new signing profile and installs MacBox again with your pairing file. Then it walks you through JIT, the macOS install and starting the Mac. Your Apple ID and password stay in this app's keychain. They are never sent to a chat, a log or a file.")
            paragraph(Entitlements.increasedMemory
                      ? "On this install, Increased Memory Limit is on now."
                      : "On this install, Increased Memory Limit is off now.")
            if Entitlements.increasedMemory {
                bigButton("Skip the memory-limit step", hint: "The increased memory limit is already on this install. Goes on to JIT setup.") {
                    HengeLog.log("onboarding", "welcome: increased memory limit is on; skip to JIT")
                    entitlementIsOn()
                }
                if state.rerun {
                    smallButton("Go to the Apple ID sign-in instead", hint: "Runs the Apple ID and memory-limit steps again.") {
                        step = .signIn
                    }
                }
            } else {
                bigButton("Continue", hint: "Go to the Apple ID sign-in.") {
                    step = .signIn
                }
            }
        }
    }

    // MARK: 2. Apple ID sign in

    private var signIn: some View {
        VStack(alignment: .leading, spacing: 16) {
            title("Sign in with your Apple ID")
            paragraph("Use the same free Apple ID that SideStore uses to install MacBox. MacBox asks Apple for your developer teams and App IDs.")
            SideConfImportButton(title: "Import SideStore account (.sideconf)") { summary in
                appleID = SideConfImport.savedEmail()
                password = SideConfImport.savedPassword()
                errorText = nil
                say(summary.message)
            }
            TextField("Apple ID (email address)", text: $appleID)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(size: 19))
                .padding(12)
                .background(Desk.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel("Apple ID")
                .accessibilityHint("The email address of the Apple ID that SideStore uses.")
            SecureField("Apple ID password", text: $password)
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(size: 19))
                .padding(12)
                .background(Desk.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel("Apple ID password")
                .accessibilityHint("Stored only in the keychain on this iPhone.")
            if pending != nil {
                paragraph("Apple sent a six-digit code to your trusted devices.")
                TextField("Six-digit code", text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .font(.system(size: 22))
                    .padding(12)
                    .background(Desk.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityLabel("Two-factor code")
                    .accessibilityHint("Type the six digits from the prompt on your trusted device.")
                bigButton("Submit code", enabled: !busy) { submitCode() }
            } else {
                bigButton("Sign in", hint: "Signs in to Apple with your Apple ID.", enabled: !busy) { startSignIn() }
            }
            smallButton("Skip for now", hint: "Continues onboarding without the increased memory limit. You can run onboarding again from Settings Diagnostics.") { skipSignIn() }
                .disabled(busy)
            if busy {
                HStack(spacing: 10) {
                    ProgressView().tint(Desk.accentLight)
                    Text("Talking to Apple…").font(.system(size: 17)).foregroundStyle(Desk.dim)
                }
                .accessibilityLabel("Talking to Apple")
            }
            detail("Your password goes only to Apple's sign-in service (gsa.apple.com). It is saved in this app's keychain for the next run. The two-factor code is never saved and never logged.")
        }
    }

    private func startSignIn() {
        guard !busy else { return }
        let id = appleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !password.isEmpty else {
            errorText = "Type your Apple ID and password first."
            return
        }
        errorText = nil
        note = nil
        busy = true
        HengeLog.log("onboarding", "sign in: start")
        let pw = password
        Task {
            do {
                HengeLog.log("onboarding", "sign in: calling Apple sign-in")
                let result = try await DeveloperServices.signIn(appleID: id, password: pw)
                HengeLog.log("onboarding", "sign in: Apple sign-in returned")
                await MainActor.run {
                    busy = false
                    if let s = result.session {
                        afterSignIn(s, password: pw)
                    } else {
                        pending = result.pending
                        code = ""
                        say(result.message ?? "Apple sent a six-digit code to your trusted devices.")
                    }
                }
            } catch {
                await MainActor.run {
                    busy = false
                    errorText = "Sign in failed. \(error.localizedDescription)"
                    HengeLog.log("onboarding", "sign in failed: \(error.localizedDescription)")
                    UIAccessibility.post(notification: .announcement, argument: errorText ?? "")
                }
            }
        }
    }

    private func skipSignIn() {
        guard !busy else { return }
        errorText = nil
        note = nil
        pending = nil
        devSession = nil
        password = ""
        HengeLog.log("onboarding", "skip: continued without Apple ID sign in")
        state.done = true
        state.awaitingReinstall = false
        step = .jit
        say("Skipped Apple ID sign in. Continuing without the increased memory limit. You can run onboarding again from Settings.")
    }

    private func submitCode() {
        guard !busy, let p = pending else { return }
        let typed = code.filter { $0.isNumber }
        guard typed.count == 6 else {
            errorText = "The code has six digits. Type them all."
            return
        }
        errorText = nil
        busy = true
        Task {
            do {
                let s = try await DeveloperServices.submitCode(typed, pending: p)
                await MainActor.run {
                    busy = false
                    pending = nil
                    code = ""
                    afterSignIn(s, password: password)
                }
            } catch {
                await MainActor.run {
                    busy = false
                    errorText = error.localizedDescription
                    HengeLog.log("onboarding", "two-factor failed: \(error.localizedDescription)")
                    UIAccessibility.post(notification: .announcement, argument: errorText ?? "")
                }
            }
        }
    }

    private func afterSignIn(_ s: DeveloperSession, password pw: String) {
        devSession = s
        VibeKeychain.save(s.appleID, account: OnboardingState.appleIDKey)
        if !pw.isEmpty { VibeKeychain.save(pw, account: OnboardingState.passwordKey) }
        password = ""
        errorText = nil
        say("Signed in to Apple.")
        HengeLog.log("onboarding", "sign in: ok")
        loadTeams(s)
    }

    // MARK: 3. Team

    private var teamPicker: some View {
        VStack(alignment: .leading, spacing: 16) {
            title("Choose your team")
            paragraph("This Apple ID is in more than one developer team. Choose the team that SideStore uses for MacBox, usually your personal team named after you.")
            ForEach(teams) { t in
                smallButton("\(t.name) (\(t.id))", hint: "Use this developer team.") {
                    choose(t)
                }
            }
        }
    }

    private func loadTeams(_ s: DeveloperSession) {
        busy = true
        errorText = nil
        Task {
            do {
                let list = try await DeveloperServices.teams(s)
                await MainActor.run {
                    busy = false
                    teams = list
                    if let saved = UserDefaults.standard.string(forKey: OnboardingState.teamKey),
                       let match = list.first(where: { $0.id == saved }) {
                        choose(match)
                    } else if list.count == 1, let only = list.first {
                        choose(only)
                    } else {
                        step = .team
                        say("Choose your developer team.")
                    }
                }
            } catch {
                await MainActor.run {
                    busy = false
                    errorText = "Could not get your developer teams. \(error.localizedDescription)"
                    HengeLog.log("onboarding", "teams failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func choose(_ t: DevTeam) {
        team = t
        UserDefaults.standard.set(t.id, forKey: OnboardingState.teamKey)
        step = .capability
        checkCapability()
    }

    // MARK: 4. App ID and capability

    private var capability: some View {
        VStack(alignment: .leading, spacing: 16) {
            title("Increased Memory Limit")
            if busy {
                HStack(spacing: 10) {
                    ProgressView().tint(Desk.accentLight)
                    Text("Asking Apple for your App IDs…").font(.system(size: 17)).foregroundStyle(Desk.dim)
                }
                .accessibilityLabel("Asking Apple for your App IDs")
            }
            if let team {
                detail("Team: \(team.name) (\(team.id))")
            }
            if let appID {
                paragraph("App ID: \(appID.identifier)")
                paragraph(appIDEnabled || appID.hasIncreasedMemory
                          ? "Increased Memory Limit is on for this App ID."
                          : "Increased Memory Limit is off for this App ID.")
                if !(appIDEnabled || appID.hasIncreasedMemory) {
                    bigButton("Enable increased memory limit", hint: "Asks Apple to turn on the Increased Memory Limit capability for this App ID.", enabled: !busy) {
                        enableCapability()
                    }
                } else {
                    bigButton("Next: reinstall MacBox", hint: "Go to the pairing-file reinstall step.") {
                        step = .reinstall
                        say("Next, reinstall MacBox with your pairing file.")
                    }
                }
            }
            if !busy && appID == nil && errorText == nil {
                bigButton("Check again", hint: "Looks for the MacBox App ID again.") { checkCapability() }
            }
            if appID == nil && !busy {
                smallButton("Sign in with another Apple ID", hint: "Go back to the Apple ID sign in.") {
                    devSession = nil
                    pending = nil
                    step = .signIn
                }
            }
        }
    }

    private func checkCapability() {
        guard let s = devSession, let t = team else { return }
        busy = true
        errorText = nil
        note = nil
        appID = nil
        appIDEnabled = false
        HengeLog.log("onboarding", "app ids: looking for the MacBox App ID in team \(t.id)")
        Task {
            do {
                let ids = try await DeveloperServices.appIDs(s, team: t)
                let wanted = DeveloperServices.macBoxIdentifiers(team: t)
                var found: DevAppID?
                for w in wanted {
                    if let m = ids.first(where: { $0.identifier.caseInsensitiveCompare(w) == .orderedSame }) {
                        found = m
                        break
                    }
                }
                await MainActor.run {
                    busy = false
                    appID = found
                    if let found {
                        appIDEnabled = found.hasIncreasedMemory
                        if found.hasIncreasedMemory {
                            HengeLog.log("onboarding", "app id: \(found.identifier) already has INCREASED_MEMORY_LIMIT")
                            say("The increased memory limit is already on for \(found.identifier). Next, reinstall MacBox with your pairing file.")
                            step = .reinstall
                        } else {
                            HengeLog.log("onboarding", "app id: \(found.identifier) found, capability off")
                            say("Found \(found.identifier). The increased memory limit is off. Tap Enable increased memory limit.")
                        }
                    } else {
                        errorText = "MacBox did not find its App ID (com.andrew.macbox.\(t.id)) in this team. Install MacBox with SideStore with this Apple ID first, then tap Check again."
                        HengeLog.log("onboarding", "app id: not found in team \(t.id)")
                    }
                }
            } catch {
                await MainActor.run {
                    busy = false
                    errorText = "Could not get the App IDs. \(error.localizedDescription)"
                    HengeLog.log("onboarding", "app ids failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func enableCapability() {
        guard !busy, let s = devSession, let t = team, let a = appID else { return }
        busy = true
        errorText = nil
        note = nil
        HengeLog.log("onboarding", "enable: asking Apple to enable INCREASED_MEMORY_LIMIT for \(a.identifier)")
        Task {
            do {
                try await DeveloperServices.enableIncreasedMemory(a, team: t, session: s)
                await MainActor.run {
                    busy = false
                    appIDEnabled = true
                    HengeLog.log("onboarding", "enable: done")
                    say("The increased memory limit is on for \(a.identifier). Now reinstall MacBox with your pairing file.")
                    step = .reinstall
                }
            } catch {
                await MainActor.run {
                    busy = false
                    errorText = "Could not enable the capability. \(error.localizedDescription)"
                    HengeLog.log("onboarding", "enable failed: \(error.localizedDescription)")
                    UIAccessibility.post(notification: .announcement, argument: errorText ?? "")
                }
            }
        }
    }

    // MARK: 5. Reinstall MacBox with the pairing file

    private var reinstall: some View {
        VStack(alignment: .leading, spacing: 16) {
            title("Reinstall MacBox with your pairing file")
            paragraph("The permission reaches the app only through the provisioning profile that signs it. The running app does not change.")
            paragraph("MacBox will ask Apple for a new profile that includes Increased Memory Limit, sign this app again with it, and install the app on this iPhone through the pairing file. SideStore is not used, so SideStore cannot drop the permission when it renews the App ID.")
            paragraph(pairingReady
                      ? "Pairing file: saved. Its contents are never shown or logged."
                      : "Pairing file: not saved yet. Import your pairing file from Files. You can change it later in Settings.")
            bigButton("Import pairing file from Files", hint: "Opens the Files picker. Pick your pairing file. It is saved in the keychain and used to install MacBox again.") {
                importingPairing = true
            }
            .disabled(busy)
            if let pairingNote { detail(pairingNote) }
            bigButton("Reinstall MacBox", hint: "Turns on the capability, gets a new profile, signs MacBox with it and installs MacBox again over this app using the pairing file.", enabled: !busy && pairingReady) {
                reinstallSelf()
            }
            smallButton("Skip for now", hint: "Continues onboarding without reinstalling MacBox. You can run onboarding again from Settings.") {
                skipReinstall()
            }
            .disabled(busy)
            if busy {
                HStack(spacing: 10) {
                    ProgressView().tint(Desk.accentLight)
                    Text("Reinstalling MacBox…").font(.system(size: 17)).foregroundStyle(Desk.dim)
                }
                .accessibilityLabel("Reinstalling MacBox")
            }
            smallButton("Check the entitlement now", hint: "Reads the entitlement of this install again.") {
                step = .verify
            }
            .disabled(busy)
            detail("After the reinstall, open MacBox again. Onboarding will check the entitlement itself.")
        }
    }

    private func importPairing(from url: URL) {
        do {
            try VibePairingFileStore.importFile(from: url)
            pairingReady = VibePairingFileStore.isReady
            pairingNote = "Pairing file saved. It is used only to install MacBox again."
            HengeLog.log("onboarding", "pairing file: saved for reinstall")
            UIAccessibility.post(notification: .announcement, argument: pairingNote ?? "")
        } catch {
            pairingNote = error.localizedDescription
            HengeLog.log("onboarding", "pairing file: import failed")
            UIAccessibility.post(notification: .announcement, argument: error.localizedDescription)
        }
    }

    private func reinstallSelf() {
        guard !busy, let s = devSession, let t = team, let a = appID else { return }
        busy = true
        errorText = nil
        note = nil
        HengeLog.log("onboarding", "reinstall: start")
        Task {
            do {
                _ = try await SelfReinstall.reinstall(appID: a, team: t, session: s) { _ in }
                await MainActor.run {
                    busy = false
                    state.awaitingReinstall = true
                    HengeLog.log("onboarding", "reinstall: done")
                    say("MacBox was installed again. Close MacBox fully and open it again to check the entitlement.")
                }
            } catch {
                await MainActor.run {
                    busy = false
                    errorText = "Reinstall failed. \(error.localizedDescription)"
                    HengeLog.log("onboarding", "reinstall failed: \(error.localizedDescription)")
                    UIAccessibility.post(notification: .announcement, argument: errorText ?? "")
                }
            }
        }
    }

    private func skipReinstall() {
        guard !busy else { return }
        errorText = nil
        HengeLog.log("onboarding", "reinstall: skipped")
        step = .verify
        say("Skipped the reinstall. The running app keeps its old profile until you reinstall MacBox.")
    }

    // MARK: 6. Verify the entitlement

    private var verify: some View {
        VStack(alignment: .leading, spacing: 16) {
            title("Check the entitlement")
            if Entitlements.increasedMemory {
                paragraph("Increased Memory Limit: Yes. This install has the entitlement.")
                bigButton("Next: turn on JIT", hint: "Continue to JIT setup.") { entitlementIsOn() }
                smallButton("Skip the memory-limit step", hint: "The entitlement is already on. Goes on to JIT setup.") { entitlementIsOn() }
            } else {
                paragraph("Increased Memory Limit: No. This install still does not have the entitlement.")
                paragraph("If you reinstalled MacBox with the pairing file, close MacBox fully and open it again: a running app keeps its old profile. If you have not reinstalled yet, go back to the reinstall step.")
                bigButton("Reinstall steps", hint: "Go back to the pairing-file reinstall step.") { step = .reinstall }
                bigButton("I reinstalled and reopened MacBox", hint: "Reads the entitlement of this install again.") {
                    Entitlements.logState("onboarding-verify")
                    if Entitlements.increasedMemory {
                        entitlementIsOn()
                    } else {
                        HengeLog.log("onboarding", "verify: increased memory limit still missing")
                        say("The increased memory limit is still missing. Reinstall MacBox with your pairing file once more, try the entitlement steps again, or continue without it.")
                    }
                }
                smallButton("Try the entitlement steps again", hint: "Sign in and enable the capability again.") {
                    errorText = nil
                    pending = nil
                    step = .capability
                    if team != nil, devSession != nil { checkCapability() } else { step = .signIn }
                }
                smallButton("Continue without it", hint: "Continues to JIT and macOS without the entitlement. MacBox then gives the Mac less memory and skips a frame when memory is low.") {
                    HengeLog.log("onboarding", "verify: continue without the increased memory limit")
                    step = .jit
                    say("Continuing without the increased memory limit. MacBox gives the Mac less memory and skips a frame when memory is low.")
                }
                detail("The Diagnostics section in Settings has the entitlement checker at any time: it shows Increased Memory Limit, Extended Virtual Addressing, the memory limit at launch and JIT.")
            }
        }
    }

    private func entitlementIsOn() {
        state.done = true
        state.awaitingReinstall = false
        Entitlements.logState("onboarding-entitlement-on")
        HengeLog.log("onboarding", "entitlement: increased memory limit is on")
        step = .jit
        say("The increased memory limit is on. Next, turn on JIT.")
    }

    // MARK: 7. JIT

    private var jitStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            title("Turn on JIT")
            paragraph("The Mac needs JIT: iOS gives it only with a debugger attached. Set up JIT and its pairing file if MacBox asks for one.")
            paragraph("JIT: \(mac.jitReady ? "On" : (jit.starting ? "Starting" : "Off")).")
            bigButton(mac.jitReady ? "JIT is on" : "Set up JIT", hint: "Opens the JIT setup. Choose how this iPhone gets JIT and its pairing file.", enabled: !mac.jitReady) {
                jit.showSetup = true
            }
            if mac.jitReady {
                bigButton("Next: install macOS", hint: "Continue to the macOS install.") { step = .install }
            } else {
                detail("The Next button shows when JIT is on. The JIT setup screen shows each step it needs: a pairing file, LocalDevVPN or StikDebug. You can come back to this step after the JIT setup closes.")
                bigButton("Check JIT again", hint: "Reads the JIT state again.") {
                    jit.refreshPairingStatus()
                    jit.objectWillChange.send()
                    say(mac.jitReady ? "JIT is on." : "JIT is still off.")
                }
            }
        }
    }

    // MARK: 8. macOS

    private var installStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            title("Install macOS")
            if mac.hasMachine {
                paragraph("A Mac is already installed. You can go on to start it, or install another Mac.")
                bigButton("Next: start the Mac", hint: "Continue to Start Mac.") { step = .startMac }
            } else {
                paragraph("Download and install macOS on this iPhone. Keep MacBox open while it downloads. This can take a while.")
                bigButton("Install macOS", hint: "Opens the macOS installer.") { showInstall = true }
                detail("The Next button shows when a Mac is installed.")
            }
        }
    }

    // MARK: 9. Start Mac

    private var startStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            title("Start the Mac")
            paragraph("Mac status: \(mac.macStatusText)")
            if let error = mac.errorNote { message(error, color: Desk.bad) }
            if mac.vmState == 0 || mac.vmState == 2 {
                bigButton("Start Mac", hint: "Starts the Mac.") { mac.startMac() }
            }
            detail("You set up and drive the Mac yourself on the Mac tab: the live Mac screen is also the trackpad, and the Mac keys, text box and Press Return are there.")
            bigButton("Finish", hint: "Closes onboarding. You can run it again from Settings.") { finish() }
        }
    }
}
