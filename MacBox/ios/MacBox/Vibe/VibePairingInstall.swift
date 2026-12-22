import Foundation

#if canImport(Minimuxer)
import Minimuxer
import MinimuxerCommon

/// Installs a signed IPA through a pairing session to this iPhone, using minimuxer in the
/// same way Red Store does. LocalDevVPN gives the pairing session its route to the phone.
/// The IPA bytes go straight to the phone; no manifest and no third-party site are used.
@MainActor
final class VibePairingInstall {
    static let shared = VibePairingInstall()

    private let minimuxer = Minimuxer.shared
    private var coreStarted = false

    private static var ddiDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vibe/DDI", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    func install(
        ipa: URL,
        bundleID: String,
        pairing: VibePairingMaterial,
        onStage: @escaping @MainActor (VibeInstallStage) -> Void
    ) async throws {
        guard !bundleID.isEmpty else {
            throw VibePairingInstallError(stage: .connecting, reason: "The signed IPA has no bundle identifier. Run the build and zsign steps again.")
        }
        guard FileManager.default.fileExists(atPath: ipa.path) else {
            throw VibePairingInstallError(stage: .connecting, reason: "The signed IPA is missing on this iPhone.")
        }
        guard let ipaBytes = try? Data(contentsOf: ipa, options: .mappedIfSafe), !ipaBytes.isEmpty else {
            throw VibePairingInstallError(stage: .connecting, reason: "The signed IPA could not be read or is empty.")
        }
        guard LocalDevVPN.isConnected else {
            throw VibePairingInstallError(stage: .connecting, reason: "LocalDevVPN is not connected. Open LocalDevVPN, connect it, keep this iPhone unlocked, then try again.")
        }

        onStage(.connecting)
        minimuxer.set(MinimuxerParams(backend: .idevice))
        await bindConnectionConfig()
        do {
            let preferred: PairingProtocol = pairing.kind == .lockdown ? .lockdown : .rppairing
            try await minimuxer.core.start(
                pairingFile: pairing.content,
                mountPath: Self.ddiDirectory.path,
                preferred: preferred
            )
            coreStarted = true

            let ready = await minimuxer.core.isReady(withNetworkCheck: true, withDDIMountCheck: false)
            if case .failure(let error) = ready {
                throw error
            }
            let udid = try await minimuxer.core.fetchUDID()
            guard !udid.isEmpty else {
                throw MinimuxerError.fetchUDID("The iPhone returned an empty device identifier.")
            }
        } catch {
            await stopRuntime()
            throw VibePairingInstallError(stage: .connecting, reason: Self.plainReason(error, stage: .connecting))
        }

        do {
            onStage(.sending)
            try await minimuxer.core.sendIpaAfc(bundleId: bundleID, ipaBytes: ipaBytes)
        } catch {
            await stopRuntime()
            throw VibePairingInstallError(stage: .sending, reason: Self.plainReason(error, stage: .sending))
        }

        do {
            onStage(.fitting)
            try await minimuxer.core.installIpa(bundleId: bundleID)
        } catch {
            await stopRuntime()
            throw VibePairingInstallError(stage: .fitting, reason: Self.plainReason(error, stage: .fitting))
        }

        await stopRuntime()
        onStage(.installed)
    }

    private func bindConnectionConfig() async {
        // LocalDevVPN routes this iPhone at 10.7.0.1. Leaving the override empty lets
        // minimuxer find the tunnel peer itself, as Red Store does for a local VPN.
        let binding = ConnectionConfigBinding(
            setTunnelIfaceIp: { _ in },
            setTunnelPeerIp: { _ in },
            setTunnelPeerSubnetMask: { _ in },
            setTunnelPeerReachable: { _ in },
            setTunnelIfaceSubnetMask: { _ in },
            getRemoteServerIp: { "" },
            setRemoteReachable: { _ in },
            getOverrideTunnelPeerIp: { "" },
            setOverrideTunnelPeerReachable: { _ in },
            getConnectionMode: { .localVPN },
            resolveServicePort: { port in
                guard port.protocolType == .rppairing else { return port }
                let resolved: UInt16? = await withCheckedContinuation { continuation in
                    RemotePairingPortDiscovery.resolve(timeout: 2) { found in
                        continuation.resume(returning: found)
                    }
                }
                return ServicePort(protocolType: .rppairing, port: resolved ?? port.port)
            }
        )
        await minimuxer.core.bindConnectionConfig(binding)
    }

    private func stopRuntime() async {
        if coreStarted {
            try? await minimuxer.core.stop()
            coreStarted = false
        }
    }

    private static func plainReason(_ error: Error, stage: VibeInstallStage) -> String {
        if let minimuxerError = error as? MinimuxerError {
            switch minimuxerError {
            case .noVPN, .notReachable, .noConnection, .invalidVPN:
                return "The iPhone could not be reached over the pairing tunnel. Make sure LocalDevVPN is connected, keep this iPhone unlocked, then try again."
            case .invalidPairing, .pairingNotLoaded:
                return "The pairing file was not accepted. Import a fresh pairing file from Red Store or StikDebug, then try again."
            case .noDevice:
                return "No iPhone was found. Make sure you are on this iPhone, then try again."
            case .notStarted, .connectionModeNotConfigured:
                return "The pairing session did not start. Try again."
            default:
                let detail = Minimuxer.shared.core.describeError(minimuxerError)
                switch stage {
                case .sending:
                    return "The iPhone stopped the transfer. The phone reported: \(detail)"
                case .fitting:
                    return "The iPhone refused the app. The phone reported: \(detail)"
                default:
                    return "The pairing session stopped. The phone reported: \(detail)"
                }
            }
        }
        return error.localizedDescription
    }
}

#else

/// Used only by type checks and mocks that do not resolve the minimuxer package. The app
/// build compiles the real pairing-session installer above.
@MainActor
final class VibePairingInstall {
    static let shared = VibePairingInstall()

    func install(
        ipa: URL,
        bundleID: String,
        pairing: VibePairingMaterial,
        onStage: @escaping @MainActor (VibeInstallStage) -> Void
    ) async throws {
        throw VibePairingInstallError(stage: .connecting, reason: "This build does not include the pairing installer.")
    }
}

#endif
