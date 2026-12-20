import SwiftUI
import UIKit

/// VoiceOver-friendly setup: model provider, the optional Mac login password, JIT and macOS install.
struct VibeSettingsView: View {
    @ObservedObject var session: VibeSession
    @ObservedObject private var jit = JITCoordinator.shared

    @State private var endpoint = VibeSettings.endpoint
    @State private var model = VibeSettings.model
    @State private var apiKey = ""
    @State private var macPassword = ""
    @State private var savedNote: String?
    @State private var macNote: String?
    @State private var showInstall = false

    private var keySaved: Bool { VibeSettings.hasAPIKey }
    private var macPasswordSaved: Bool { VibeSettings.hasMacPassword }

    var body: some View {
        NavigationStack {
            Form {
                modelSection
                macSection
                jitSection
                aboutSection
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
        }
    }

    // MARK: Model provider

    private var modelSection: some View {
        Section {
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
            if let savedNote {
                Text(savedNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .accessibilityLabel(savedNote)
            }
            Text("The agent calls this model over the internet from inside the Mac. The key stays in this phone's keychain. It goes only to the Mac helper while a task runs. Use an OpenAI-compatible endpoint that supports tool calling.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Model provider").font(.headline).foregroundStyle(Desk.text)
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
            Text("Optional password. HengeVibe uses it only to sign in at the Mac's login screen and when an install needs sudo. It stays in this phone's keychain.")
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
                .accessibilityHint("Opens the JIT setup screen. HengeVibe uses the same JIT methods as Henge.")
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
            LabeledContent("Version", value: "1.0.0")
            Text("HengeVibe is a fork of Henge by Leviidev, under GPL-2.0-or-later. It keeps Henge's emulator engine, JIT setup and macOS install flow.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text("HengeVibe has no signing service and does not sign IPAs. It produces or works with unsigned files, and you sign them yourself.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Link("Source code on GitHub", destination: URL(string: "https://github.com/s727276/HengeVibe")!)
                .font(.body.weight(.semibold))
                .accessibilityHint("Opens the source code repository in a browser.")
        } header: {
            Text("About").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
    }

    // MARK: Actions

    private func reload() {
        endpoint = VibeSettings.endpoint
        model = VibeSettings.model
        apiKey = ""
        macPassword = ""
        savedNote = nil
        macNote = nil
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
