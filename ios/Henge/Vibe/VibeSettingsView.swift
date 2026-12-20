import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// VoiceOver-friendly setup: model choice, search endpoint, the optional Mac login password, JIT and macOS install.
struct VibeSettingsView: View {
    @ObservedObject var session: VibeSession
    @ObservedObject private var jit = JITCoordinator.shared

    @State private var modelSource = VibeSettings.modelSource
    @State private var endpoint = VibeSettings.endpoint
    @State private var model = VibeSettings.model
    @State private var apiKey = ""
    @State private var searchEndpoint = VibeSettings.searchEndpoint
    @State private var macPassword = ""
    @State private var savedNote: String?
    @State private var searchNote: String?
    @State private var macNote: String?
    @State private var pairingNote: String?
    @State private var localNote: String?
    @State private var showInstall = false
    @State private var showModelImporter = false
    @State private var importingPairing = false
    @State private var appleCheckTick = 0

    private var keySaved: Bool { VibeSettings.hasAPIKey }
    private var macPasswordSaved: Bool { VibeSettings.hasMacPassword }

    var body: some View {
        NavigationStack {
            Form {
                modelSection
                searchSection
                macSection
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
                    do {
                        try VibeLocalModelStore.importFile(from: url)
                        localNote = "Model file imported: \(VibeLocalModelStore.summaryText). Loading a local model comes later in this version."
                    } catch {
                        localNote = error.localizedDescription
                    }
                case .failure(let failure):
                    localNote = "The model file was not imported: \(failure.localizedDescription)"
                }
                if let localNote { UIAccessibility.post(notification: .announcement, argument: localNote) }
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

    // MARK: Model choice

    private var modelSection: some View {
        Section {
            ForEach(VibeModelSource.allCases) { source in
                Button {
                    selectModel(source)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Text(source.title)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Desk.text)
                            Spacer(minLength: 0)
                            if modelSource == source {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Desk.good)
                                    .accessibilityHidden(true)
                            }
                        }
                        Text(source.plainSummary)
                            .font(.footnote)
                            .foregroundStyle(Desk.dim)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                        Text(modelSource == source ? "Selected" : "Tap to use this model")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(modelSource == source ? Desk.good : Desk.accentLight)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(source.title). \(source.plainSummary) \(modelSource == source ? "Selected." : "Double tap to select.")")
                .accessibilityAddTraits(modelSource == source ? .isSelected : [])
            }

            switch modelSource {
            case .apple:
                VStack(alignment: .leading, spacing: 8) {
                    Text("Apple model status: \(AppleModelPlanner.statusLine)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Desk.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Apple model status. \(AppleModelPlanner.statusLine)")
                    Text(AppleModelPlanner.diagnosticLine)
                        .font(.caption)
                        .foregroundStyle(Desk.dim)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityLabel("Apple model diagnostic line. \(AppleModelPlanner.diagnosticLine)")
                    Button("Check the Apple model again") { appleCheckTick += 1 }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Desk.accentLight)
                        .accessibilityHint("Checks the Apple model status and the last try again.")
                }
                .id(appleCheckTick)
            case .network:
                TextField("Endpoint URL", text: $endpoint)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body)
                    .accessibilityLabel("Model endpoint URL")
                    .accessibilityHint("An OpenAI-compatible web address. For example, https api dot openai dot com slash v one.")
                TextField("Model name", text: $model)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body)
                    .accessibilityLabel("Model name")
                    .accessibilityHint("The model the agent should use.")
                SecureField(keySaved ? "New API key, leave empty to keep the saved one" : "API key", text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body)
                    .accessibilityLabel("Model API key")
                    .accessibilityHint(keySaved ? "A key is saved. Type a new one only to replace it." : "Paste your model provider API key. It is stored in the keychain.")
                LabeledContent("API key", value: keySaved ? "Saved in keychain" : "Not set")
                    .accessibilityLabel("API key status: \(keySaved ? "saved in keychain" : "not set")")
                Button("Save model settings") { saveModel() }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .accessibilityHint("Saves the endpoint, model name and API key on this phone.")
                if keySaved {
                    Button("Remove saved API key", role: .destructive) { removeKey() }
                        .font(.body.weight(.semibold))
                        .accessibilityHint("Deletes the API key from the keychain.")
                }
                Text("The agent calls this model over the internet from inside the Mac. The key stays in this phone's keychain. It goes only to the Mac helper while a task runs. Use an OpenAI-compatible endpoint that supports tool calling.")
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)
            case .local:
                Text(VibeLocalModelStore.summaryText)
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
                Button("Import model file from Files") { showModelImporter = true }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Desk.accentLight)
                    .accessibilityHint("Opens the Files picker. Pick a small quantized model file, such as a GGUF file. The file is copied into the app's private storage. No download starts.")
                if VibeLocalModelStore.isImported {
                    Button("Remove imported model file", role: .destructive) {
                        VibeLocalModelStore.remove()
                        localNote = "Imported model file removed."
                        UIAccessibility.post(notification: .announcement, argument: localNote)
                    }
                    .font(.body.weight(.semibold))
                    .accessibilityHint("Deletes the imported model file from the app's private storage.")
                }
                Text(VibeLocalModelStore.advice)
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)
                if let localNote {
                    Text(localNote)
                        .font(.footnote)
                        .foregroundStyle(Desk.good)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let savedNote, modelSource == .network {
                Text(savedNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .accessibilityLabel(savedNote)
            }
        } header: {
            Text("Model choice").font(.headline).foregroundStyle(Desk.text)
        } footer: {
            Text("You can change the model at any time. The Free Apple model is the default and needs no key.")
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

    // MARK: JIT

    private var jitSection: some View {
        Section {
            LabeledContent("JIT", value: session.jitReady ? "On" : "Off")
                .accessibilityLabel("JIT status: \(session.jitReady ? "on" : "off")")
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
            LabeledContent("Version", value: "1.1.3")
            Text("Developer OS — A real macOS environment for AI agents for vibe coding.")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Desk.text)
                .fixedSize(horizontal: false, vertical: true)
            Text("Developer OS is a fork of Henge by Leviidev, under GPL-2.0-or-later. It keeps Henge's emulator engine, JIT setup and macOS install flow.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text("Developer OS has no signing service and does not sign IPAs. It produces or works with unsigned files. Red Store or another signing app signs them with your own Apple ID. Your Apple ID, password and signing stay in that app.")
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
        modelSource = VibeSettings.modelSource
        endpoint = VibeSettings.endpoint
        model = VibeSettings.model
        searchEndpoint = VibeSettings.searchEndpoint
        apiKey = ""
        macPassword = ""
        savedNote = nil
        searchNote = nil
        macNote = nil
        pairingNote = nil
        localNote = nil
    }

    private func selectModel(_ source: VibeModelSource) {
        VibeSettings.modelSource = source
        modelSource = source
        savedNote = nil
        UIAccessibility.post(notification: .announcement, argument: "Model set to \(source.title).")
    }

    private func saveModel() {
        let newKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        VibeSettings.save(endpoint: endpoint, model: model, apiKey: newKey.isEmpty ? VibeSettings.apiKey : newKey)
        endpoint = VibeSettings.endpoint
        model = VibeSettings.model
        apiKey = ""
        savedNote = VibeSettings.hasAPIKey ? "Model settings saved. The key is in the keychain." : "Model settings saved. No API key is set yet."
        UIAccessibility.post(notification: .announcement, argument: savedNote)
    }

    private func saveSearch() {
        let clean = searchEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(clean.isEmpty ? VibeSettings.defaultSearchEndpoint : clean, forKey: VibeSettings.searchEndpointKey)
        searchEndpoint = VibeSettings.searchEndpoint
        searchNote = "Search endpoint saved."
        UIAccessibility.post(notification: .announcement, argument: searchNote)
    }

    private func removeKey() {
        VibeKeychain.save("", account: VibeSettings.apiKeyAccount)
        apiKey = ""
        savedNote = "Saved API key removed."
        UIAccessibility.post(notification: .announcement, argument: savedNote)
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
}
