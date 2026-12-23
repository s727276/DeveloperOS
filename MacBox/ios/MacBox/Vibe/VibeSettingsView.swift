import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// VoiceOver-friendly setup: the Mac, the Mac account, Apple ID, keys, trackpad, web remote, JIT and macOS install.
struct VibeSettingsView: View {
    @ObservedObject var session: VibeSession
    @ObservedObject private var jit = JITCoordinator.shared
    @ObservedObject private var keepAwake = VibeKeepAwake.shared
    @ObservedObject private var remote = VibeWebRemote.shared
    @ObservedObject private var vault = VibeVault.shared

    @State private var macPassword = ""
    @State private var macNote: String?
    @State private var pairingNote: String?
    @State private var showInstall = false
    @State private var importingPairing = false
    @State private var importingReinstallPairing = false
    @State private var reinstallPairingNote: String?
    @State private var keepAwakeOn = VibeSettings.keepAwake
    @State private var webRemoteOn = VibeSettings.webRemoteOn
    @State private var webPIN = VibeSettings.webPIN
    @State private var keepNote: String?
    @State private var webNote: String?
    @State private var returnLineBreakOn = VibeSettings.returnSendsLineBreak
    @State private var returnKeyNote: String?
    @State private var trackpadColorName = VibeSettings.trackpadColorName
    @State private var appleIDField = ""
    @State private var applePasswordField = ""
    @State private var appleCodeField = ""
    @State private var appleNote: String?
    @State private var setupFullNameField = ""
    @State private var setupAccountNameField = ""
    @State private var setupPasswordField = ""
    @State private var setupAccountNote: String?
    @State private var setupLanguage = VibeSettings.setupLanguage
    @State private var setupRegion = VibeSettings.setupRegion
    @State private var proximityLockOn = VibeSettings.proximityLockOn
    @State private var entitlementNote: String?
    @State private var entitlementCheck = 0
    @State private var anisetteServerField = AnisetteSettings.server
    @State private var anisettePreferOnDevice = AnisetteSettings.preferOnDevice
    @State private var anisetteNote: String?

    private var macPasswordSaved: Bool { VibeSettings.hasMacPassword }
    private var appleIDSaved: Bool { VibeSettings.hasAppleID }
    private var applePasswordSaved: Bool { VibeSettings.hasApplePassword }
    private var setupFullNameSaved: Bool { !VibeSettings.setupFullName.isEmpty }
    private var setupAccountNameSaved: Bool { !VibeSettings.setupAccountName.isEmpty }
    private var setupPasswordSaved: Bool { VibeSettings.hasSetupPassword }

