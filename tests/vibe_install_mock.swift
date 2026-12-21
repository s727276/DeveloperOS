import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    if ok {
        print("ok   \(what)")
    } else {
        failures += 1
        print("FAIL \(what)")
    }
}

let rpPlist: [String: Any] = [
    "public_key": Data(repeating: 0x11, count: 32),
    "private_key": Data(repeating: 0x22, count: 32),
    "identifier": "FAKE-DEVICE-IDENTIFIER"
]
let rpData = try! PropertyListSerialization.data(fromPropertyList: rpPlist, format: .xml, options: 0)
let rp = try! VibePairingFileParser.parse(data: rpData)
check(rp.kind == .rppairing, "RPPairing file is recognized")
check(rp.content.contains("<plist") && rp.content.contains("public_key"), "RPPairing file becomes XML text")

let binData = try! PropertyListSerialization.data(fromPropertyList: rpPlist, format: .binary, options: 0)
let fromBin = try! VibePairingFileParser.parse(data: binData)
check(fromBin.kind == .rppairing && fromBin.content.contains("<plist"), "binary pairing plist becomes XML text")

let lockdownPlist: [String: Any] = [
    "WiFiMACAddress": "00:11:22:33:44:55",
    "SystemBUID": "00000000-0000-0000-0000-000000000000",
    "RootPrivateKey": Data(repeating: 1, count: 4),
    "HostPrivateKey": Data(repeating: 2, count: 4),
    "HostID": "00000000-0000-0000-0000-000000000001",
    "RootCertificate": Data(repeating: 3, count: 4),
    "UDID": "0000000000000000000000000000000000000000",
    "EscrowBag": Data(repeating: 4, count: 4),
    "HostCertificate": Data(repeating: 5, count: 4),
    "DeviceCertificate": Data(repeating: 6, count: 4)
]
let lockdownData = try! PropertyListSerialization.data(fromPropertyList: lockdownPlist, format: .xml, options: 0)
let lockdown = try! VibePairingFileParser.parse(data: lockdownData)
check(lockdown.kind == .lockdown, "lockdown pairing file is recognized")

var rejectedNotPairing = false
do {
    let bad = try PropertyListSerialization.data(fromPropertyList: ["hello": "world"], format: .xml, options: 0)
    _ = try VibePairingFileParser.parse(data: bad)
} catch {
    rejectedNotPairing = true
}
check(rejectedNotPairing, "plain plist is rejected as not a pairing file")

var rejectedEmpty = false
do {
    _ = try VibePairingFileParser.parse(data: Data())
} catch {
    rejectedEmpty = true
}
check(rejectedEmpty, "empty pairing file is rejected")

let missingIPA = VibeInstallPolicy.decide(ipaExists: false, pairing: rp)
if case .missingSignedIPA(let plain) = missingIPA {
    check(plain.contains("signed IPA is missing"), "missing signed IPA says so in plain words")
    check(plain.contains("Install on this iPhone"), "missing signed IPA names the install step")
} else {
    check(false, "missing signed IPA decision")
}

let noPairing = VibeInstallPolicy.decide(ipaExists: true, pairing: nil)
if case .noPairing(let plain) = noPairing {
    check(plain.contains("No pairing file"), "no pairing file says so plainly")
    check(plain.contains("Use local OTA install instead"), "no pairing file offers local OTA as a choice")
    check(plain.contains("Install on this iPhone"), "no pairing file names the install step")
} else {
    check(false, "no pairing decision must not start OTA or pairing")
}

let withPairing = VibeInstallPolicy.decide(ipaExists: true, pairing: rp)
check(withPairing == .pair(rp), "pairing-file install is chosen first when a pairing file is ready")

check(VibeInstallStage.connecting.spoken == "Opening the pairing session", "connecting progress wording")
check(VibeInstallStage.sending.spoken == "Sending the app to the iPhone", "sending progress wording")
check(VibeInstallStage.fitting.spoken == "Fitting the app", "fitting progress wording")
check(VibeInstallStage.installed.spoken == "App installed", "installed progress wording")

check(VibeInstallPolicy.localOTAWarning.contains("may not work with a free account"), "OTA warning says it may not work with a free account")

let sendingError = VibePairingInstallError(stage: .sending, reason: "The transfer stopped.")
check(sendingError.plainMessage.contains("Sending the app to the iPhone"), "sending failure names the stage")
check(sendingError.plainMessage.contains("The transfer stopped."), "sending failure gives the reason")
let fittingError = VibePairingInstallError(stage: .fitting, reason: "The profile expired.")
check(fittingError.plainMessage.contains("Fitting the app"), "fitting failure names the stage")
check(fittingError.plainMessage.contains("The profile expired."), "fitting failure gives the reason")
let connectError = VibePairingInstallError(stage: .connecting, reason: "LocalDevVPN is not connected.")
check(connectError.plainMessage.contains("pairing session"), "connect failure names the pairing session")
check(connectError.plainMessage.contains("LocalDevVPN is not connected."), "connect failure gives the reason")

if failures == 0 {
    print("PASS vibe install mock")
    exit(0)
} else {
    print("FAILED \(failures)")
    exit(1)
}
