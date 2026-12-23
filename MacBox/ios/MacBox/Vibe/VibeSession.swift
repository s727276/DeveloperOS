import Foundation
import SwiftUI
import UIKit

/// Owns the hidden Mac. The Mac has no window: no layer is attached to the engine, so macOS
/// draws only into the engine's own frame buffer and the user never sees its desktop.
/// MacBox has no chat and no AI: the Mac is controlled by hand with the Mac keys, trackpad and web remote.
@MainActor
final class VibeSession: ObservableObject {
    static let shared = VibeSession()
    private static let safeStartKey = "vibe.safeStart"
    /// Safe mode is on for the next and later starts. MacBox turns it on by itself after a crash.
    private static var safeStart: Bool {
        get { UserDefaults.standard.bool(forKey: safeStartKey) }
        set { UserDefaults.standard.set(newValue, forKey: safeStartKey) }
    }

    @Published private(set) var vmState: Int32 = 0
    @Published private(set) var agentReady = false
    @Published private(set) var busy = false
    @Published var builtIPA: URL?
    @Published private(set) var bootNote: String?
    @Published private(set) var bootProgress: Double?
    @Published private(set) var bootStageText: String?
    @Published private(set) var jitReady = false
    @Published private(set) var hasMachine = false
    @Published private(set) var errorNote: String?
    /// Safe mode is on for the next start: 2 CPUs, a smaller screen, at most 4 GB of memory, lighter graphics.
    @Published private(set) var safeModeOn = false
    /// Plain reason and last guest state from the last stop, shown on the Mac tab.
    @Published private(set) var stopInfo: String?
    let activeJobId: String? = nil
    private var pipelineJobId: String?
    private var pipelineOutput = ""
    private var pipelineContinuation: CheckedContinuation<(ok: Bool, output: String), Never>?

    private var activated = false
    private var wantsRunning = false
    private var monitorTask: Task<Void, Never>?
    private var bootTask: Task<Void, Never>?
    private var helperSetupTask: Task<Void, Never>?
    var axJobId: String?
    var axContinuation: CheckedContinuation<[String: Any]?, Never>?
    var lastReadDetail = ""
    private var dropTask: Task<Void, Never>?
    var setupDisplayWidth = 0
    var setupDisplayHeight = 0
    // The last screen the web remote read, so its buttons stay in step with its picture.
    var webView: MacScreenReading?
    var webViewAt = Date.distantPast
    private var eventCursor: UInt64 = 0
    private var activeSince: Date?
    private var bootStartedAt = Date()
    private var lastAnnouncement = ""
    // Boot progress comes from real signals: the kernel boot screen and its bar, the start of
    // macOS graphics and the first agent heartbeat. Time only moves the bar between those signals.
    private var bootFraction = 0.04
    private var bootKernelAt: Date?
    private var bootGraphicsAt: Date?
    private var bootWaitingNoted = false
    // Last boot step written to Documents/henge.log, so a kill at boot shows where it stopped.
    private var bootLogTick = 0
    private var bootLoggedState: Int32 = -1
    private var bootMeasuredBar: Double?
    private var bootLastSampleAt = Date.distantPast
    private var bootAnnouncedPercent = 0
    private var bootDoneAt: Date?

    private init() {
        VibeLidLock.shared.start(session: self)
    }

    var macStatusText: String {
        if !jitReady { return "JIT is off" }
        if !hasMachine { return "No Mac yet" }
        if agentReady { return "Mac ready" }
        if vmState == 1 || vmState == 3 || vmState == 4 { return "Mac starting" }
        return "Mac stopped"
    }

    var macStatusDetail: String {
        let base: String
        if !jitReady { base = "Turn on JIT so the Mac can run." }
        else if !hasMachine { base = "Install macOS in Settings first." }
        else if agentReady { base = "The Mac helper is ready. Use the Mac keys, trackpad or web remote." }
        else if vmState == 2, let stopInfo { base = stopInfo }
        else if let bootNote { base = bootNote }
        else if vmState == 2 { base = "Tap Start Mac to start it again." }
        else { base = "The Mac is starting." }
        return "\(base) \(Entitlements.limitLine)"
    }

