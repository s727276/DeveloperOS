import Foundation
import UIKit

/// Creates the saved Mac account on an installed macOS in single-user mode (2.6.0), so the
/// Mac boots straight to the desktop as that person and Setup Assistant never shows. It runs
/// before the first normal start (VibeSession.runHiddenMac) and on request from Settings, Mac
/// account, on an already installed Mac sitting at Setup Assistant (2.6.2).
///
/// Why single-user mode: the app cannot write the installed APFS volume from the phone
/// (Henge has no APFS driver, and the Data volume is encrypted with keys the Secure
/// Enclave holds). macOS itself can, so the engine boots the fresh disk once with the
/// boot-args "-s -v serial=11" (written into boot_args while iBoot runs, host/dt_fixup.c)
/// and this file drives the root shell that appears on the serial port. It uses the same
/// commands as the community vmapple images: unlock and mount the Data volume, start
/// opendirectoryd, create the user, set the password, write the auto-login password
/// file, set language and region, write .AppleSetupDone, then reboot.
///
/// No agent turn is used, no chat message is added, and the password never appears in a
/// status line, log or error. The single-user shell echoes what it is sent, so the serial
/// ring is emptied after every command and is never printed.
///
/// If the disk is already set up (.AppleSetupDone, or a user with UID 501 or higher),
/// nothing is changed. If anything fails, the Mac is stopped and the normal start runs
/// Setup Assistant, where Fill Mac account is still available.
@MainActor
enum VibeProvision {
    enum Outcome: Equatable {
        case created
        case alreadySetUp
        case skipped(String)   // no saved account or not complete: Setup Assistant will run
        case failed(String)    // plain reason, never holds the password
        case cancelled         // the task was cancelled: retry on the next start
    }

    static let bootArguments = "-s -v serial=11"
    /// True while one account setup boot is running, so a second press does nothing at once.
    private(set) static var isRunning = false