    var body: some View {
        NavigationStack {
            Form {
                macSection
                appleIDSection
                setupAccountSection
                lidLockSection
                macKeyboardSection
                trackpadSection
                keepAwakeSection
                webRemoteSection
                vaultSection
                jitSection
                reinstallPairingSection
                anisetteSection
                diagnosticsSection
                aboutSection
                creditsSection
            }
            .scrollContentBackground(.hidden)
            .background(Desk.page.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Desk.tabBar, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .tint(Desk.accentLight)
            .onAppear { reload() }
            .sheet(isPresented: $showInstall) { InstallView() }
            .fileImporter(isPresented: $importingPairing, allowedContentTypes: [.propertyList, .data]) { result in
                switch result {
                case .success(let url):
                    jit.importPairingFile(url)
                    if let error = jit.error {
                        pairingNote = error
                    } else {
                        pairingNote = "Pairing file saved in protected keychain storage. Its contents are never shown or logged."
                    }
                case .failure(let failure):
                    pairingNote = "The pairing file was not imported: \(failure.localizedDescription)"
                }
                if let pairingNote { UIAccessibility.post(notification: .announcement, argument: pairingNote) }
            }
            .fileImporter(isPresented: $importingReinstallPairing, allowedContentTypes: [.propertyList, .data]) { result in
                switch result {
                case .success(let url):
                    do {
                        try VibePairingFileStore.importFile(from: url)
                        reinstallPairingNote = "Pairing file saved. It is used to install MacBox again."
                        HengeLog.log("onboarding", "pairing file: saved for reinstall")
                    } catch {
                        reinstallPairingNote = error.localizedDescription
                        HengeLog.log("onboarding", "pairing file: import failed")
                    }
                case .failure(let failure):
                    reinstallPairingNote = "The pairing file was not imported: \(failure.localizedDescription)"
                }
                if let reinstallPairingNote { UIAccessibility.post(notification: .announcement, argument: reinstallPairingNote) }
            }
        }
    }

    // MARK: MacBox reinstall pairing file

    private var reinstallPairingSection: some View {
        Section {
            LabeledContent("Pairing file for MacBox reinstall", value: VibePairingFileStore.isReady ? "Saved" : "None")
                .accessibilityLabel("Pairing file for MacBox reinstall: \(VibePairingFileStore.isReady ? "saved" : "none")")
            Button(VibePairingFileStore.isReady ? "Replace pairing file from Files" : "Import pairing file from Files") { importingReinstallPairing = true }
                .font(.body.weight(.semibold))
                .foregroundStyle(Desk.accentLight)
                .accessibilityLabel(VibePairingFileStore.isReady ? "Replace pairing file for MacBox reinstall" : "Import pairing file for MacBox reinstall")
                .accessibilityHint("Opens the Files picker. Pick your pairing file. MacBox uses it to install MacBox again with a new signing profile, without SideStore.")
            if let reinstallPairingNote {
                Text(reinstallPairingNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(reinstallPairingNote)
            }
            Text("MacBox uses this pairing file to sign itself with a new profile and install itself again, so Increased Memory Limit stays on. Its contents stay in this app's protected keychain storage and are never shown or logged.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("MacBox reinstall").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    // MARK: Mac

    private var macSection: some View {
        Section {
            LabeledContent("Mac", value: session.macStatusText)
                .accessibilityLabel("Mac status: \(session.macStatusText)")
            Text(session.macStatusDetail)
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            if let error = session.errorNote {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Desk.bad)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if session.hasMachine {
                HStack(spacing: 10) {
                    if session.vmState == 0 || session.vmState == 2 {
                        Button("Start Mac") { session.startMac() }
                            .buttonStyle(VibeButtonStyle(compact: true))
                            .accessibilityHint("Starts the hidden Mac.")
                    } else {
                        Button("Set up Mac helper") { session.setUpMacHelper() }
                            .buttonStyle(VibeButtonStyle(compact: true))
                            .accessibilityHint("Opens Terminal in the Mac and types the helper setup command. Use it once after you finish Setup Assistant or reach the desktop.")
                        Button("Stop Mac") { session.stopMac() }
                            .buttonStyle(VibeButtonStyle(compact: true))
                            .accessibilityHint("Stops the hidden Mac.")
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 4, trailing: 0))
            }
            SecureField(macPasswordSaved ? "New Mac password, leave empty to keep the saved one" : "Mac login password (optional)", text: $macPassword)
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body)
                .accessibilityLabel("Mac login password")
                .accessibilityHint(macPasswordSaved ? "A Mac password is saved. Type a new one only to replace it." : "Optional. Used to sign in at the Mac login window and for sudo installs. Stored in the keychain.")
            LabeledContent("Mac password", value: macPasswordSaved ? "Saved in keychain" : "Not set")
                .accessibilityLabel("Mac password status: \(macPasswordSaved ? "saved in keychain" : "not set")")
            Button("Save Mac password") { saveMacPassword() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .accessibilityHint("Saves the Mac login password on this phone.")
            if macPasswordSaved {
                Button("Remove saved Mac password", role: .destructive) { removeMacPassword() }
                    .font(.body.weight(.semibold))
                    .accessibilityHint("Deletes the Mac password from the keychain.")
            }
            if let macNote {
                Text(macNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .accessibilityLabel(macNote)
            }
            Button(session.hasMachine ? "Install another Mac" : "Install macOS") { showInstall = true }
                .font(.body.weight(.semibold))
                .foregroundStyle(Desk.accentLight)
                .accessibilityHint("Opens the macOS installer. This needs JIT and a large download.")
            Text("Optional password. Stored in this phone's keychain. MacBox uses it for sudo installs and as the default password for the Mac account below. The app never types it into the Mac by itself.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Hidden Mac").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    // MARK: Apple ID

    private var appleIDSection: some View {
        Section {
            Text("Optional. For Xcode, the App Store and iCloud sign-in on the Mac. Your Apple ID and password stay in this iPhone's keychain. The app types them into the Mac as keyboard input. No AI is used.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            TextField(appleIDSaved ? "New Apple ID (leave empty to keep the saved one)" : "Apple ID (email address)", text: $appleIDField)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body)
                .accessibilityLabel("Apple ID")
                .accessibilityHint("The email address for your Apple Account. Stored in the keychain.")
            SecureField(applePasswordSaved ? "New Apple ID password (leave empty to keep the saved one)" : "Apple ID password", text: $applePasswordField)
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body)
                .accessibilityLabel("Apple ID password")
                .accessibilityHint(applePasswordSaved ? "A password is saved. Type a new one only to replace it." : "Used to sign in to Xcode, the App Store and iCloud on the Mac. Stored in the keychain and typed into the Mac as keyboard input.")
            LabeledContent("Apple ID", value: appleIDSaved ? "Saved in keychain" : "Not set")
                .accessibilityLabel("Apple ID status: \(appleIDSaved ? "saved in keychain" : "not set")")
            LabeledContent("Apple ID password", value: applePasswordSaved ? "Saved in keychain" : "Not set")
                .accessibilityLabel("Apple ID password status: \(applePasswordSaved ? "saved in keychain" : "not set")")
            Button("Save Apple ID") { saveAppleID() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .accessibilityHint("Saves your Apple ID and password in the keychain on this phone.")
            if appleIDSaved || applePasswordSaved {
                Button("Remove saved Apple ID", role: .destructive) { removeAppleID() }
                    .font(.body.weight(.semibold))
                    .accessibilityHint("Deletes the Apple ID, password and two-factor code from the keychain.")
            }
            Button("Fill Apple ID sign-in in the Mac") { fillAppleSignIn() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .accessibilityHint("Open the sign-in window on the Mac, then double tap here. Types your Apple ID and password from the keychain as keyboard input, then presses Return.")
            ForEach(VibeAppleID.Place.allCases) { place in
                Button(place.title) { signInTo(place) }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .listRowBackground(Color.clear)
                    .accessibilityLabel(place.title)
                    .accessibilityHint("Opens the \(place.placeName) sign-in on the Mac, then types your saved Apple ID and password. If a two-factor code is saved, types it too. The password stays in the keychain and is never shown or logged.")
            }
            SecureField("Two-factor code", text: $appleCodeField)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.body)
                .accessibilityLabel("Two-factor code")
                .accessibilityHint("The six-digit code Apple sends when you sign in. Save it so a sign-in button fills it when the Mac asks, or type it into the Mac.")
            Button("Save two-factor code") { saveAppleCode() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .accessibilityHint("Saves the two-factor code in the keychain so the sign-in buttons fill it when the Mac asks for it.")
            Button("Type two-factor code in the Mac") { typeAppleCode() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
                .accessibilityHint("Types the two-factor code into the focused field on the Mac. Use it for Xcode, the App Store or iCloud.")
            if let appleNote {
                Text(appleNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(appleNote)
            }
        } header: {
            Text("Apple ID").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    // MARK: Lid lock

    // MARK: Mac account

    private var setupAccountSection: some View {
        Section {
            Text("The account for the Mac that MacBox installs. These details stay in this iPhone's keychain. The password is never shown in logs, replies or errors, and the account setup does not use any AI.\nMacBox never sets up the Mac for you. Start Mac starts the Mac at Setup Assistant or the login window, and you set up and drive the Mac yourself with the Mac keys, trackpad or web remote. The app never reads, describes or clicks Setup Assistant.\nIf you want to skip Setup Assistant, tap Set up the Mac account and skip Setup Assistant. It stops the Mac if it is running, boots its disk once in single-user mode, creates this account, sets the password and automatic sign-in, writes the language and region, and writes the macOS setup-done flag (.AppleSetupDone), so the Mac restarts at the desktop as this user. It runs only when you tap the button; Start Mac never runs it. Language is English and region is United States unless you change them below. Apple ID sign-in, Siri, analytics, location, FileVault and Screen Time are skipped. If the Mac disk is already set up, nothing is changed.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            TextField(setupFullNameSaved ? "New full name (leave empty to keep the saved one)" : "Full name", text: $setupFullNameField)
                .textContentType(.name)
                .font(.body)
                .accessibilityLabel("Mac account full name")
                .accessibilityHint("Your full name for the Mac computer account. Stored in the keychain.")
            TextField(setupAccountNameSaved ? "New account name (leave empty to keep the saved one)" : "Account name", text: $setupAccountNameField)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body)
                .accessibilityLabel("Mac account name")
                .accessibilityHint("The short account name for the Mac computer account, for example andrew. Stored in the keychain.")
            SecureField(setupPasswordSaved ? "New account password (leave empty to keep the saved one)" : "Mac account password", text: $setupPasswordField)
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body)
                .accessibilityLabel("Mac account password")
                .accessibilityHint(setupPasswordSaved ? "A password is saved. Type a new one only to replace it." : "Used to create the Mac computer account at the first start. Stored in the keychain and never shown in logs, replies or errors.")
            LabeledContent("Full name", value: setupFullNameSaved ? "Saved in keychain" : "Not set")
                .accessibilityLabel("Mac account full name status: \(setupFullNameSaved ? "saved in keychain" : "not set")")
            LabeledContent("Account name", value: setupAccountNameSaved ? "Saved in keychain" : "Not set")
                .accessibilityLabel("Mac account name status: \(setupAccountNameSaved ? "saved in keychain" : "not set")")
            LabeledContent("Account password", value: setupPasswordSaved ? "Saved in keychain" : "Not set")
                .accessibilityLabel("Mac account password status: \(setupPasswordSaved ? "saved in keychain" : "not set")")
            Picker("Language", selection: Binding(get: { setupLanguage }, set: { setSetupLanguage($0) })) {
                ForEach(VibeMacLanguage.all) { language in
                    Text(language.title).tag(language.title)
                }
            }
            .accessibilityLabel("Mac language")
            .accessibilityHint("The language for the Mac at its first start. English by default.")
            Picker("Region", selection: Binding(get: { setupRegion }, set: { setSetupRegion($0) })) {
                ForEach(VibeMacRegion.all) { region in
                    Text(region.title).tag(region.title)
                }
            }
            .accessibilityLabel("Mac region")
            .accessibilityHint("The region for the Mac at its first start. United States by default.")
            Text("Mac language \(setupLanguage). Region \(setupRegion). These two choices are saved on this iPhone, used when MacBox creates the Mac account, and kept by the Mac helper after that.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Button("Save Mac account") { saveSetupAccount() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .accessibilityLabel("Save Mac account")
                .accessibilityHint("Saves your full name, account name and password in the keychain. The password is also used as the Mac password.")
            if setupFullNameSaved || setupAccountNameSaved || setupPasswordSaved {
                Button("Remove saved Mac account", role: .destructive) { removeSetupAccount() }
                    .font(.body.weight(.semibold))
                    .accessibilityLabel("Remove saved Mac account")
                    .accessibilityHint("Deletes the saved full name, account name and password from the keychain.")
            }
            Button("Set up the Mac account and skip Setup Assistant") { setUpMacAccountNow() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .accessibilityLabel("Set up the Mac account and skip Setup Assistant")
                .accessibilityHint("Runs only when you tap this button. Stops the Mac if it is running, creates your saved Mac account, writes the setup-done flag, and restarts the Mac at the desktop. Nothing is typed into Setup Assistant, and the password stays in the keychain and inside macOS.")
            if let setupAccountNote {
                Text(setupAccountNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(setupAccountNote)
            }
        } header: {
            Text("Mac account").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    private func setSetupLanguage(_ value: String) {
        setupLanguage = value
        VibeSettings.setupLanguage = value
        let line = "Mac language set to \(value)."
        setupAccountNote = line
        UIAccessibility.post(notification: .announcement, argument: line)
    }

    private func setSetupRegion(_ value: String) {
        setupRegion = value
        VibeSettings.setupRegion = value
        let line = "Mac region set to \(value)."
        setupAccountNote = line
        UIAccessibility.post(notification: .announcement, argument: line)
    }

    private func saveSetupAccount() {
        let name = setupFullNameField.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = setupAccountNameField.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = setupPasswordField
        if !name.isEmpty || !account.isEmpty || !password.isEmpty {
            VibeSettings.saveSetupAccount(fullName: name, accountName: account, password: password)
        }
        setupFullNameField = ""
        setupAccountNameField = ""
        setupPasswordField = ""
        if VibeSettings.hasSetupAccount {
            setupAccountNote = "Mac account saved in the keychain. The password is also the Mac password."
        } else {
            var missing: [String] = []
            if !setupFullNameSaved { missing.append("full name") }
            if !setupAccountNameSaved { missing.append("account name") }
            if !setupPasswordSaved { missing.append("password") }
            setupAccountNote = "Still needed: \(missing.joined(separator: ", "))."
        }
        UIAccessibility.post(notification: .announcement, argument: setupAccountNote)
    }

    private func removeSetupAccount() {
        VibeSettings.removeSetupAccount()
        setupFullNameField = ""
        setupAccountNameField = ""
        setupPasswordField = ""
        setupAccountNote = "Saved Mac account removed."
        UIAccessibility.post(notification: .announcement, argument: setupAccountNote)
    }

    /// Runs the single-user account setup from Settings and restarts the Mac normally. It runs
    /// only when the user taps the button. The returned line is short, never holds the password
    /// and is spoken by VoiceOver.
    private func setUpMacAccountNow() {
        Task { @MainActor in
            let line = await session.setUpMacAccountAndRestart()
            setupAccountNote = line
            UIAccessibility.post(notification: .announcement, argument: line)
        }
    }

    private var lidLockSection: some View {
        Section {
            Toggle("Lid lock with proximity sensor", isOn: Binding(get: { proximityLockOn }, set: { setProximityLock($0) }))
                .font(.body.weight(.semibold))
                .accessibilityLabel("Lid lock with proximity sensor")
                .accessibilityHint("When on, covering the iPhone proximity sensor locks the Mac, like closing a MacBook lid.")
            Text(proximityLockOn
                 ? "Lid lock is on. Cover the top of the iPhone to lock the Mac. Uncovering the sensor does not unlock the Mac."
                 : "Lid lock is off. Covering the proximity sensor does not lock the Mac.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Lid lock").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    // MARK: Mac keyboard

    private var macKeyboardSection: some View {
        Section {
            Toggle("Return key sends line breaks", isOn: Binding(get: { returnLineBreakOn }, set: { setReturnLineBreak($0) }))
                .font(.body.weight(.semibold))
                .accessibilityLabel("Return key sends line breaks")
                .accessibilityHint("On by default. When on, the Return key types your text into the Mac, then presses Return once. When off, the Return key types your text with no Return.")
            Text(returnLineBreakOn
                 ? "Return sends a line break in the Mac. No new line added to your text."
                 : "Return sends your text to the Mac with no line break. Press the Return key in the key row yourself when you want one.")
                .font(.footnote)
                .foregroundStyle(Desk.text)
                .fixedSize(horizontal: false, vertical: true)
            Text("On the Mac keyboard, the Type key always sends your text with no Return. The Return key sends your text, then presses Return once when this switch is on. On the iPad web remote page, the Type button follows this switch, and the page has its own Return button. The text box clears after each.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            if let returnKeyNote {
                Text(returnKeyNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(returnKeyNote)
            }
        } header: {
            Text("Mac keyboard").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    // MARK: Trackpad color

    private var trackpadSection: some View {
        Section {
            Picker("Trackpad color", selection: Binding(get: { trackpadColorName }, set: { setTrackpadColor($0) })) {
                ForEach(VibeTrackpadColor.all) { item in
                    Text(item.title).tag(item.title)
                }
            }
            .accessibilityLabel("Trackpad color")
            .accessibilityHint("The color of the Mac screen surface and its border on the Mac tab. The Mac screen is also the trackpad. Changes at once and is saved.")
            Text("The Mac screen on the Mac tab uses \(trackpadColorName) around the live Mac picture. The Mac screen is the trackpad. VoiceOver reads it as Mac screen trackpad and speaks this color name, so it works without seeing the color.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Trackpad").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    // MARK: Keep awake

    private var keepAwakeSection: some View {
        Section {
            Toggle("Keep the Mac running when the phone is locked", isOn: Binding(get: { keepAwakeOn }, set: { setKeepAwake($0) }))
                .font(.body.weight(.semibold))
                .accessibilityLabel("Keep the Mac running when the phone is locked")
                .accessibilityHint("When on, a silent audio loop keeps the app alive after you lock this iPhone.")
            Text(keepAwake.playing
                 ? "Keep awake is on. A silent audio loop is playing. When you lock this iPhone, the Mac keeps running and the web remote stays reachable."
                 : "Keep awake is \(keepAwakeOn ? "on" : "off"). When you lock this iPhone, \(keepAwakeOn ? "the Mac keeps running and the web remote stays reachable." : "iOS may pause the Mac and the web remote.") The silent loop plays only while the Mac runs.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            if let keepNote {
                Text(keepNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(keepNote)
            }
            Text("This uses the audio background mode the app already declares. Silent playback stops when the Mac is off.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Keep awake").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    // MARK: Web remote

    private var webRemoteSection: some View {
        Section {
            Toggle("Web remote on the local network", isOn: Binding(get: { webRemoteOn }, set: { setWebRemote($0) }))
                .font(.body.weight(.semibold))
                .accessibilityLabel("Web remote on the local network")
                .accessibilityHint("Serves a small web page on this iPhone's Wi-Fi address for iPad Safari.")
            if webRemoteOn {
                LabeledContent("Address", value: remote.address ?? "Not on Wi-Fi")
                    .accessibilityLabel("Web remote address: \(remote.address ?? "not on Wi-Fi")")
                if let address = remote.address {
                    Button("Copy address") { copyAddress(address) }
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Desk.accentLight)
                        .accessibilityLabel("Copy web remote address")
                        .accessibilityHint("Copies the web remote address to the clipboard and speaks it.")
                }
                Text(remote.statusLine)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Desk.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(remote.statusLine)
                LabeledContent("PIN", value: VibeSettings.webPIN.isEmpty ? "Not set" : VibeSettings.webPIN)
                    .accessibilityLabel("Web remote PIN: \(VibeSettings.webPIN.isEmpty ? "not set" : VibeSettings.webPIN.map { String($0) }.joined(separator: " "))")
                TextField("New web remote PIN", text: $webPIN)
                    .keyboardType(.numberPad)
                    .font(.body)
                    .accessibilityLabel("New web remote PIN")
                    .accessibilityHint("Four to eight digits. The iPad page asks for it once and keeps it in a cookie.")
                Button("Save PIN") { saveWebPIN() }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .accessibilityHint("Saves the web remote PIN on this phone.")
                Text("The page is a full Mac remote. It has a big Mac trackpad with a Mac VoiceOver key, a Command, Option, Control and Shift key that stay on for the next key, a text box with Type and Return, Esc, Tab, Delete and the arrow keys, plus the live Mac screen, its text and its options. Mac sound and Mac VoiceOver speech play on the page when you tap Play Mac sound there; they play on this iPhone too. The trackpad's own touches are reliable with iPad VoiceOver off. With iPad VoiceOver on, Safari uses those swipes for VoiceOver, so use the page's VoiceOver pad buttons, keys and screen text buttons instead. The page says plainly when it loses the iPhone.")
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)
                if let webNote {
                    Text(webNote)
                        .font(.footnote)
                        .foregroundStyle(Desk.good)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(webNote)
                }
            } else if let webNote {
                Text(webNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(webNote)
            }
            Text("The web remote listens only on this iPhone's Wi-Fi address, never on the open internet. Every visit needs the PIN. Both devices must be on the same Wi-Fi network. Turn on Keep awake if the phone will be locked.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Web remote").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    // MARK: iPad vault

    private var vaultSection: some View {
        Section {
            Text(vault.iphoneFreeLine)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Desk.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(vault.iphoneFreeLine)
            Text(vault.ipadFreeLine)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Desk.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(vault.ipadFreeLine)
            Text(vault.vaultLine)
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(vault.vaultLine)
            Text(vault.pageLine)
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(vault.pageLine)
            Text("In the Projects tab, use Move to iPad vault and Bring back from iPad vault for projects, built IPAs, snapshots and files in the shared folder. A move copies the file to the iPad page, checks the copy, then removes the iPhone copy to free space. The Mac's own disk always stays on this iPhone.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("iPad vault").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    // MARK: JIT

    private var jitSection: some View {
        Section {
            LabeledContent("JIT", value: session.jitReady ? "On" : (jit.starting ? "Starting" : "Off"))
                .accessibilityLabel("JIT status: \(session.jitReady ? "on" : (jit.starting ? "starting" : "off"))")
            if jit.starting || jit.busy, let line = jit.status {
                Text(line)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Desk.accentLight)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(line)
            }
            Button("Set up JIT") { jit.showSetup = true }
                .font(.body.weight(.semibold))
                .foregroundStyle(Desk.accentLight)
                .accessibilityHint("Opens the JIT setup screen. MacBox uses the same JIT methods as Henge.")
            LabeledContent("Saved pairing file", value: jit.pairingSource == .imported ? "Imported" : jit.pairingSource == .onDevice ? "Paired on this iPhone" : "None")
                .accessibilityLabel("Saved pairing file: \(jit.pairingSource == .imported ? "imported" : jit.pairingSource == .onDevice ? "paired on this iPhone" : "none")")
            Button("Import pairing file from Files") { importingPairing = true }
                .font(.body.weight(.semibold))
                .foregroundStyle(Desk.accentLight)
                .accessibilityHint("Opens the Files picker. Pick an existing pairing file. It is stored in protected keychain storage and used by the built-in JIT helper instead of making a new pairing.")
            if let pairingNote {
                Text(pairingNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("The pairing file is stored in this app's protected keychain storage. Its contents are never shown or logged. It goes only to the built-in JIT helper. If the saved pairing fails, the app speaks a clear error and falls back to Henge's normal StikJIT path with StikDebug.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text("The Mac needs JIT, as Henge does. Use StikDebug, StikJIT, or the other methods in the JIT setup screen.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("JIT").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    // MARK: Anisette

    private var anisetteSection: some View {
        Section {
            Text("Apple ID sign-in uses an anisette server. MacBox starts with SideStore's public server. On-device anisette is off in this build because Apple's AuthKit crashed the sign-in.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent("SideStore account file", value: SideConfImport.statusText)
                .accessibilityLabel("SideStore account file: \(SideConfImport.statusText)")
            SideConfImportButton(title: "Import SideStore account (.sideconf)") { summary in
                anisetteNote = summary.message
                UIAccessibility.post(notification: .announcement, argument: summary.message)
            }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
            Text("The file has the Apple ID, certificate/private key, and anisette identity. It has no team ID, session token or provisioning profile. Sign in still gets those from Apple.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent("Current anisette server", value: AnisetteSettings.server)
                .accessibilityLabel("Current anisette server: \(AnisetteSettings.server)")
            TextField("Anisette server", text: $anisetteServerField)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body)
                .accessibilityLabel("Anisette server")
                .accessibilityHint("The web address of the anisette server. Type a new address and tap Save anisette server.")
            Button("Save anisette server") { saveAnisetteServer() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .accessibilityLabel("Save anisette server")
                .accessibilityHint("Saves the anisette server address for Apple ID sign-in.")
            Button("Use default anisette server") { useDefaultAnisetteServer() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
                .accessibilityLabel("Use default anisette server")
                .accessibilityHint("Sets the anisette server back to \(AnisetteSettings.defaultServer).")
            Toggle("Prefer on-device anisette", isOn: $anisettePreferOnDevice)
                .accessibilityLabel("Prefer on-device anisette")
                .accessibilityHint("Off by default. On-device anisette is turned off in this build. MacBox uses the anisette server.")
                .onChange(of: anisettePreferOnDevice) { _, on in
                    AnisetteSettings.preferOnDevice = on
                    HengeLog.log("onboarding", "anisette: prefer on-device \(on ? "yes" : "no") (server is still used in this build)")
                }
            if let anisetteNote {
                Text(anisetteNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(anisetteNote)
            }
        } header: {
            Text("Anisette").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    private func saveAnisetteServer() {
        let raw = anisetteServerField.trimmingCharacters(in: .whitespacesAndNewlines)
        AnisetteSettings.server = raw
        anisetteServerField = AnisetteSettings.server
        anisetteNote = "Anisette server saved: \(AnisetteSettings.server)"
        HengeLog.log("onboarding", "anisette: server saved")
        UIAccessibility.post(notification: .announcement, argument: anisetteNote)
    }

    private func useDefaultAnisetteServer() {
        AnisetteSettings.server = AnisetteSettings.defaultServer
        anisetteServerField = AnisetteSettings.server
        anisettePreferOnDevice = false
        AnisetteSettings.preferOnDevice = false
        anisetteNote = "Anisette server set to the default: \(AnisetteSettings.server)"
        HengeLog.log("onboarding", "anisette: default server restored")
        UIAccessibility.post(notification: .announcement, argument: anisetteNote)
    }

    // MARK: Diagnostics

    /// Reads again on each use; bumping `entitlementCheck` makes the section redraw.
    private var diagnosis: Entitlements.Snapshot {
        _ = entitlementCheck
        return Entitlements.snapshot()
    }

    private var diagnosticsSection: some View {
        Section {
            Text("Entitlement checker. It shows what iOS gave this install, not what the app asked for.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent("Increased memory limit", value: diagnosis.increasedMemory ? "Yes" : "No")
                .accessibilityLabel("Increased memory limit: \(diagnosis.increasedMemory ? "Yes" : "No")")
            LabeledContent("Extended virtual addressing", value: diagnosis.extendedAddressing ? "On" : "Off")
                .accessibilityLabel("Extended virtual addressing: \(diagnosis.extendedAddressing ? "On" : "Off")")
            LabeledContent("Memory limit at launch", value: diagnosis.memoryLimitText)
                .accessibilityLabel("Memory limit at launch: \(diagnosis.memoryLimitText)")
            LabeledContent("JIT", value: session.jitReady ? "On" : (jit.starting ? "Starting" : "Off"))
                .accessibilityLabel("JIT: \(session.jitReady ? "On" : (jit.starting ? "Starting" : "Off"))")
            LabeledContent("Skipped frames when memory is low", value: diagnosis.lowMemorySkip ? "On" : "Off")
                .accessibilityLabel("Skipped frames when memory is low: \(diagnosis.lowMemorySkip ? "On" : "Off")")
            Text(Entitlements.explanation)
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Entitlements.explanation)
            Button("Check entitlements again") { checkEntitlements() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .accessibilityLabel("Check entitlements again")
                .accessibilityHint("Reads the entitlements of this install again, shows them and writes the result to the log.")
            if let entitlementNote {
                Text(entitlementNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(entitlementNote)
            }
            Button("Run onboarding again") { OnboardingState.shared.restart() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .accessibilityLabel("Run onboarding again")
                .accessibilityHint("Opens the first-run onboarding again: Apple ID sign in, the increased memory limit capability, the SideStore reinstall, JIT and macOS.")
            Text("Onboarding runs on the first launch. It signs in to your Apple ID on this iPhone, turns on Increased Memory Limit for the MacBox App ID, and asks you to reinstall from SideStore, then goes on to JIT and macOS. This button runs it again.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Diagnostics").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    private func checkEntitlements() {
        entitlementCheck += 1
        Entitlements.logState("entitlement-check")
        let s = diagnosis
        let jitText = session.jitReady ? "On" : (jit.starting ? "Starting" : "Off")
        let line = "Increased memory limit: \(s.increasedMemory ? "Yes" : "No"). Extended virtual addressing: \(s.extendedAddressing ? "On" : "Off"). Memory limit at launch: \(s.memoryLimitText). JIT: \(jitText). Skipped frames when memory is low: \(s.lowMemorySkip ? "On" : "Off")."
        entitlementNote = line
        UIAccessibility.post(notification: .announcement, argument: line)
    }

    // MARK: About

    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: "1.0.0")
            Text("MacBox — A real macOS environment for blind users on iPhone.")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Desk.text)
                .fixedSize(horizontal: false, vertical: true)
            Text("MacBox is a fork of Henge by Leviidev, under GPL-2.0-or-later. It keeps Henge's emulator engine, JIT setup and macOS install flow, and has no chat and no AI.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Link("Source code on GitHub", destination: URL(string: "https://github.com/s727276/DeveloperOS")!)
                .font(.body.weight(.semibold))
                .accessibilityHint("Opens the source code repository in a browser.")
        } header: {
            Text("About").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    private var creditsSection: some View {
        Section {
            Text("Developer: Andrew · AI assistant that helped build this app: Freebuff AI")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Developer: Andrew. AI assistant that helped build this app: Freebuff AI.")
        }
        .listRowBackground(Color.clear)
    }

    // MARK: Actions

    private func reload() {
        macPassword = ""
        macNote = nil
        pairingNote = nil
        anisetteServerField = AnisetteSettings.server
        anisettePreferOnDevice = AnisetteSettings.preferOnDevice
        keepAwakeOn = VibeSettings.keepAwake
        webRemoteOn = VibeSettings.webRemoteOn
        webPIN = VibeSettings.webPIN
        keepNote = nil
        webNote = nil
        setupLanguage = VibeSettings.setupLanguage
        setupRegion = VibeSettings.setupRegion
        setupAccountNote = nil
        returnLineBreakOn = VibeSettings.returnSendsLineBreak
        returnKeyNote = nil
        trackpadColorName = VibeSettings.trackpadColorName
        appleIDField = ""
        applePasswordField = ""
        appleCodeField = ""
        appleNote = nil
        proximityLockOn = VibeSettings.proximityLockOn
        entitlementNote = nil
        entitlementCheck += 1
    }

    private func setReturnLineBreak(_ on: Bool) {
        returnLineBreakOn = on
        VibeSettings.returnSendsLineBreak = on
        let line = on
            ? "Return sends a line break in the Mac. No new line added to your text."
            : "Return sends your text to the Mac with no line break."
        returnKeyNote = line
        UIAccessibility.post(notification: .announcement, argument: line)
    }

    private func setTrackpadColor(_ name: String) {
        trackpadColorName = VibeTrackpadColor.named(name).title
        VibeSettings.trackpadColorName = trackpadColorName
        let line = "Trackpad color set to \(trackpadColorName). The Mac screen on the Mac tab now shows this color."
        UIAccessibility.post(notification: .announcement, argument: line)
    }

    // MARK: Keep awake and web remote

    private func setKeepAwake(_ on: Bool) {
        keepAwakeOn = on
        VibeKeepAwake.shared.setEnabled(on)
        let line = on
            ? "Keep awake on. When you lock this iPhone, the Mac keeps running and the web remote stays reachable."
            : "Keep awake off. When you lock this iPhone, iOS may pause the Mac and the web remote."
        keepNote = line
        UIAccessibility.post(notification: .announcement, argument: line)
    }

    private func setWebRemote(_ on: Bool) {
        webRemoteOn = on
        webNote = nil
        if on {
            if VibeSettings.webPIN.count < 4 {
                VibeSettings.webPIN = String(format: "%06d", Int.random(in: 0...999999))
                webPIN = VibeSettings.webPIN
            }
            remote.setEnabled(true)
            Task { @MainActor in
                var waited = 0
                while waited < 40 && remote.statusLine == "Web remote is off." {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    waited += 1
                }
                let line = remote.statusLine
                webNote = line
                UIAccessibility.post(notification: .announcement, argument: line)
            }
        } else {
            remote.setEnabled(false)
            let line = "Web remote is off."
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                webNote = line
                UIAccessibility.post(notification: .announcement, argument: line)
            }
        }
    }

    private func copyAddress(_ address: String) {
        UIPasteboard.general.string = address
        let host = address.replacingOccurrences(of: "http://", with: "").replacingOccurrences(of: "/", with: "")
        let parts = host.split(separator: ":")
        let line = parts.count >= 2
            ? "Web remote is on at \(parts[0]) port \(parts[1]). Address copied."
            : "Address copied. \(address)"
        webNote = line
        UIAccessibility.post(notification: .announcement, argument: line)
    }

    private func saveWebPIN() {
        let digits = webPIN.filter { $0.isNumber }
        guard (4...8).contains(digits.count) else {
            let line = "The PIN must be 4 to 8 digits."
            webNote = line
            UIAccessibility.post(notification: .announcement, argument: line)
            return
        }
        VibeSettings.webPIN = digits
        webPIN = digits
        let line = "Web remote PIN saved. The iPad page asks for the new PIN on its next visit."
        webNote = line
        UIAccessibility.post(notification: .announcement, argument: line)
    }

    private func saveMacPassword() {
        let newPassword = macPassword
        if !newPassword.isEmpty {
            VibeKeychain.save(newPassword, account: VibeSettings.macPasswordAccount)
        }
        macPassword = ""
        macNote = macPasswordSaved ? "Mac password saved in the keychain." : "No Mac password is saved."
        UIAccessibility.post(notification: .announcement, argument: macNote)
    }

    private func removeMacPassword() {
        VibeKeychain.save("", account: VibeSettings.macPasswordAccount)
        macPassword = ""
        macNote = "Saved Mac password removed."
        UIAccessibility.post(notification: .announcement, argument: macNote)
    }

    // MARK: Apple ID and lid lock

    private func saveAppleID() {
        let newID = appleIDField.trimmingCharacters(in: .whitespacesAndNewlines)
        let newPassword = applePasswordField
        if !newID.isEmpty {
            VibeKeychain.save(newID, account: VibeSettings.appleIDAccount)
        }
        if !newPassword.isEmpty {
            VibeKeychain.save(newPassword, account: VibeSettings.applePasswordAccount)
        }
        appleIDField = ""
        applePasswordField = ""
        if appleIDSaved && applePasswordSaved {
            appleNote = "Apple ID and password saved in the keychain."
        } else if appleIDSaved {
            appleNote = "Apple ID saved. Add the Apple ID password too."
        } else if applePasswordSaved {
            appleNote = "Apple ID password saved. Add the Apple ID too."
        } else {
            appleNote = "No Apple ID is saved."
        }
        UIAccessibility.post(notification: .announcement, argument: appleNote)
    }

    private func removeAppleID() {
        VibeKeychain.save("", account: VibeSettings.appleIDAccount)
        VibeKeychain.save("", account: VibeSettings.applePasswordAccount)
        VibeKeychain.save("", account: VibeSettings.appleTwoFactorAccount)
        appleIDField = ""
        applePasswordField = ""
        appleCodeField = ""
        appleNote = "Saved Apple ID removed."
        UIAccessibility.post(notification: .announcement, argument: appleNote)
    }

    private func fillAppleSignIn() {
        Task { @MainActor in
            let line = await VibeAppleID.fillSignInForm()
            appleNote = line
            UIAccessibility.post(notification: .announcement, argument: line)
        }
    }

    private func typeAppleCode() {
        let code = appleCodeField
        if !code.isEmpty { VibeKeychain.save(code.filter { $0.isNumber }, account: VibeSettings.appleTwoFactorAccount) }
        appleCodeField = ""
        Task { @MainActor in
            let line = await VibeAppleID.typeTwoFactor(code)
            appleNote = line
            UIAccessibility.post(notification: .announcement, argument: line)
        }
    }

    private func saveAppleCode() {
        let code = appleCodeField.filter { $0.isNumber }
        if code.isEmpty {
            appleNote = "Type the two-factor code first."
            UIAccessibility.post(notification: .announcement, argument: appleNote)
            return
        }
        VibeKeychain.save(code, account: VibeSettings.appleTwoFactorAccount)
        appleCodeField = ""
        appleNote = "Two-factor code saved in the keychain. The sign-in buttons fill it when the Mac asks."
        UIAccessibility.post(notification: .announcement, argument: appleNote)
    }

    private func signInTo(_ place: VibeAppleID.Place) {
        let pendingCode = appleCodeField.filter { $0.isNumber }
        if !pendingCode.isEmpty {
            VibeKeychain.save(pendingCode, account: VibeSettings.appleTwoFactorAccount)
            appleCodeField = ""
        }
        appleNote = "Signing in to \(place.placeName) on the Mac."
        UIAccessibility.post(notification: .announcement, argument: appleNote)
        Task { @MainActor in
            let line = await VibeAppleID.signIn(place, session: session)
            appleNote = line
            UIAccessibility.post(notification: .announcement, argument: line)
        }
    }

    private func setProximityLock(_ on: Bool) {
        proximityLockOn = on
        VibeSettings.proximityLockOn = on
        let line = on
            ? "Lid lock on. Cover the top of the iPhone to lock the Mac."
            : "Lid lock off. Covering the proximity sensor does not lock the Mac."
        UIAccessibility.post(notification: .announcement, argument: line)
    }
}