    func activate() {
        guard !activated else { return }
        activated = true
        HengeLog.log("vibe", "activate: session starting")
        builtIPA = Sharing.newestIPA()
        safeModeOn = Self.safeStart
        wantsRunning = true
        if VibeSettings.webRemoteOn { VibeWebRemote.shared.start() }
        VibeKeepAwake.shared.refresh()
        monitorTask = Task { [weak self] in await self?.monitor() }
        dropTask = Task { [weak self] in
            while !Task.isCancelled {
                let copied = await Task.detached(priority: .utility) { Sharing.syncDropToShared() }.value
                guard let self, !Task.isCancelled else { return }
                if !copied.isEmpty || self.builtIPA == nil {
                    self.builtIPA = Sharing.newestIPA()
                }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
            }
        }
    }

    // MARK: The monitor and the hidden Mac

    private func monitor() async {
        while !Task.isCancelled {
            // Read JIT readiness off the main thread: before iOS 26 the first check can claim
            // the JIT region, which takes a second or two.
            let ready = await Task.detached(priority: .utility) { JITBootstrap.ready }.value
            jitReady = ready
            hasMachine = !Machines.shared.all.isEmpty
            vmState = henge_vm_state()
            // Keep the phone alive while the Mac runs, if Andrew turned on Keep awake.
            VibeKeepAwake.shared.setMacRunning(vmState == 1 || vmState == 3 || vmState == 4)
            if wantsRunning, jitReady, hasMachine, bootTask == nil, henge_vm_can_start() != 0 {
                startBoot()
            }
            if busy, let activeSince, Date().timeIntervalSince(activeSince) > 1500 {
                finishBusy()
                note("The Mac helper did not answer for a long time. I stopped waiting. Check that the Mac is still running, then try again.")
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
    }

    private func startBoot() {
        guard bootTask == nil else { return }
        errorNote = nil
        HengeLog.log("vibe", "boot: startBoot")
        bootTask = Task { [weak self] in await self?.runHiddenMac() }
    }

    /// A smaller screen for safe mode: 1280 wide, same shape, rounded to 8 pixels.
    static func safeScreen(_ screen: (width: Int, height: Int)) -> (width: Int, height: Int) {
        let w = 1280
        let ratio = Double(screen.height) / Double(max(screen.width, 1))
        let h = max(720, min(1024, Int((Double(w) * ratio / 8).rounded()) * 8))
        return (w, h)
    }

    /// Plain words for the engine's stop reason and last guest state, for the Mac tab and VoiceOver.
    static func plainStopReason(_ reason: String, _ detail: String) -> String {
        let plain: String
        switch reason {
        case "guest panic": plain = "The Mac crashed (guest panic)"
        case "guest shut down": plain = "The Mac shut down"
        case "guest requested a restart": plain = "The Mac asked to restart"
        case "stopped by host": plain = "The Mac stopped"
        case "fault on the exception vector": plain = "The Mac stopped because the guest program faulted"
        case "unsupported": plain = "The Mac stopped because the engine could not run a Mac instruction"
        case "wfi with nothing to wake it": plain = "The Mac stopped because it went to sleep and nothing woke it"
        default: plain = "The Mac stopped (\(reason))"
        }
        return detail.isEmpty ? plain + "." : "\(plain). \(detail)."
    }

    private func runHiddenMac() async {
        HengeLog.log("vibe", "boot: runHiddenMac begin")
        defer {
            bootTask = nil
            HengeLog.log("vibe", "boot: runHiddenMac end")
        }
        guard var mac = Machines.shared.all.max(by: { ($0.lastUsed ?? $0.added) < ($1.lastUsed ?? $1.added) }) else {
            HengeLog.log("vibe", "boot: no Mac is installed")
            wantsRunning = false
            return
        }
        HengeLog.log("vibe", "boot: Mac \(mac.name), ECID \(mac.formattedECID), asked RAM \(mac.ramMB) MB")
        while henge_vm_state() == 3 && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard !Task.isCancelled, wantsRunning else {
            HengeLog.log("vibe", "boot: cancelled before start (vm state \(henge_vm_state()))")
            return
        }
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        // Andrew sets up and drives the Mac himself. Start never runs the single-user account
        // setup and never types into the Mac by itself.
        let safe = Self.safeStart
        safeModeOn = safe
        stopInfo = nil
        var ram = GuestMemory.prepare(mac)
        if safe && ram > 4096 { ram = 4096 } // more conservative memory in safe mode
        guard ram >= 1024 else {
            errorNote = "There is not enough free storage for the Mac's memory."
            wantsRunning = false
            HengeLog.log("vibe", "boot: stopped, not enough room for guest RAM (\(ram) MB)")
            note(errorNote!)
            return
        }
        JITBootstrap.releaseLingeringDebugger()
        Sharing.prepare()
        EngineTuning.apply()
        let screen = safe ? Self.safeScreen(mac.screen) : mac.screen
        let cpus: Int32 = safe ? 2 : 4
        setupDisplayWidth = screen.width
        setupDisplayHeight = screen.height
        resetForNewBoot()
        henge_vm_set_display(UInt32(screen.width), UInt32(screen.height))
        henge_vm_set_display_mm(0, 0)
        if safe { henge_vm_set_low_memory_skip(1) } // lighter graphics even with the memory entitlement
        henge_vm_set_account_compat(AccountCompatibility.engineFlag)
        if mac.reportHostIdentity != true {
            henge_vm_set_hardware_identity(mac.resolvedChipName, mac.resolvedProductName, mac.resolvedModelID,
                                           mac.resolvedBoardID, mac.resolvedSerial, mac.resolvedMacAddress, mac.resolvedMLB)
            henge_vm_set_identity(nil, nil, nil)
        } else {
            let modelID = Device.snappedModelIdentifier(forOS: mac.osName)
            henge_vm_set_identity(Device.chipName, Device.marketingName, mac.reportHostModelID == true ? modelID : nil)
        }
        hv_vibe_reset()
        eventCursor = 0
        agentReady = false
        bootNote = "Starting the Mac. This can take a minute or two."
        bootStartedAt = Date()
        beginBootProgress()
        HengeLog.log("vibe", "boot: engine ready, display \(screen.width)x\(screen.height), guest RAM \(ram) MB, \(cpus) CPUs, safe mode \(safe ? "on" : "off")")
        HengeLog.setFootprintLogging(true) // one footprint line a minute, only while the Mac is starting
        HengeLog.logFootprint("boot-before")
        var buffer = [CChar](repeating: 0, count: 256)
        HengeLog.log("vibe", "boot: henge_vm_boot begin")
        let rc = henge_vm_boot(mac.rom.path, mac.disk.path, mac.aux.path, mac.ecid, mac.seed, ram, cpus, &buffer, buffer.count)
        HengeLog.log("vibe", "boot: henge_vm_boot returned \(rc)")
        if rc != 0 {
            let why = String(cString: buffer)
            HengeLog.log("vibe", "boot: start failed: \(why)")
            errorNote = why
            bootNote = nil
            clearBootProgress()
            wantsRunning = false
            agentReady = false
            HengeLog.setFootprintLogging(false)
            note("The Mac did not start. \(why)")
            return
        }
        var used = mac
        used.lastUsed = Date()
        Machines.shared.update(used)
        HengeLog.log("vibe", "boot: Mac started, waiting for macOS and the helper")
        bootNote = "Waiting for the Mac to finish starting."
        while !Task.isCancelled {
            vmState = henge_vm_state()
            if vmState != bootLoggedState {
                bootLoggedState = vmState
                HengeLog.log("vibe", "boot: state \(vmState) at \(String(format: "%.1f", Date().timeIntervalSince(bootStartedAt))) s")
            }
            pollEvents()
            let ago = hv_vibe_agent_ago()
            let ready = vmState == 1 && ago >= 0 && ago < 45
            if ready != agentReady {
                agentReady = ready
                HengeLog.log("vibe", "boot: helper ready \(ready ? "yes" : "no"), heartbeat age \(ago) s")
                if ready {
                    bootNote = nil
                    errorNote = nil
                    HengeLog.setFootprintLogging(false) // the Mac has started: no more footprint lines
                    resetForNewBoot()
                }
            }
            updateBootProgress()
            bootLogTick += 1
            HengeLog.logFootprint("boot") // written at most once every 60 s, and only while the Mac is starting
            if vmState == 2 {
                agentReady = false
                bootNote = nil
                clearBootProgress()
                helperSetupTask?.cancel()
                helperSetupTask = nil
                let outcome = henge_vm_exit_outcome()
                let reason = String(cString: henge_vm_exit_reason())
                let detail = String(cString: henge_vm_exit_detail())
                HengeLog.log("vibe", "boot: Mac stopped, outcome \(outcome), reason \(reason)\(detail.isEmpty ? "" : ", state: \(detail)")")
                if outcome == Int32(HENGE_VM_OUTCOME_RESTART.rawValue), wantsRunning {
                    note("The Mac is restarting.")
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    break
                }
                let crashed = outcome == Int32(HENGE_VM_OUTCOME_PANIC.rawValue) || outcome == Int32(HENGE_VM_OUTCOME_ERROR.rawValue)
                let stopped = Self.plainStopReason(reason, detail)
                let userStop = outcome == Int32(HENGE_VM_OUTCOME_HOST_STOP.rawValue) && !wantsRunning
                if !userStop { stopInfo = stopped }
                if crashed, wantsRunning, !Self.safeStart {
                    // Try again once with safer limits so the Mac can stay running.
                    Self.safeStart = true
                    safeModeOn = true
                    HengeLog.log("vibe", "boot: stopped while running; switching to safe mode and starting again")
                    note("\(stopped) Starting again in safe mode: 2 CPUs, a smaller screen, 4 GB of memory and lighter graphics.")
                    break
                }
                wantsRunning = false
                finishBusy()
                if userStop {
                    // Stopped by the person: no problem line.
                } else if crashed {
                    errorNote = stopped
                    note("\(stopped) Tap Start Mac to try again\(Self.safeStart ? " in safe mode" : "").")
                } else if outcome == Int32(HENGE_VM_OUTCOME_SHUTDOWN.rawValue) {
                    errorNote = nil
                    note(stopped)
                }
                break
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        HengeLog.setFootprintLogging(false)
        HengeLog.log("vibe", "boot: loop ended, cancelled \(Task.isCancelled)")
    }

    /// The manual **Set up Mac helper** button in Settings and on the Mac tab. It opens
    /// Terminal in the Mac through Spotlight and types the helper setup command once, then
    /// presses Return. It runs only when the user taps the button. Start Mac and the boot loop
    /// never type a password, open Terminal or type the command by themselves.
    func setUpMacHelper() {
        guard vmState == 1 else {
            note("The Mac is not running. Start the Mac first.")
            return
        }
        if agentReady {
            note("The Mac helper is ready.")
            return
        }
        guard helperSetupTask == nil else {
            note("The Mac helper setup is already running.")
            return
        }
        bootNote = "Setting up the Mac helper in the Mac."
        HengeLog.log("vibe", "helper setup: manual start")
        note("Setting up the Mac helper. Terminal opens in the Mac and the setup command is typed. If macOS asks about henge-agent or local networks, choose Allow.")
        helperSetupTask = Task { @MainActor [weak self] in
            await Self.typeHelperSetup()
            guard let self else { return }
            self.helperSetupTask = nil
            HengeLog.log("vibe", "helper setup: command typed, helper ready \(self.agentReady ? "yes" : "no")")
            guard !Task.isCancelled, self.vmState == 1 else { return }
            if self.agentReady {
                self.bootNote = nil
            } else {
                self.note("The Mac helper setup command was typed. Wait a moment. If the helper still does not answer, tap Set up Mac helper again.")
            }
        }
    }

    private static func typeHelperSetup() async {
        guard !Task.isCancelled else { return }
        Keys.press(Keys.escape)
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard !Task.isCancelled else { return }
        Keys.chord(Keys.command, " ")
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        guard !Task.isCancelled else { return }
        await Keys.typeSlowly("Terminal")
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        guard !Task.isCancelled else { return }
        Keys.press(28)
        try? await Task.sleep(nanoseconds: 20_000_000_000)
        guard !Task.isCancelled else { return }
        await Keys.typeSlowly(Sharing.setUpCommand)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        guard !Task.isCancelled else { return }
        Keys.press(28)
    }

    // MARK: Jobs and events

    private func pollEvents() {
        var next = eventCursor
        guard let pointer = hv_vibe_take_events(eventCursor, &next) else { return }
        let text = String(cString: pointer)
        hv_vibe_free(UnsafeMutableRawPointer(pointer))
        eventCursor = next
        for line in text.split(separator: "\n") {
            guard let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let event = obj["event"] as? [String: Any] else { continue }
            let jobId = event["jobId"] as? String ?? ""
            let kind = event["kind"] as? String ?? "status"
            let body = (event["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let pipelineJobId, jobId == pipelineJobId {
                switch kind {
                case "output", "status":
                    if !body.isEmpty { pipelineOutput += (pipelineOutput.isEmpty ? "" : "\n") + body }
                case "result":
                    let lower = body.lowercased()
                    let failed = lower.contains("failed") || lower.contains("stopped.") || lower.contains("could not")
                    if failed, !body.isEmpty { pipelineOutput += (pipelineOutput.isEmpty ? "" : "\n") + body }
                    finishPipelineJob(ok: !failed, result: body)
                case "error":
                    finishPipelineJob(ok: false, result: body)
                default:
                    break
                }
                continue
            }
            // Screen accessibility reads use their own job id.
            if let axJobId, jobId == axJobId {
                if kind == "elements" {
                    let parsed = body.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                    resumeAX(parsed)
                }
                continue
            }
        }
    }

    /// Runs one plan of shell steps on the Mac, for the Settings buttons that need the Mac helper.
    func runMacPlan(summary: String, steps: [(purpose: String, command: String)]) async -> (ok: Bool, output: String) {
        let plans: [[String: Any]] = steps.map { ["purpose": $0.purpose, "command": $0.command] }
        return await runMacPipeline(summary: summary, planSteps: plans)
    }


    /// Runs one plan of shell steps on the Mac through the helper and collects the output.
    /// No model call is made here; the step was chosen by the app.
    func runMacPipeline(summary: String, planSteps: [[String: Any]]) async -> (ok: Bool, output: String) {
        guard agentReady, vmState == 1 else {
            return (false, "The Mac is not ready yet. Start the Mac and wait for the helper.")
        }
        guard pipelineJobId == nil else {
            return (false, "Another task is still running. Wait for it to finish, then try again.")
        }
        let id = UUID().uuidString
        let job: [String: Any] = ["id": id,
                                  "prompt": summary,
                                  "mode": "applePlan",
                                  "summary": summary,
                                  "plan": planSteps,
                                  "sudoPassword": VibeSettings.macPassword,
                                  "workspace": "Henge",
                                  "maxSteps": 8]
        guard let data = try? JSONSerialization.data(withJSONObject: job), let json = String(data: data, encoding: .utf8) else {
            return (false, "I could not prepare the request.")
        }
        pipelineJobId = id
        pipelineOutput = ""
        let queued = json.withCString { hv_vibe_put_job($0) }
        guard queued == 0 else {
            pipelineJobId = nil
            return (false, queued == -2 ? "The Mac is still busy with another job." : "I could not give the request to the Mac helper.")
        }
        busy = true
        activeSince = Date()
        return await withCheckedContinuation { cont in
            pipelineContinuation = cont
        }
    }

    private func finishPipelineJob(ok: Bool, result: String) {
        guard let cont = pipelineContinuation else { return }
        pipelineContinuation = nil
        pipelineJobId = nil
        busy = false
        activeSince = nil
        var output = pipelineOutput
        if !ok, !result.isEmpty { output += (output.isEmpty ? "" : "\n") + result }
        pipelineOutput = ""
        cont.resume(returning: (ok, output))
    }

    private func finishBusy() {
        busy = false
        activeSince = nil
    }

    func resumeAX(_ json: [String: Any]?) {
        axJobId = nil
        let cont = axContinuation
        axContinuation = nil
        cont?.resume(returning: json)
    }

    /// Shows one short line as the Mac status and speaks it through VoiceOver.
    func note(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        bootNote = clean
        announce(clean)
    }

    func announce(_ text: String) {
        guard text != lastAnnouncement else { return }
        lastAnnouncement = text
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    // MARK: User controls

    func startMac() {
        HengeLog.log("vibe", "startMac requested (vm state \(henge_vm_state()))")
        wantsRunning = true
        errorNote = nil
        stopInfo = nil
        bootStartedAt = Date()
        resetForNewBoot()
        clearBootProgress()
        note("Starting the Mac.")
    }

    func stopMac() {
        HengeLog.log("vibe", "stopMac requested (vm state \(henge_vm_state()))")
        if let pipelineJobId {
            hv_vibe_cancel(pipelineJobId)
            finishPipelineJob(ok: false, result: "The Mac stopped.")
        }
        helperSetupTask?.cancel()
        helperSetupTask = nil
        wantsRunning = false
        bootNote = nil
        stopInfo = nil
        clearBootProgress()
        resetForNewBoot()
        VibeKeepAwake.shared.setMacRunning(false)
        agentReady = false
        if henge_vm_state() == 1 || henge_vm_state() == 4 {
            henge_vm_stop()
            note("Stopping the Mac.")
        }
    }

    /// Turns safe mode on or off for the next and later starts.
    func setSafeMode(_ on: Bool) {
        Self.safeStart = on
        safeModeOn = on
        HengeLog.log("vibe", "safe mode \(on ? "on" : "off")")
        note(on ? "Safe mode is on. The next start uses 2 CPUs, a smaller screen, 4 GB of memory and lighter graphics."
                : "Safe mode is off. The next start uses the normal settings.")
    }

    /// Settings, Mac account, **Set up the Mac account and skip Setup Assistant**. It runs
    /// only when the user taps the button; Start Mac never runs it. It runs the single-user
    /// account setup (VibeProvision.swift) on the newest Mac, stops the running Mac first,
    /// shows each step as the Mac status and speaks it, and starts the Mac normally at the end.
    /// The password never appears in a status line or a log.
    func setUpMacAccountAndRestart() async -> String {
        guard !VibeProvision.isRunning else { return "The Mac account setup is already running." }
        let fullName = VibeSettings.setupFullName
        let accountName = VibeSettings.setupAccountName
        let password = VibeSettings.setupPassword
        if fullName.isEmpty || accountName.isEmpty || password.isEmpty {
            return fullName.isEmpty && accountName.isEmpty && password.isEmpty
                ? "No Mac account is saved. Open Settings, Mac account, and save your full name, account name and password first."
                : "The saved Mac account is not complete. Open Settings, Mac account, and save your full name, account name and password first."
        }
        guard var mac = Machines.shared.all.max(by: { ($0.lastUsed ?? $0.added) < ($1.lastUsed ?? $1.added) }) else {
            return "There is no Mac yet. Install macOS first, then try again."
        }
        let before = henge_vm_state()
        let wasRunning = before == 1 || before == 4
        stopMac()
        bootTask?.cancel()
        bootTask = nil
        for _ in 0..<150 {
            let state = henge_vm_state()
            if state == 0 || state == 2 { break }
            if state == 1 || state == 4 {
                stopMac()
                bootTask?.cancel()
                bootTask = nil
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard henge_vm_state() == 0 || henge_vm_state() == 2 else {
            startMac()
            return "The Mac did not stop, so the account setup did not start. Wait a moment, then try again."
        }
        // Let the cancelled boot task finish its cleanup before the setup takes over.
        try? await Task.sleep(nanoseconds: 700_000_000)
        var steps: [String] = []
        if wasRunning { steps.append("Stopped the Mac.") }
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        let outcome = await VibeProvision.run(mac: mac) { [weak self] line in
            guard let self else { return }
            self.bootNote = line
            steps.append(line)
            self.note(line)
        }
        if case .cancelled = outcome {
            startMac()
            return "The Mac account setup was cancelled. The Mac is starting normally."
        }
        mac.lastUsed = Date()
        Machines.shared.update(mac)
        let done = steps.joined(separator: " ")
        let result: String
        switch outcome {
        case .created:
            result = (done.isEmpty ? "" : done + " ") + "Mac account ready. The Mac restarts at the desktop as \(accountName), with no Setup Assistant."
        case .alreadySetUp:
            result = "This Mac is already set up, so the setup-done flag was not changed. The Mac is starting normally."
        case .skipped(let line):
            result = line
        case .failed(let reason):
            result = (done.isEmpty ? "" : done + " ") + "Setup stopped: \(reason) The Mac is starting normally. Tap Set up the Mac account and skip Setup Assistant again to retry."
        case .cancelled:
            result = "The Mac account setup was cancelled. The Mac is starting normally."
        }
        note(result)
        startMac()
        return result
    }

    func clearError() {
        errorNote = nil
    }

    // MARK: Boot progress

    private func beginBootProgress() {
        bootFraction = 0.04
        bootKernelAt = nil
        bootGraphicsAt = nil
        bootWaitingNoted = false
        bootLogTick = 0
        bootLoggedState = -1
        bootMeasuredBar = nil
        bootLastSampleAt = Date.distantPast
        bootAnnouncedPercent = 0
        bootDoneAt = nil
        bootProgress = bootFraction
        bootStageText = "Starting the Mac."
    }

    private func clearBootProgress() {
        bootProgress = nil
        bootStageText = nil
        bootDoneAt = nil
    }

    /// Moves the bar from real boot signals, with time only between signals. Never goes back.
    private func updateBootProgress() {
        guard bootProgress != nil else { return }
        let now = Date()
        if agentReady {
            if bootDoneAt == nil {
                bootDoneAt = now
                bootFraction = 1.0
                bootProgress = 1.0
                bootStageText = "The Mac is ready."
                bootAnnouncedPercent = 100
                announce("Mac boot progress: 100 percent. The Mac is ready.")
            } else if let bootDoneAt, now.timeIntervalSince(bootDoneAt) > 2.0 {
                clearBootProgress()
            }
            return
        }

        // The Mac has drawn a screen but the helper has not answered yet, for example while the
        // user sets up the Mac by hand. Stop the bar and leave a plain status line. Nothing is
        // spoken, and the app does not read or describe the Mac screen.
        if let graphicsAt = bootGraphicsAt, now.timeIntervalSince(graphicsAt) > 75 {
            if !bootWaitingNoted {
                bootWaitingNoted = true
                HengeLog.log("vibe", "boot: 75 s past macOS graphics with no helper; progress cleared")
                bootProgress = nil
                bootStageText = nil
                bootNote = "The Mac is running. Use the Mac keys, trackpad or web remote."
            }
            return
        }

        let elapsed = now.timeIntervalSince(bootStartedAt)
        if now.timeIntervalSince(bootLastSampleAt) >= 1.0 {
            bootLastSampleAt = now
            if let sample = VibeBootProgress.sample() {
                if sample.graphicsStarted {
                    if bootGraphicsAt == nil { bootGraphicsAt = now }
                } else {
                    if bootKernelAt == nil { bootKernelAt = now }
                    if let bar = sample.barFraction { bootMeasuredBar = bar }
                }
            }
        }

        // Stage 1: the virtual machine starts.
        var stage = 0.04 + min(max(elapsed / 20.0, 0), 1) * 0.05
        // Stage 2: the guest kernel runs.
        if henge_vm_blocks() > 0 || henge_vm_guest_el0() != 0 { stage = max(stage, 0.10) }
        // Stage 3: the kernel boot screen is up; Apple's bar maps to 18...60 percent.
        if let kernelAt = bootKernelAt {
            let since = now.timeIntervalSince(kernelAt)
            var kernelStage = 0.18 + min(since / 90.0, 1) * 0.34
            if let bar = bootMeasuredBar { kernelStage = max(kernelStage, 0.18 + bar * 0.42) }
            stage = max(stage, kernelStage)
        }
        // Stage 4: macOS graphics (login screen, Setup Assistant or desktop) starts drawing.
        if let graphicsAt = bootGraphicsAt {
            let since = now.timeIntervalSince(graphicsAt)
            stage = max(stage, 0.68 + min(since / 40.0, 1) * 0.08)
        }
        stage = min(max(stage, bootFraction), 0.97)
        bootFraction = stage
        bootProgress = stage

        let text: String
        if bootGraphicsAt != nil { text = "The macOS screen is starting." }
        else if bootKernelAt != nil { text = "macOS is loading." }
        else if henge_vm_blocks() > 0 { text = "The Mac is starting." }
        else { text = "Starting the Mac." }
        if bootStageText != text { bootStageText = text }

        // Speak only at quarter marks, and never jump over one silently.
        let percent = Int(stage * 100)
        var crossed = 0
        for mark in [25, 50, 75] where bootAnnouncedPercent < mark && percent >= mark { crossed = mark }
        if crossed > 0 {
            bootAnnouncedPercent = crossed
            let line: String
            if crossed == 75 { line = "The macOS screen is starting." }
            else { line = "macOS is loading." }
            announce("Mac boot progress: \(crossed) percent. \(line)")
        }
    }

    // MARK: Cleanup between boots

    /// The Mac stopped, restarted or changed hands: let go of held keys and go back to Mac typing.
    private func resetForNewBoot() {
        MacKeyboardState.shared.resetForStoppedMac()
    }
}