    /// Runs one account setup boot for a Mac whose disk still needs the saved account.
    /// Stops the Mac first when it is running (for example at Setup Assistant).
    /// `progress` receives short spoken lines for the status row and the chat.
    static func run(mac: VirtualMac, progress: @escaping @MainActor (String) -> Void) async -> Outcome {
        guard !isRunning else {
            return .failed("The Mac account setup is already running.")
        }
        isRunning = true
        defer { isRunning = false }
        guard VibeSettings.hasSetupAccount else {
            return .skipped("No Mac account is saved, so the Mac starts with Setup Assistant.")
        }
        let fullName = VibeSettings.setupFullName.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = VibeSettings.setupAccountName.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = VibeSettings.setupPassword
        guard !fullName.isEmpty, !account.isEmpty, !password.isEmpty else {
            return .failed("The saved Mac account is not complete. Save it again in Settings, Mac account.")
        }
        guard account.count <= 64, account.range(of: "^[a-z_][a-z0-9_-]*$", options: .regularExpression) != nil else {
            return .failed("The saved account name is not valid. Use lowercase letters, numbers, a dash or an underscore. Change it in Settings, Mac account.")
        }
        guard !password.contains("\n"), !password.contains("\r"), !password.contains("\0") else {
            return .failed("The saved Mac password has a line break, which macOS does not accept here. Change it in Settings, Mac account.")
        }

        // 2.6.2: the Settings button can run this on a Mac that is already running (sitting at
        // Setup Assistant). Stop it first so the single-user boot can start.
        let stateNow = henge_vm_state()
        if stateNow == 1 || stateNow == 3 || stateNow == 4 {
            progress("Stopping the Mac.")
            await stopMachine()
            await waitUntilStopped(timeout: 30)
            if henge_vm_state() != 0 && henge_vm_state() != 2 {
                await stopMachine()
                await waitUntilStopped(timeout: 15)
            }
            henge_vm_serial_clear()
        }

        progress("Starting the single-user account setup.")
        HengeLog.log("vibe", "account setup: single-user boot for \(mac.name)")
        let ram = GuestMemory.prepare(mac)
        guard ram >= 2048 else {
            return .failed("There is not enough free storage for the Mac's memory to set up the account.")
        }
        JITBootstrap.releaseLingeringDebugger()
        Sharing.prepare()
        EngineTuning.apply()
        henge_vm_set_display(UInt32(mac.screen.width), UInt32(mac.screen.height))
        henge_vm_set_display_mm(0, 0)
        henge_vm_set_account_compat(AccountCompatibility.engineFlag)
        if mac.reportHostIdentity != true {
            henge_vm_set_hardware_identity(mac.resolvedChipName, mac.resolvedProductName, mac.resolvedModelID,
                                           mac.resolvedBoardID, mac.resolvedSerial, mac.resolvedMacAddress, mac.resolvedMLB)
            henge_vm_set_identity(nil, nil, nil)
        } else {
            let modelID = Device.snappedModelIdentifier(forOS: mac.osName)
            henge_vm_set_identity(Device.chipName, Device.marketingName, mac.reportHostModelID == true ? modelID : nil)
        }
        henge_vm_serial_clear()
        henge_vm_set_boot_args(bootArguments)
        var buffer = [CChar](repeating: 0, count: 256)
        let rc = henge_vm_boot(mac.rom.path, mac.disk.path, mac.aux.path, mac.ecid, mac.seed, ram, 4, &buffer, buffer.count)
        henge_vm_set_boot_args(nil) // one boot only (the boot already took it)
        if rc != 0 {
            let why = String(cString: buffer)
            return .failed("The Mac did not start for the account setup. \(why)")
        }

        let shell = ProvisionShell()
        progress("Waiting for the single-user setup prompt on the Mac.")
        let reached = await shell.wait(matching: "(root#|sh-[0-9.]+#|# )\\s*$", timeout: 900)
        if Task.isCancelled {
            await stopMachine()
            return .cancelled
        }
        guard reached else {
            await stopMachine()
            henge_vm_serial_clear()
            return .failed("The Mac did not reach the single-user setup prompt. It may have stopped or taken too long.")
        }

        // Unlock the Data volume and mount it, then check whether this disk is still waiting for setup.
        let resources = "/System/Library/Filesystems/apfs.fs/Contents/Resources"
        let unlock = "\(resources)/apfs_boot_util 1; \(resources)/apfs_boot_util 2; test -d /private/var/db/dslocal/nodes/Default"
        guard let unlocked = await shell.run(unlock, timeout: 240), unlocked == 0 else {
            return await fail("The Mac disk could not be unlocked for the account setup.")
        }
        guard let setupDone = await shell.run("test -f /private/var/db/.AppleSetupDone", timeout: 60) else {
            return await fail("The Mac stopped before the account setup finished.")
        }
        if setupDone == 0 {
            await stopMachine()
            return .alreadySetUp
        }

        // Directory services, so dscl and dseditgroup work in single-user mode.
        let directory = "launchctl bootstrap system /System/Library/LaunchDaemons/com.apple.opendirectoryd.plist; sleep 3; launchctl list | grep -q opendirectoryd"
        guard let started = await shell.run(directory, timeout: 120), started == 0 else {
            return await fail("The Mac user database did not start. Nothing was changed.")
        }

        // A user with UID 501 or higher already exists: this Mac is already set up.
        let userCheck = "/usr/bin/dscl . -list /Users UniqueID | awk '$2 + 0 >= 501 && $1 !~ /^_/ { f = 1 } END { exit (f ? 0 : 1) }'"
        guard let users = await shell.run(userCheck, timeout: 120), users == 0 || users == 1 else {
            return await fail("The Mac user list could not be read. Nothing was changed.")
        }
        if users == 0 {
            await stopMachine()
            return .alreadySetUp
        }

        // The account itself: UID 501, staff group 20, zsh, admin.
        progress("Creating the Mac account.")
        let name = quote(fullName)
        let create = "/usr/bin/dscl . -create /Users/\(account)" +
            " && /usr/bin/dscl . -create /Users/\(account) UniqueID 501" +
            " && /usr/bin/dscl . -create /Users/\(account) PrimaryGroupID 20" +
            " && /usr/bin/dscl . -create /Users/\(account) UserShell /bin/zsh" +
            " && /usr/bin/dscl . -create /Users/\(account) RealName \(name)" +
            " && /usr/bin/dscl . -create /Users/\(account) NFSHomeDirectory /Users/\(account)" +
            " && /usr/sbin/dseditgroup -o edit -a \(account) -t user admin"
        guard let created = await shell.run(create, timeout: 120), created == 0 else {
            return await fail("The Mac account could not be created. macOS will show Setup Assistant instead.")
        }
        guard let passwordSet = await shell.run("/usr/bin/dscl . -passwd /Users/\(account) \(quote(password))", timeout: 120), passwordSet == 0 else {
            return await fail("The Mac account password could not be set. macOS will show Setup Assistant instead.")
        }
        guard let authority = await shell.run("/usr/bin/dscl . -read /Users/\(account) AuthenticationAuthority > /dev/null", timeout: 60), authority == 0 else {
            return await fail("The Mac account password was not stored. macOS will show Setup Assistant instead.")
        }

        // The home folder, from the system template when it exists.
        let home = "/usr/sbin/createhomedir -c -u \(account) > /dev/null 2>&1;" +
            " /bin/mkdir -p /Users/\(account)/Library/Preferences;" +
            " /usr/sbin/chown -R 501:20 /Users/\(account);" +
            " test -d /Users/\(account)/Library/Preferences"
        guard let homed = await shell.run(home, timeout: 240), homed == 0 else {
            return await fail("The Mac home folder could not be created. macOS will show Setup Assistant instead.")
        }

        // Language and region: the saved choices, English and United States by default.
        let language = VibeMacLanguage.named(VibeSettings.setupLanguage).id
        let region = VibeMacRegion.named(VibeSettings.setupRegion).id
        let locale = "\(language)_\(region)"
        let languageLine = "/usr/bin/defaults write /Users/\(account)/Library/Preferences/.GlobalPreferences.plist AppleLanguages -array \(language)" +
            " && /usr/bin/defaults write /Users/\(account)/Library/Preferences/.GlobalPreferences.plist AppleLocale -string \(locale)" +
            " && /usr/bin/defaults write /Library/Preferences/.GlobalPreferences.plist AppleLanguages -array \(language)" +
            " && /usr/bin/defaults write /Library/Preferences/.GlobalPreferences.plist AppleLocale -string \(locale)"
        _ = await shell.run(languageLine, timeout: 90)
        // The Mac helper (tools/vibe-agent.m) reads this at every start, so it keeps the
        // same language and region instead of forcing English back on.
        _ = await shell.run("/bin/echo '\(language) \(locale)' > /Users/Shared/.henge-language && /bin/chmod 644 /Users/Shared/.henge-language", timeout: 60)

        // The setup screens are skipped by .AppleSetupDone; these preferences also turn off
        // the services those screens would have asked about. Best effort: a failure here
        // does not stop the account setup. FileVault is never turned on (it is off by default).
        _ = await shell.run("/usr/bin/defaults write '/Library/Application Support/CrashReporter/DiagnosticMessagesHistory.plist' AutoSubmit -bool false; /usr/bin/defaults write '/Library/Application Support/CrashReporter/DiagnosticMessagesHistory.plist' ThirdPartyDataSubmit -bool false", timeout: 60)
        _ = await shell.run("/usr/bin/defaults write /Users/\(account)/Library/Preferences/com.apple.assistant.support.plist 'Assistant Enabled' -bool false; /usr/bin/defaults write /Users/\(account)/Library/Preferences/com.apple.Siri.plist StatusMenuVisible -bool false; /usr/bin/defaults write /Users/\(account)/Library/Preferences/com.apple.SetupAssistant.plist DidSeeSiriSetup -bool true", timeout: 60)
        _ = await shell.run("/usr/bin/defaults write /var/db/locationd/Library/Preferences/ByHost/com.apple.locationd LocationServicesEnabled -int 0", timeout: 60)
        _ = await shell.run("/usr/sbin/chown -R 501:20 /Users/\(account)/Library/Preferences", timeout: 120)

        // Auto-login: the login window starts the desktop as this user with no password
        // prompt. macOS reads /etc/kcpassword, the password XORed with a fixed 11-byte key
        // and padded with zeros to a multiple of 11. It is sent in short base64 pieces and
        // the serial ring is emptied after every command.
        guard let cleaned = await shell.run("/bin/rm -f /etc/kcpassword", timeout: 60), cleaned == 0 else {
            return await fail("The Mac auto-login could not be prepared. macOS will show Setup Assistant instead.")
        }
        let key: [UInt8] = [0x7D, 0x89, 0x52, 0x23, 0xD2, 0xBC, 0xDD, 0xEA, 0xA3, 0xB9, 0x1F]
        var plain = Array(password.utf8)
        while plain.count % key.count != 0 { plain.append(0) }
        var mixed = [UInt8](repeating: 0, count: plain.count)
        for index in plain.indices { mixed[index] = plain[index] ^ key[index % key.count] }
        let encoded = Data(mixed).base64EncodedString()
        var start = encoded.startIndex
        while start < encoded.endIndex {
            if Task.isCancelled {
                await stopMachine()
                henge_vm_serial_clear()
                return .cancelled
            }
            let end = encoded.index(start, offsetBy: 400, limitedBy: encoded.endIndex) ?? encoded.endIndex
            let piece = String(encoded[start..<end])
            guard let wrote = await shell.run("/bin/echo '\(piece)' | /usr/bin/base64 -D >> /etc/kcpassword", timeout: 60), wrote == 0 else {
                return await fail("The Mac auto-login file could not be written. macOS will show Setup Assistant instead.")
            }
            start = end
        }
        let autoLogin = "/bin/chmod 600 /etc/kcpassword && /usr/sbin/chown root:wheel /etc/kcpassword" +
            " && /usr/bin/defaults write /Library/Preferences/com.apple.loginwindow.plist autoLoginUser -string \(quote(account))"
        guard let auto = await shell.run(autoLogin, timeout: 60), auto == 0 else {
            return await fail("The Mac auto-login could not be set. macOS will show Setup Assistant instead.")
        }

        // The marker that tells macOS setup is done. Written last, so a failure before it
        // leaves Setup Assistant as the fallback.
        progress("Writing the setup-done flag.")
        let done = "/usr/bin/touch /private/var/db/.AppleSetupDone && /bin/chmod 644 /private/var/db/.AppleSetupDone && /usr/sbin/chown root:wheel /private/var/db/.AppleSetupDone"
        guard let marked = await shell.run(done, timeout: 60), marked == 0 else {
            return await fail("The setup-done flag (.AppleSetupDone) could not be written. macOS will show Setup Assistant instead.")
        }
        progress("Restarting the Mac.")
        HengeLog.log("vibe", "account setup: account created, restarting the Mac")
        await shell.send("sync; reboot\r")
        await waitUntilStopped(timeout: 150)
        await stopMachine()
        henge_vm_serial_clear()
        return .created
    }

