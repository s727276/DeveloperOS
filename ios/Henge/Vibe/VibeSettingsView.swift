import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// VoiceOver-friendly setup: model choice, search endpoint, the optional Mac login password, JIT and macOS install.
struct VibeSettingsView: View {
    @ObservedObject var session: VibeSession
    @ObservedObject private var jit = JITCoordinator.shared
    @ObservedObject private var keepAwake = VibeKeepAwake.shared
    @ObservedObject private var remote = VibeWebRemote.shared
    @ObservedObject private var vault = VibeVault.shared
    @ObservedObject private var modelDownloader = VibeLocalModelDownloader.shared

    @State private var localChoice = VibeSettings.localModelChoice
    @State private var localBackend = VibeSettings.localBackend
    @State private var storageHeavy = VibeSettings.localStorageHeavy
    @State private var localTesting = false
    @State private var searchEndpoint = VibeSettings.searchEndpoint
    @State private var macPassword = ""
    @State private var searchNote: String?
    @State private var macNote: String?
    @State private var pairingNote: String?
    @State private var localNote: String?
    @State private var showInstall = false
    @State private var showModelImporter = false
    @State private var importingPairing = false
    @State private var keepAwakeOn = VibeSettings.keepAwake
    @State private var webRemoteOn = VibeSettings.webRemoteOn
    @State private var webPIN = VibeSettings.webPIN
    @State private var keepNote: String?
    @State private var webNote: String?
    @State private var setupAutoOn = VibeSettings.setupAuto
    @State private var setupNote: String?
    @State private var agentOn = VibeSettings.agentOn
    @State private var agentNote: String?
    @State private var returnLineBreakOn = VibeSettings.returnSendsLineBreak
    @State private var returnKeyNote: String?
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

    private var macPasswordSaved: Bool { VibeSettings.hasMacPassword }
    private var appleIDSaved: Bool { VibeSettings.hasAppleID }
    private var applePasswordSaved: Bool { VibeSettings.hasApplePassword }
    private var setupFullNameSaved: Bool { !VibeSettings.setupFullName.isEmpty }
    private var setupAccountNameSaved: Bool { !VibeSettings.setupAccountName.isEmpty }
    private var setupPasswordSaved: Bool { VibeSettings.hasSetupPassword }

