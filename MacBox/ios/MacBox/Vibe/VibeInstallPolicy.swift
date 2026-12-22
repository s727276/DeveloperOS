import Foundation

/// The stages of a pairing-file install, in the order they happen. The spoken lines are
/// plain words for the install step row and for VoiceOver announcements.
enum VibeInstallStage: String, CaseIterable, Equatable {
    case connecting, sending, fitting, installed

    var spoken: String {
        switch self {
        case .connecting: return "Opening the pairing session"
        case .sending: return "Sending the app to the iPhone"
        case .fitting: return "Fitting the app"
        case .installed: return "App installed"
        }
    }
}

enum VibePairingKind: String, Equatable {
    case rppairing
    case lockdown
}

/// A normalized pairing file, ready for the pairing session. The contents stay in the
/// keychain and are never shown or logged.
struct VibePairingMaterial: Equatable {
    let content: String
    let kind: VibePairingKind
}

struct VibePairingFileError: LocalizedError, Equatable {
    let message: String

    var errorDescription: String? { message }
}

/// Reads the pairing files Red Store and StikDebug make: the RPPairing plist with
/// public_key, private_key and identifier, or the older lockdown plist. It turns either
/// XML or binary plists into XML text, the form the pairing session expects.
enum VibePairingFileParser {
    private static let rpKeys = ["private_key", "public_key", "identifier"]
    private static let lockdownKeys = [
        "WiFiMACAddress", "SystemBUID", "RootPrivateKey", "HostPrivateKey", "HostID",
        "RootCertificate", "UDID", "EscrowBag", "HostCertificate", "DeviceCertificate"
    ]

    static func parse(data: Data) throws -> VibePairingMaterial {
        guard !data.isEmpty else {
            throw VibePairingFileError(message: "That pairing file is empty. Pick the pairing file from Red Store or StikDebug and try again.")
        }
        let raw: Any
        do {
            raw = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw VibePairingFileError(message: "That file could not be read as a pairing file. Pick the pairing file from Red Store or StikDebug and try again.")
        }
        guard let plist = raw as? [String: Any] else {
            throw VibePairingFileError(message: "That is not a pairing file. Pick the pairing file from Red Store or StikDebug and try again.")
        }
        let kind: VibePairingKind
        if rpKeys.allSatisfy({ plist[$0] != nil }) {
            kind = .rppairing
        } else if lockdownKeys.allSatisfy({ plist[$0] != nil }) {
            kind = .lockdown
        } else {
            throw VibePairingFileError(message: "That is not a pairing file. Pick the pairing file from Red Store or StikDebug and try again.")
        }
        let xml = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        guard let content = String(data: xml, encoding: .utf8), !content.isEmpty else {
            throw VibePairingFileError(message: "That pairing file could not be prepared. Pick it again from Red Store or StikDebug.")
        }
        return VibePairingMaterial(content: content, kind: kind)
    }
}

enum VibeInstallDecision: Equatable {
    case missingSignedIPA(String)
    case pair(VibePairingMaterial)
    case noPairing(String)
}

/// The order of attempts: pairing-file install first. Local OTA is only a choice the
/// person can pick; nothing here starts it on its own.
enum VibeInstallPolicy {
    static let missingSignedIPAMessage = "The signed IPA is missing on this iPhone, so the Install on this iPhone step could not start. Run the build and zsign steps first, then try again."
    static let noPairingMessage = "No pairing file is saved, so the Install on this iPhone step cannot start. Import a pairing file in Settings, or choose Use local OTA install instead."
    static let localOTAWarning = "Local OTA install may not work with a free account."

    static func decide(ipaExists: Bool, pairing: VibePairingMaterial?) -> VibeInstallDecision {
        if !ipaExists { return .missingSignedIPA(missingSignedIPAMessage) }
        if let pairing { return .pair(pairing) }
        return .noPairing(noPairingMessage)
    }
}

struct VibePairingInstallError: LocalizedError, Equatable {
    let stage: VibeInstallStage
    let reason: String

    /// Names the install stage and gives a plain reason. No error code stands alone.
    var plainMessage: String {
        switch stage {
        case .connecting:
            return "The pairing session could not open. \(reason)"
        case .sending:
            return "Sending the app to the iPhone failed. \(reason)"
        case .fitting:
            return "Fitting the app failed. \(reason)"
        case .installed:
            return "App installed."
        }
    }

    var errorDescription: String? { plainMessage }
}
