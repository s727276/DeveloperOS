import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The build, sign and install section. Each step has a spoken label and its state. A failure
/// says which step failed and why in plain words.
struct VibeBuildStatusView: View {
    @ObservedObject var session: VibeSession
    @ObservedObject var loop: VibeBuildLoop
    @ObservedObject private var installer = VibeOTAInstall.shared

    @State private var importingPairing = false
    @State private var pairingNote: String?
    @State private var pairingReady = VibePairingFileStore.isReady

    var body: some View {
        Section {
            LabeledContent("Pairing file", value: pairingReady ? "Pairing file ready" : "No pairing file")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(pairingReady ? "Pairing file ready" : "No pairing file")
            Button("Import pairing file from Files") { importingPairing = true }
                .font(.body.weight(.semibold))
                .foregroundStyle(Desk.accentLight)
                .accessibilityLabel("Import pairing file from Files")
                .accessibilityHint("Opens the Files picker. Pick a pairing file you already have from Red Store or StikDebug. It stays in this phone's keychain and is used to install the signed app on this iPhone.")
            if let pairingNote {
                Text(pairingNote)
                    .font(.footnote)
                    .foregroundStyle(Desk.good)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(pairingNote)
            }
            Text("Ask the agent for a small test app first. Then tap Build, sign and install. The loop checks the Mac space, installs Xcode for iOS, builds and signs with your personal team, signs the IPA with zsign, and installs it on this iPhone. The install step sends the app through the pairing session first. If no pairing file is saved, it says so and offers the old local OTA install as a choice; that old method may not work with a free account. Extra tools still need your approval in the install card.")
                .font(.footnote)
                .foregroundStyle(Desk.dim)
                .fixedSize(horizontal: false, vertical: true)
            Button(loop.running ? "Build and install running" : "Build, sign and install") {
                loop.start(session: session)
            }
            .buttonStyle(VibeButtonStyle(compact: true))
            .listRowBackground(Color.clear)
            .accessibilityLabel("Build, sign and install")
            .accessibilityHint("Runs every step: Mac space check, Xcode install, Apple ID check, Xcode build and sign, zsign sign, and install on this iPhone.")
            .disabled(loop.running)

            ForEach(VibeBuildStep.allCases) { step in
                let state = loop.state(for: step)
                let shown = shownState(step: step, state: state)
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: symbol(state))
                        .foregroundStyle(color(state))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Desk.text)
                        Text(shown)
                            .font(.footnote)
                            .foregroundStyle(state.isFailed ? Desk.bad : Desk.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(step.title). \(shown).")
            }

            if loop.offerLocalOTA, !loop.running {
                Button("Use local OTA install instead") { loop.installWithLocalOTA() }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .listRowBackground(Color.clear)
                    .accessibilityLabel("Use local OTA install instead")
                    .accessibilityHint(VibeInstallPolicy.localOTAWarning)
                Text(VibeInstallPolicy.localOTAWarning)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(VibeInstallPolicy.localOTAWarning)
            }
            if loop.anyFailed {
                Button("Try again") { loop.start(session: session) }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .listRowBackground(Color.clear)
                    .accessibilityLabel("Try again")
                    .accessibilityHint("Runs the build, sign and install loop again from the first step.")
                    .disabled(loop.running)
                Text("You can also ask the agent in the chat to fix the problem and try again.")
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = loop.message, !message.isEmpty {
                Text(message)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(loop.anyFailed ? Desk.bad : Desk.good)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(message)
            }
            if loop.canInstallAgain {
                Button("Install the signed app again") { loop.installAgain() }
                    .buttonStyle(VibeButtonStyle(compact: true))
                    .listRowBackground(Color.clear)
                    .accessibilityLabel("Install the signed app again")
                    .accessibilityHint("Installs the last signed IPA on this iPhone again, without building it again.")
                    .disabled(loop.running)
            }
            if installer.isInstalling, !installer.status.isEmpty {
                Text(installer.status)
                    .font(.footnote)
                    .foregroundStyle(Desk.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(installer.status)
            }
        } header: {
            Text("Build and install").font(.headline).foregroundStyle(Desk.text)
        }
        .listRowBackground(Desk.card)
        .onAppear { pairingReady = VibePairingFileStore.isReady }
        .fileImporter(isPresented: $importingPairing, allowedContentTypes: [.propertyList, .data]) { result in
            switch result {
            case .success(let url):
                do {
                    try VibePairingFileStore.importFile(from: url)
                    pairingReady = true
                    pairingNote = "Pairing file ready."
                    loop.pairingDidChange()
                } catch {
                    pairingReady = VibePairingFileStore.isReady
                    pairingNote = error.localizedDescription
                }
            case .failure(let failure):
                pairingNote = "The pairing file was not imported: \(failure.localizedDescription)"
            }
            if let pairingNote { UIAccessibility.post(notification: .announcement, argument: pairingNote) }
        }
    }

    private func shownState(step: VibeBuildStep, state: VibeStepState) -> String {
        if step == .install, state == .running, let progress = loop.installProgress, !progress.isEmpty {
            return progress
        }
        return state.spoken
    }

    private func symbol(_ state: VibeStepState) -> String {
        switch state {
        case .idle: return "circle"
        case .running: return "arrow.triangle.2.circlepath"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private func color(_ state: VibeStepState) -> Color {
        switch state {
        case .idle: return Desk.dim
        case .running: return Desk.accentLight
        case .done: return Desk.good
        case .failed: return Desk.bad
        }
    }
}