    var body: some View {
        NavigationStack {
            Form {
                agentSection
                localModelSection
                macSection
                appleIDSection
                setupAccountSection
                sharedFolderSection
                VibeBuildStatusView(session: session, loop: session.buildLoop)
                setupSection
                lidLockSection
                macKeyboardSection
                keepAwakeSection
                webRemoteSection
                vaultSection
                jitSection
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
            .fileImporter(isPresented: $showModelImporter, allowedContentTypes: [.data, .item]) { result in
                switch result {
                case .success(let url):
                    localNote = "Importing the model file. This can take a minute for a large file."
                    UIAccessibility.post(notification: .announcement, argument: localNote)
                    Task { @MainActor in
                        do {
                            let summary = try await Task.detached(priority: .userInitiated) { () -> String in
                                try VibeLocalModelStore.importFile(from: url)
                                return VibeLocalModelStore.summaryText
                            }.value
                            localNote = "Model file imported. \(summary)"
                        } catch {
                            localNote = "The model file was not imported: \(error.localizedDescription)"
                        }
                        if let localNote { UIAccessibility.post(notification: .announcement, argument: localNote) }
                    }
                case .failure(let failure):
                    localNote = "The model file was not imported: \(failure.localizedDescription)"
                    UIAccessibility.post(notification: .announcement, argument: localNote)
                }
            }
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
        }
    }

    // MARK: Agent

    private var agentSection: some View {
        Section {
            Toggle("Agent", isOn: Binding(get: { agentOn }, set: { setAgent($0) }))
                .font(.body.weight(.semibold))
                .accessibilityLabel("Agent")
                .accessibilityHint("On by default. When off, the agent will not touch the Mac. You control the Mac by hand with the phone keys, trackpad and web remote. The same switch turns the agent back on.")
            Text(agentOn
                 ? "Agent on. The agent can work on the Mac. Ask it to build or install in the chat, as a vibe coder."
                 : "Agent off. The agent will not touch the Mac. You control it. The Mac keeps running. Use the Mac keys, the Mac trackpad and the web remote page by hand.")
                .font(.footnote)
                .foregroundStyle(Desk.text)
                .fixedSize(horizontal: false, vertical: true)
            Text("With Agent off, nothing in the app clicks or types in the Mac by itself. That includes the desktop, dialogs, alerts, permission prompts and Setup Assistant. The app does not ask the model to act. In the chat you can still ask what is on the Mac screen, and it only reads. The same switch turns the agent back on.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            if let agentNote {
                Text(agentNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(agentNote)
            }
        } header: {
            Text("Agent").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    // MARK: Local model

    private var localStatusText: String {
        if modelDownloader.downloading {
            return "Downloading. \(Int((modelDownloader.progress * 100).rounded())) percent."
        }
        return VibeLocalModelStore.statusText
    }

    private var localModelSection: some View {
        Section {
            ForEach(VibeLocalModelChoice.allCases) { choice in
                Button {
                    setLocalChoice(choice)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Text(choice.title)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Desk.text)
                            Spacer(minLength: 0)
                            if localChoice == choice {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Desk.good)
                                    .accessibilityHidden(true)
                            }
                        }
                        Text("\(choice.sizeText). \(choice.detail)")
                            .font(.footnote)
                            .foregroundStyle(Desk.dim)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                        if VibeLocalModelStore.isDownloaded(choice) {
                            Text("Downloaded on this iPhone.")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Desk.good)
                        }
                        Text(localChoice == choice ? "Selected" : "Tap to use this model")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(localChoice == choice ? Desk.good : Desk.accentLight)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(choice.title). \(choice.sizeText). \(choice.detail) \(VibeLocalModelStore.isDownloaded(choice) ? "Downloaded on this iPhone. " : "")\(localChoice == choice ? "Selected." : "Double tap to use this model.")")
                .accessibilityAddTraits(localChoice == choice ? .isSelected : [])
            }

            LabeledContent("Model", value: localChoice.title)
                .accessibilityLabel("Model name: \(localChoice.title)")
            LabeledContent("Size", value: localChoice.sizeText)
                .accessibilityLabel("Model size: \(localChoice.sizeText)")
            LabeledContent("Status", value: localStatusText)
                .accessibilityLabel("Local model status: \(localStatusText)")

            if modelDownloader.downloading {
                ProgressView(value: modelDownloader.progress)
                    .tint(Desk.accent)
                    .accessibilityLabel("Model download progress")
                Text(modelDownloader.statusLine)
                    .font(.footnote)
                    .foregroundStyle(Desk.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(modelDownloader.statusLine)
                Button("Cancel download") { cancelDownload() }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Desk.accentLight)
                    .accessibilityHint("Stops the model download. Nothing is saved.")
            } else if !VibeLocalModelStore.isDownloaded(localChoice) {
                Button("Download \(localChoice.title)") { startDownload() }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .accessibilityLabel("Download \(localChoice.title)")
                    .accessibilityHint("Downloads the model from Hugging Face once. It is \(localChoice.spokenSize). Progress is shown and spoken.")
            }

            Button("Import GGUF file from Files") { showModelImporter = true }
                .font(.body.weight(.semibold))
                .foregroundStyle(Desk.accentLight)
                .accessibilityHint("Opens the Files picker. Pick a GGUF model file. The file is copied into the app's private storage.")

            if !modelDownloader.downloading {
                Picker("Run on", selection: Binding(get: { localBackend }, set: { setLocalBackend($0) })) {
                    ForEach(VibeLocalBackend.allCases) { backend in
                        Text(backend.title).tag(backend)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Run the local model on")
                .accessibilityHint("Choose Metal GPU or CPU only. Storage-heavy mode always uses the CPU.")
                Text(localBackend == .gpu
                     ? "Metal GPU: faster answers on the iPhone GPU. Uses the shared iPhone memory."
                     : "CPU only: slower answers. Keeps the GPU free.")
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle("Storage-heavy mode", isOn: Binding(get: { storageHeavy }, set: { setStorageHeavy($0) }))
                    .font(.body.weight(.semibold))
                    .accessibilityLabel("Storage-heavy mode")
                    .accessibilityHint("Keeps RAM low while the Mac runs. Uses the CPU only, a smaller context and unloads the model between turns. Unused weights stay on storage.")
                Text(storageHeavy
                     ? "Storage-heavy mode is on. The model uses the CPU only, a smaller context and unloads between turns. The weights stay memory mapped on storage, so the Mac has more RAM."
                     : "Storage-heavy mode is off. The model stays loaded between turns and uses your engine choice above.")
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if VibeLocalModelStore.hasAnyModelFile {
                Button("Delete model from this iPhone", role: .destructive) { deleteModel() }
                    .font(.body.weight(.semibold))
                    .accessibilityHint("Deletes the model files from this iPhone and frees the space.")
            }

            Button(localTesting ? "Testing the local model" : "Test local model") { testLocalModel() }
                .font(.body.weight(.semibold))
                .foregroundStyle(Desk.accentLight)
                .disabled(localTesting || modelDownloader.downloading || !VibeLocalModelStore.isReady)
                .accessibilityLabel("Test local model")
                .accessibilityHint("Loads the model and asks it for a short answer. It says plainly if the model answered.")

            if let localNote {
                Text(localNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(localNote)
            }
            if !modelDownloader.statusLine.isEmpty, localNote != modelDownloader.statusLine {
                Text(modelDownloader.statusLine)
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(modelDownloader.statusLine)
            }
            Text(VibeLocalModelStore.advice)
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Local model").font(.headline).foregroundStyle(Desk.text)
        } footer: {
            Text("This local model is the agent's brain. It runs on this iPhone with llama.cpp. No cloud model is used for agent turns.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
        }
        .listRowBackground(Desk.card)
    }

    // MARK: Web search

    private var searchSection: some View {
        Section {
            TextField("Search endpoint URL", text: $searchEndpoint)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body)
                .accessibilityLabel("Search endpoint URL")
                .accessibilityHint("A web search address the agent can call. Use the placeholder {query} where the search words go. No key is built in.")
            Button("Save search settings") { saveSearch() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .accessibilityHint("Saves the search endpoint on this phone.")
            if let searchNote {
                Text(searchNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .accessibilityLabel(searchNote)
            }
            Text("The Mac agent has a small web_search command. It uses this address to look things up, then reads pages with curl. No key is hardcoded. If your search service needs a key, use a local or key-free endpoint you control. The default uses DuckDuckGo Lite.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Web search for the agent").font(.headline).foregroundStyle(Desk.text)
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
                        Button("Wake Mac helper") { session.wakeAgent() }
                            .buttonStyle(VibeButtonStyle(compact: true))
                            .accessibilityHint("Tries again to install or wake the helper inside the Mac.")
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
            Text("Optional password. Developer OS uses it only to sign in at the Mac's login screen and when an install needs sudo. It stays in this phone's keychain.")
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
            Text("Optional. For Xcode, the App Store and iCloud sign-in on the Mac. Your Apple ID and password stay in this iPhone's keychain. The app types them into the Mac as keyboard input. The agent never sees the password in its chat.")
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
                    .accessibilityHint("Opens the \(place.placeName) sign-in on the Mac, then types your saved Apple ID and password. If a two-factor code is saved, types it too. The password stays in the keychain and is never shown in chat.")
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

    // MARK: Mac account for Setup Assistant

    private var setupAccountSection: some View {
        Section {
            Text("The account for the Mac that Developer OS installs. These details stay in this iPhone's keychain. The password is never shown in logs, replies, errors or the agent chat, and the agent does not take part in the automatic account setup.\nThe button Set up the Mac account and skip Setup Assistant stops the Mac if it is running, boots its disk once in single-user mode, creates this account, sets the password and automatic sign-in, writes the language and region, and writes the macOS setup-done flag (.AppleSetupDone), so the Mac restarts at the desktop as this user. Setup Assistant is skipped, and nothing is typed into Setup Assistant. It works on a new Mac at its first Start and on an already installed Mac sitting at Setup Assistant. Each step is reported in the chat and in the button's spoken result. A new Mac with a saved account also gets this setup at its first Start. Language is English and region is United States unless you change them below. Apple ID sign-in, Siri, analytics, location, FileVault and Screen Time are skipped. If the Mac disk is already set up, nothing is changed. If setup does not finish, macOS shows Setup Assistant, and Fill Mac account in Setup Assistant still fills it from this button with no agent. The fill works before the Mac helper is ready: it reads the Mac screen with the Setup Assistant screen reader and types with the Mac keyboard.")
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
                .accessibilityHint(setupPasswordSaved ? "A password is saved. Type a new one only to replace it." : "Used to create the Mac computer account at the first start. Stored in the keychain and never shown in logs, replies, errors or the agent chat.")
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
            Text("Mac language \(setupLanguage). Region \(setupRegion). These two choices are saved on this iPhone, used when Developer OS creates the Mac account, and kept by the Mac helper after that.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Button("Save Mac account") { saveSetupAccount() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .accessibilityLabel("Save Mac account")
                .accessibilityHint("Saves your full name, account name and password in the keychain. The password is also used as the Mac password and for automatic sign-in at the desktop.")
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
                .accessibilityHint("Stops the Mac if it is running, creates your saved Mac account, writes the setup-done flag, and restarts the Mac at the desktop. It works on an installed Mac sitting at Setup Assistant. Nothing is typed into Setup Assistant, and the password stays in the keychain and inside macOS.")
            Button("Fill Mac account in Setup Assistant") { fillSetupAccount() }
                .buttonStyle(VibeButtonStyle(compact: true))
                .listRowBackground(Color.clear)
                .accessibilityLabel("Fill Mac account in Setup Assistant")
                .accessibilityHint("Types your saved full name, account name and password into the Setup Assistant account screen on the Mac. It works before the Mac helper is ready: when the helper is off, the app reads the Mac screen with the Setup Assistant screen reader and types with the Mac keyboard only when the account screen shows the next field. No agent is used and nothing is added to the chat.")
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

    /// How files get from the Mac desktop to this app (2.6.0). Plain text for VoiceOver.
    private var sharedFolderSection: some View {
        Section {
            Text("The Mac desktop can save files to the Shared folder of this app. The Mac helper mounts the app's drop folder as the folder Henge in the home folder of the Mac. In a Mac terminal or in a save dialog, save the file in ~/Henge. For example: cp MyApp.ipa ~/Henge/MyApp.ipa.\nDeveloper OS copies each new file one way into Documents/Shared. That is the folder Shared in the Files app, under On My iPhone, Developer OS. Files already there are never overwritten or deleted, and the Mac cannot read or change them.\nTo install an IPA from the shared folder: open the Projects tab, find the IPA, and tap Install with pairing file. This uses your saved pairing file, the same way the build install does. It does not need the agent.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Shared folder with the Mac").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    private func saveSetupAccount() {
        VibeAccountFill.reset()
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
        VibeAccountFill.reset()
        VibeSettings.removeSetupAccount()
        setupFullNameField = ""
        setupAccountNameField = ""
        setupPasswordField = ""
        setupAccountNote = "Saved Mac account removed."
        UIAccessibility.post(notification: .announcement, argument: setupAccountNote)
    }

    /// Fills the Setup Assistant account screen from the keychain with no agent turn and no chat
    /// message. The returned line is short, never holds the password and is spoken by VoiceOver.
    private func fillSetupAccount() {
        Task { @MainActor in
            let line = await VibeAccountFill.run(session: session)
            setupAccountNote = line
            UIAccessibility.post(notification: .announcement, argument: line)
        }
    }

    /// Runs the single-user account setup from Settings and restarts the Mac normally (2.6.2).
    /// The returned line is short, never holds the password and is spoken by VoiceOver.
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

    // MARK: Setup Assistant

    private var setupSection: some View {
        Section {
            Toggle("Automatic setup driver", isOn: Binding(get: { setupAutoOn }, set: { setSetupAuto($0) }))
                .font(.body.weight(.semibold))
                .accessibilityLabel("Automatic setup driver")
                .accessibilityHint("Off by default. When off, the app never touches Setup Assistant. You set up the Mac yourself and pick options in the chat.")
            Text("Off by default. Setup Assistant belongs to you: the app never clicks or types there on its own. The chat shows the setup screen and its numbered options, and the app only clicks when you type a choice. When this switch is on, the app clicks safe setup steps for you. The helper may still set English language, region and keyboard after you finish Setup Assistant.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            if let setupNote {
                Text(setupNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(setupNote)
            }
        } header: {
            Text("Setup Assistant").font(.headline).foregroundStyle(Desk.text)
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
                Text("The page is a full Mac remote. It has a big Mac trackpad with a Mac VoiceOver key, a Command, Option, Control and Shift key that stay on for the next key, a text box with Type and Return, Esc, Tab, Delete and the arrow keys, plus the live Mac screen, its text and its options. Mac sound and Mac VoiceOver speech play on the page when you tap Play Mac sound there; they play on this iPhone too. The trackpad's own touches are reliable with iPad VoiceOver off. With iPad VoiceOver on, Safari uses those swipes for VoiceOver, so use the page's VoiceOver pad buttons, keys and screen text buttons instead. The page and the chat both say plainly when the page loses the iPhone.")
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
                .accessibilityHint("Opens the JIT setup screen. Developer OS uses the same JIT methods as Henge.")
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

    // MARK: About

    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: "2.6.2")
            Text("Developer OS — A real macOS environment for AI agents for vibe coding.")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Desk.text)
                .fixedSize(horizontal: false, vertical: true)
            Text("Developer OS is a fork of Henge by Leviidev, under GPL-2.0-or-later. It keeps Henge's emulator engine, JIT setup and macOS install flow.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text("Version 2.5.0 gives the agent a brain on the iPhone: an uncensored Qwen2.5-Coder abliterated model that runs locally with llama.cpp. Settings, Local model shows the model name and size, not downloaded or ready, and has buttons to download the 7B model (the default, about 4.7 GB) or the stronger 14B model (about 9 GB) from Hugging Face, to import a GGUF file from Files, to delete the model to free space, to choose Metal GPU or CPU only, to turn on storage-heavy mode, and to run a short test that says the model answered. Download progress is shown and spoken. The model is loaded with memory mapping so unused parts stay on storage. Agent turns go to this local model only: there is no cloud model, no API key and no internet request for an agent turn. The agent stays idle until Andrew speaks, then gets the Mac screen state and chooses each action itself from free-form words, even while the Mac is still early in Setup Assistant. It clicks controls by name, asks which one when several match, types into named fields only after focus is checked, keeps what it saw on the Mac screen in its memory, and fills passwords and Apple ID only from the keychain. The password never appears in a reply, status line or log and is never typed into a plain field.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text("Version 2.6.2 makes the single-user account setup the main way past Setup Assistant, with no typing into Setup Assistant. In Settings, Mac account, the new button Set up the Mac account and skip Setup Assistant stops the Mac if it is running, boots its disk once in single-user mode with the boot arguments -s -v serial=11, unlocks and mounts the Data volume, starts opendirectoryd, creates the saved account with its full name and account name, sets the saved password, writes the auto-login password file, sets language and region, and writes the .AppleSetupDone flag. It then restarts the Mac normally at the desktop. It works on a new Mac at its first start and on an already installed Mac sitting at Setup Assistant. Each step is reported in the chat and in the button's spoken result, with a plain reason when a step fails. The password stays in the keychain and inside macOS, and is never typed into Setup Assistant or written in a chat message, status line or log. The existing Fill Mac account in Setup Assistant button is kept unchanged as the fallback.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text("Version 2.6.1 fixes Fill Mac account in Setup Assistant on a Mac that stops at Setup Assistant with no Mac helper. The fill no longer waits for the helper. It reads the Mac screen with the same Setup Assistant screen reader the screen chat and web remote use, and it types with the Mac keyboard. It types only when the screen shows the account screen and the field for the current step: name, account name, then password and confirm password when it is shown. The password is never shown in a reply, status line or log. The pre-first-start account setup still runs for a Mac installed with a saved Mac account, and a skipped or failed run now shows its plain reason in the chat status.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text("Version 2.6.0 skips Setup Assistant on the Mac that Developer OS installs. Save your full name, account name and password in Settings, Mac account, and pick a language and region (English and United States by default). When a new Mac starts for the first time, the app boots its disk once in single-user mode, creates the account, sets the password and automatic sign-in, writes the language and region, turns off the extra setup choices, and writes the .AppleSetupDone marker. The Mac then restarts to the desktop as that user. No agent turn is used, and the password never appears in a status line, log, error or chat. If the disk is already set up, nothing is changed. If setup fails, macOS shows Setup Assistant and Fill Mac account is still there. Version 2.6.0 also adds a Shared folder with the Mac: save an IPA or a project in the folder Henge on the Mac desktop, and the app copies it into Documents/Shared, the Shared folder in Files. Open Projects and tap Install with pairing file to install an IPA from there.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text("Version 2.4.0 adds a button in Settings, Mac account: Fill Mac account in Setup Assistant. The app reads your saved full name, account name and password from this iPhone's keychain and types them into the Mac as keyboard input. No agent turn starts, no chat message is added and the agent stays idle. It types only when Setup Assistant is in front and only into the field that has focus: name field, then account name, then password, then confirm password if it exists. After each field it presses Tab and checks focus again. If a field is not focused it says which field it is waiting for and types nothing. The password is never typed into a plain field and never appears in a reply, status line or log.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text("Version 2.3.0 replaces the default over-the-air install in Build and install with a pairing-file install. Import your pairing file from Red Store or StikDebug in Settings, Build and install. The app opens a pairing session to this iPhone and sends the signed IPA straight to it, so the app lands on the Home Screen with no manifest, no third-party site and no install prompt. If no pairing file is saved, the app says so and offers the old local OTA install only as a choice you can pick; that old method may not work with a free Apple account.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text("Version 2.2.0 improves the Mac screen agent for Setup Assistant and after it. It finds buttons, text fields, check boxes, menus and close buttons by their written text. If more than one control matches, it asks which one with a short numbered list instead of guessing. It scrolls the Mac screen up and down, a little or a lot. It types normal text only into the checked field, and fills passwords and Apple ID details only from this phone's keychain. On the Setup Assistant account screen it asks for your full name, account name and password in Settings, Mac account, then fills the fields without seeing the password and says each step.")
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
        localChoice = VibeSettings.localModelChoice
        localBackend = VibeSettings.localBackend
        storageHeavy = VibeSettings.localStorageHeavy
        localTesting = false
        searchEndpoint = VibeSettings.searchEndpoint
        macPassword = ""
        searchNote = nil
        macNote = nil
        pairingNote = nil
        localNote = nil
        keepAwakeOn = VibeSettings.keepAwake
        webRemoteOn = VibeSettings.webRemoteOn
        webPIN = VibeSettings.webPIN
        keepNote = nil
        webNote = nil
        setupAutoOn = VibeSettings.setupAuto
        setupNote = nil
        setupLanguage = VibeSettings.setupLanguage
        setupRegion = VibeSettings.setupRegion
        setupAccountNote = nil
        agentOn = VibeSettings.agentOn
        agentNote = nil
        returnLineBreakOn = VibeSettings.returnSendsLineBreak
        returnKeyNote = nil
        appleIDField = ""
        applePasswordField = ""
        appleCodeField = ""
        appleNote = nil
        proximityLockOn = VibeSettings.proximityLockOn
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

    private func setAgent(_ on: Bool) {
        agentOn = on
        // The session saves the switch, stops any running agent work, and speaks the plain line
        // and posts it in the chat.
        session.setAgentEnabled(on)
        let line = on
            ? "Agent on. The agent can work on the Mac."
            : "Agent off. The agent will not touch the Mac. You control it."
        agentNote = line
    }

    private func setSetupAuto(_ on: Bool) {
        setupAutoOn = on
        VibeSettings.setupAuto = on
        let line = on
            ? "Automatic setup driver on. The app will click safe setup steps for you."
            : "Automatic setup driver off. The app will not touch Setup Assistant. You set up the Mac yourself and pick options in the chat."
        setupNote = line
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

    // MARK: Local model actions

    private func setLocalChoice(_ choice: VibeLocalModelChoice) {
        VibeSettings.localModelChoice = choice
        localChoice = choice
        VibeLocalModelRunner.shared.unload()
        let ready = VibeLocalModelStore.isDownloaded(choice) || VibeLocalModelStore.hasImported
        let line = "Local model set to \(choice.title). \(choice.sizeText). \(ready ? "It is ready on this iPhone." : "It is not downloaded yet.")"
        localNote = line
        UIAccessibility.post(notification: .announcement, argument: line)
    }

    private func startDownload() {
        let choice = localChoice
        if let why = VibeLocalModelDownloader.shared.start(choice) {
            localNote = why
            UIAccessibility.post(notification: .announcement, argument: why)
        } else {
            localNote = "Downloading \(choice.title). \(choice.sizeText). You can keep using the app."
        }
    }

    private func cancelDownload() {
        VibeLocalModelDownloader.shared.cancel()
        localNote = "Download cancelled. The model was not saved."
        UIAccessibility.post(notification: .announcement, argument: localNote)
    }

    private func deleteModel() {
        VibeLocalModelStore.removeAll()
        localNote = "Local model deleted. The space is free again."
        UIAccessibility.post(notification: .announcement, argument: localNote)
    }

    private func setLocalBackend(_ backend: VibeLocalBackend) {
        VibeSettings.localBackend = backend
        localBackend = backend
        VibeLocalModelRunner.shared.unload()
        let line = backend == .gpu
            ? "The local model will use the Metal GPU."
            : "The local model will use the CPU only."
        localNote = line
        UIAccessibility.post(notification: .announcement, argument: line)
    }

    private func setStorageHeavy(_ on: Bool) {
        VibeSettings.localStorageHeavy = on
        storageHeavy = on
        VibeLocalModelRunner.shared.unload()
        let line = on
            ? "Storage-heavy mode on. The model uses the CPU only, a smaller context and unloads between turns so the Mac has more memory."
            : "Storage-heavy mode off. The local model uses your engine choice and stays loaded between turns."
        localNote = line
        UIAccessibility.post(notification: .announcement, argument: line)
    }

    private func testLocalModel() {
        guard !localTesting else { return }
        localTesting = true
        localNote = "Testing the local model. The first load can take a little while."
        UIAccessibility.post(notification: .announcement, argument: localNote)
        Task { @MainActor in
            let line = await VibeLocalAgent.testModel()
            localTesting = false
            localNote = line
            UIAccessibility.post(notification: .announcement, argument: line)
        }
    }

    private func saveSearch() {
        let clean = searchEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(clean.isEmpty ? VibeSettings.defaultSearchEndpoint : clean, forKey: VibeSettings.searchEndpointKey)
        searchEndpoint = VibeSettings.searchEndpoint
        searchNote = "Search endpoint saved."
        UIAccessibility.post(notification: .announcement, argument: searchNote)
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