    /// Stops the provisioning boot and returns a plain failure line. Never includes a command.
    private static func fail(_ line: String) async -> Outcome {
        await stopMachine()
        henge_vm_serial_clear()
        HengeLog.log("vibe", "account setup: failed: \(line)")
        return .failed(line)
    }

    private static func stopMachine() async {
        let state = henge_vm_state()
        if state == 1 || state == 4 { henge_vm_stop() }
        for _ in 0..<120 {
            let now = henge_vm_state()
            if now == 0 || now == 2 { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private static func waitUntilStopped(timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let state = henge_vm_state()
            if state == 0 || state == 2 { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    /// A single-quoted shell word, safe for spaces and quotes in a full name or a password.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// The serial side of the single-user shell: reads the captured UART ring, waits for
/// patterns, and types commands. Every command ends with an echo of a random marker and
/// "$?", so its exit status comes back without relying on the prompt text. The buffer is
/// emptied after every command (the shell echoes commands, and a password can be in one).
@MainActor
private final class ProvisionShell {
    private var buffer = Data()

    init() { buffer.reserveCapacity(8192) }

    private func drain() {
        var chunk = [CChar](repeating: 0, count: 4096)
        let n = henge_vm_serial_read(&chunk, Int32(chunk.count))
        if n > 0 { buffer.append(contentsOf: chunk.prefix(Int(n)).map { UInt8(bitPattern: $0) }) }
        if buffer.count > 131_072 { buffer.removeFirst(buffer.count - 65_536) }
    }

    private var text: String { String(decoding: buffer, as: UTF8.self) }

    /// Waits until the captured output matches a regular expression. False on timeout,
    /// cancellation, or when the Mac is no longer running.
    func wait(matching pattern: String, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled || henge_vm_state() != 1 { return false }
            drain()
            if text.range(of: pattern, options: .regularExpression) != nil { return true }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return false
    }

    /// Types text into the serial port in small pieces, so the guest's small receive FIFO
    /// keeps up. Line endings must already be "\r" where Enter is wanted.
    func send(_ line: String) async {
        let bytes = Array(line.utf8)
        var offset = 0
        while offset < bytes.count {
            if Task.isCancelled || henge_vm_state() != 1 { return }
            let end = min(offset + 128, bytes.count)
            let chunk = Array(bytes[offset..<end])
            let written = chunk.withUnsafeBytes { raw -> Int32 in
                guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return -1 }
                return henge_vm_serial_write(base, Int32(chunk.count))
            }
            offset = end
            if written < 0 { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Runs one shell command and returns its exit status, or nil on timeout, cancellation
    /// or when the Mac stopped. Never prints the command or its output.
    func run(_ command: String, timeout: TimeInterval) async -> Int32? {
        let token = Int.random(in: 100_000...999_999)
        let marker = "__VDONE\(token)__"
        buffer.removeAll(keepingCapacity: true)
        await send(command + "; echo " + marker + "$?\r")
        let deadline = Date().addingTimeInterval(timeout)
        let pattern = marker + "([0-9]+)"
        while Date() < deadline {
            if Task.isCancelled || henge_vm_state() != 1 {
                buffer.removeAll(keepingCapacity: true)
                return nil
            }
            drain()
            if let found = text.range(of: pattern, options: .regularExpression) {
                let digits = text[found].dropFirst(marker.count)
                buffer.removeAll(keepingCapacity: true)
                return Int32(digits) ?? 1
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        buffer.removeAll(keepingCapacity: true)
        return nil
    }
}
