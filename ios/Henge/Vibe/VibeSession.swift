import Foundation
import SwiftUI
import UIKit

/// Owns the hidden Mac and the conversation. The Mac has no window: no layer is attached to the
/// engine, so macOS draws only into the engine's own frame buffer and the user never sees its desktop.
@MainActor
final class VibeSession: ObservableObject {
    static let shared = VibeSession()

    @Published private(set) var messages: [VibeMessage] = []
    @Published private(set) var vmState: Int32 = 0
    @Published private(set) var agentReady = false
    @Published private(set) var busy = false
    @Published var planning = false
    @Published var builtIPA: URL?
    @Published private(set) var bootNote: String?
    @Published private(set) var bootProgress: Double?
    @Published private(set) var bootStageText: String?
    @Published private(set) var jitReady = false
    @Published private(set) var hasMachine = false
    @Published private(set) var errorNote: String?
    @Published private(set) var activeJobId: String?
    @Published private(set) var setupScreen: VibeSetup.Screen?
    @Published private(set) var setupActive = false
    @Published private(set) var setupNeedsYou = false
    @Published var setupActing = false
    /// True after Andrew turns on the Mac's own VoiceOver. Automatic setup clicks pause while it is on.
    @Published private(set) var macVoiceOverOn = false
    /// Agent switch (1.5.0). On by default. When off, the agent never touches the Mac.
    @Published private(set) var agentOn = VibeSettings.agentOn
    @Published var pendingApproval: VibeInstallRequest?
    let buildLoop = VibeBuildLoop()
    private var pipelineJobId: String?
    private var pipelineOutput = ""
    private var pipelineContinuation: CheckedContinuation<(ok: Bool, output: String), Never>?

    private var activated = false
    private var activeVoiceOverChange: Bool?
    private var wantsRunning = false
    private var monitorTask: Task<Void, Never>?
    private var bootTask: Task<Void, Never>?
    private var bootstrapTask: Task<Void, Never>?
    private var setupTask: Task<Void, Never>?
    var axJobId: String?
    var axContinuation: CheckedContinuation<[String: Any]?, Never>?
    // The screen the chat last read, so plain words like "United States" or "Continue" can pick it.
    var liveScreen: MacScreenReading?
    var screenAwaitingAnswer = false
    var lastScreenPosted = ""
    var lastScreenPostedAt = Date.distantPast
    var lastReadDetail = ""
    private var dropTask: Task<Void, Never>?
    var setupDisplayWidth = 0
    var setupDisplayHeight = 0
    // The last screen the web remote read, so its buttons stay in step with its picture.
    var webView: MacScreenReading?
    var webViewAt = Date.distantPast
    var setupAutoPausedUntil = Date.distantPast
    private var setupLastStepKey = ""
    private var setupWaitingSince = Date()
    private var setupWaitingPosted = false
    private var stalledSetupNotified = false
    struct PendingPrompt {
        let prompt: String
        let plan: AppleModelPlanner.Plan?
        /// Set by a direct VoiceOver command: true to turn it on, false to turn it off.
        let voiceOver: Bool?
    }
    var pendingPrompts: [PendingPrompt] = []
    // Local model agent (2.5.0): the brain runs on this iPhone. Turns wait in this queue.
    var pendingLocalPrompts: [String] = []
    var localTurnTask: Task<Void, Never>?
    var localApprovalContinuation: CheckedContinuation<Bool, Never>?
    /// What the agent saw on the Mac screen and did, kept across turns so it needs no second model.
    var agentMemory: [String] = []
    static let agentMemoryKey = "vibe.agent.memory"
    private var eventCursor: UInt64 = 0
    private var activeSince: Date?
    private var bootStartedAt = Date()
    private var bootstrapAttempts = 0
    private var nextBootstrapAt = Date.distantPast
    private var loginTried = false
    private var lastAnnouncement = ""
    // Boot progress comes from real signals: the kernel boot screen and its bar, the start of
    // macOS graphics, the automatic sign-in and helper steps, and the first agent heartbeat.
    // Time only moves the bar between those signals.
    private var bootFraction = 0.04
    private var bootKernelAt: Date?
    private var bootGraphicsAt: Date?
    private var bootLoginAt: Date?
    private var bootHelperAt: Date?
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
        if !jitReady { return "Turn on JIT so the Mac can run." }
        if !hasMachine { return "Install macOS in Settings first." }
        if agentReady {
            return agentOn
                ? "The agent is ready. Send a prompt."
                : "Agent off. You control the Mac by hand. Use the Mac keys, trackpad or web remote."
        }
        if vmState == 1, !agentOn {
            return "Agent off. You control the Mac by hand. Use the Mac keys, trackpad or web remote."
        }
        if let bootNote { return bootNote }
        if vmState == 2 { return "Tap Start Mac to start it again." }
        return "The Mac is starting."
    }

    var canSend: Bool {
        !busy && !planning
    }

    func activate() {
        guard !activated else { return }
        activated = true
        messages = VibeHistory.load()
        agentMemory = Array((UserDefaults.standard.stringArray(forKey: Self.agentMemoryKey) ?? []).suffix(VibeLocalBrain.maxMemoryEntries))
        if messages.isEmpty {
            messages = [VibeMessage(role: .agent, kind: .status,
                                    text: "Hi. Tell me what to build or install. I will do the work on the hidden Mac. Your finished files will appear in the Projects tab and in Files, under Developer OS, Shared.")]
        }
        builtIPA = Sharing.newestIPA()
        wantsRunning = true
        if VibeSettings.webRemoteOn { VibeWebRemote.shared.start() }
        VibeKeepAwake.shared.refresh()
        monitorTask = Task { [weak self] in await self?.monitor() }
        setupTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled else { return }
                await self.setupTick()
            }
        }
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
            if agentReady, !busy, !pendingPrompts.isEmpty {
                dispatchNext()
            }
            if !planning, !busy, activeJobId == nil, pipelineJobId == nil, localTurnTask == nil, !pendingLocalPrompts.isEmpty {
                dispatchLocalPrompt()
            }
            if busy, let activeSince, Date().timeIntervalSince(activeSince) > 1500 {
                finishBusy()
                add(.agent, .error, "The Mac helper did not answer for a long time. I stopped waiting. Check that the Mac is still running, then try again.")
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
    }

    private func startBoot() {
        guard bootTask == nil else { return }
        errorNote = nil
        bootTask = Task { [weak self] in await self?.runHiddenMac() }
    }

    private func runHiddenMac() async {
        defer { bootTask = nil }
        guard var mac = Machines.shared.all.max(by: { ($0.lastUsed ?? $0.added) < ($1.lastUsed ?? $1.added) }) else {
            wantsRunning = false
            return
        }
        while henge_vm_state() == 3 && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard !Task.isCancelled, wantsRunning else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        // 2.6.0: a Mac installed with a saved account gets that account and .AppleSetupDone
        // before its first normal start, so Setup Assistant is skipped. No agent turn is used
        // and nothing is added to the agent's chat history; only short spoken status lines.
        // 2.6.2: a complete saved account at Start time is enough, even when the Mac was
        // installed by an older version or before the account was saved. The result is saved
        // in vibeSetupChecked so a failed run does not repeat on every Start; the Settings
        // button Set up the Mac account and skip Setup Assistant can run it again at any time.
        let needsAccountSetup = mac.vibeSetupPending == true ||
            (mac.vibeSetupChecked != true && VibeSettings.hasSetupAccount)
        if needsAccountSetup {
            bootNote = "Setting up the Mac account before the Mac starts. This can take several minutes."
            add(.agent, .status, "Setting up your Mac account before the Mac starts. This can take several minutes.")
            let outcome = await VibeProvision.run(mac: mac) { [weak self] line in
                self?.bootNote = line
                self?.add(.agent, .status, line)
            }
            if Task.isCancelled || !wantsRunning { return } // the flags stay: retry on the next start
            if case .cancelled = outcome {
                wantsRunning = false
                return
            }
            mac.vibeSetupPending = false
            if case .skipped = outcome {
                // No complete saved account: leave the Mac unchecked, so a later Start with a
                // saved account still runs the setup.
            } else {
                mac.vibeSetupChecked = true
            }
            Machines.shared.update(mac)
            switch outcome {
            case .created:
                bootNote = "Mac account ready. Starting the Mac at the desktop."
                add(.agent, .status, "Mac account ready. The Mac starts at the desktop as \(VibeSettings.setupAccountName), with no Setup Assistant.")
            case .alreadySetUp:
                add(.agent, .status, "This Mac is already set up. Nothing was changed.")
            case .skipped(let line):
                add(.agent, .status, line)
            case .failed(let reason):
                add(.agent, .status, "Mac account setup did not finish. macOS will show Setup Assistant. Use Set up the Mac account and skip Setup Assistant or Fill Mac account in Setup Assistant in Settings. \(reason)")
            case .cancelled:
                break
            }
        }
        let ram = GuestMemory.prepare(mac)
        guard ram >= 1024 else {
            errorNote = "There is not enough free storage for the Mac's memory."
            wantsRunning = false
            add(.agent, .error, errorNote!)
            return
        }
        JITBootstrap.releaseLingeringDebugger()
        Sharing.prepare()
        EngineTuning.apply()
        setupDisplayWidth = mac.screen.width
        setupDisplayHeight = mac.screen.height
        resetSetup()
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
        hv_vibe_reset()
        eventCursor = 0
        agentReady = false
        bootNote = "Starting the Mac. This can take a minute or two."
        bootStartedAt = Date()
        bootstrapAttempts = 0
        nextBootstrapAt = Date.distantPast
        loginTried = false
        stalledSetupNotified = false
        beginBootProgress()
        var buffer = [CChar](repeating: 0, count: 256)
        let rc = henge_vm_boot(mac.rom.path, mac.disk.path, mac.aux.path, mac.ecid, mac.seed, ram, 4, &buffer, buffer.count)
        if rc != 0 {
            let why = String(cString: buffer)
            errorNote = why
            bootNote = nil
            clearBootProgress()
            wantsRunning = false
            agentReady = false
            add(.agent, .error, "The Mac did not start. \(why)")
            return
        }
        var used = mac
        used.lastUsed = Date()
        Machines.shared.update(used)
        bootNote = "Waiting for the Mac to finish starting."
        while !Task.isCancelled {
            vmState = henge_vm_state()
            pollEvents()
            let ago = hv_vibe_agent_ago()
            let ready = vmState == 1 && ago >= 0 && ago < 45
            if ready != agentReady {
                agentReady = ready
                if ready {
                    bootNote = nil
                    bootstrapTask?.cancel()
                    bootstrapTask = nil
                    errorNote = nil
                    resetSetup()
                }
            }
            if ready {
                bootstrapAttempts = 0
            } else if vmState == 1 {
                driveAutoBootstrap()
            }
            updateBootProgress()
            if vmState == 2 {
                agentReady = false
                bootNote = nil
                clearBootProgress()
                bootstrapTask?.cancel()
                bootstrapTask = nil
                let outcome = henge_vm_exit_outcome()
                if outcome == Int32(HENGE_VM_OUTCOME_RESTART.rawValue), wantsRunning {
                    add(.agent, .status, "The Mac is restarting.")
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    break
                }
                wantsRunning = false
                finishBusy()
                if outcome != Int32(HENGE_VM_OUTCOME_HOST_STOP.rawValue), wantsRunning == false, outcome != Int32(HENGE_VM_OUTCOME_RESTART.rawValue) {
                    let why = String(cString: henge_vm_exit_reason())
                    errorNote = "The Mac stopped: \(why)"
                    add(.agent, .error, "The Mac stopped. \(why)")
                }
                break
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// If the Mac is at its login window, type the saved password once. Then, a little later, open
    /// Terminal through Spotlight and install the helper. Only the chat is visible to the user.
    private func driveAutoBootstrap() {
        // Agent off: the app never types a password, opens Terminal or installs the helper by itself.
        guard VibeSettings.agentOn else { return }
        // Setup Assistant is not the login window: never type a password or open Terminal there.
        guard !setupActive, !setupNeedsYou, !setupActing else { return }
        let elapsed = Date().timeIntervalSince(bootStartedAt)
        let password = VibeSettings.macPassword
        if !loginTried, !password.isEmpty, elapsed > 55, bootstrapAttempts == 0 {
            loginTried = true
            if bootLoginAt == nil { bootLoginAt = Date() }
            bootNote = "Trying to sign in to the Mac."
            Task { @MainActor in
                Keys.press(Keys.escape)
                try? await Task.sleep(nanoseconds: 400_000_000)
                await Keys.typeSlowly(password)
                try? await Task.sleep(nanoseconds: 300_000_000)
                Keys.press(28)
            }
        }
        guard elapsed > 95, bootstrapAttempts < 6, Date() >= nextBootstrapAt, bootstrapTask == nil else {
            if elapsed > 600, bootstrapAttempts >= 6, bootNote == nil {
                bootNote = "The Mac is running, but its helper has not answered. Check the Mac password in Settings, then tap Wake Mac helper."
            }
            return
        }
        bootstrapAttempts += 1
        if bootHelperAt == nil { bootHelperAt = Date() }
        nextBootstrapAt = Date().addingTimeInterval(55)
        bootNote = bootstrapAttempts == 1 ? "Waking the helper inside the Mac." : "Still waiting for the Mac helper."
        bootstrapTask = Task { @MainActor in
            await Self.typeHelperSetup()
            bootstrapTask = nil
        }
    }

    private static func typeHelperSetup() async {
        guard VibeSettings.agentOn else { return }
        Keys.press(Keys.escape)
        try? await Task.sleep(nanoseconds: 500_000_000)
        Keys.chord(Keys.command, " ")
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        await Keys.typeSlowly("Terminal")
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        Keys.press(28)
        try? await Task.sleep(nanoseconds: 20_000_000_000)
        await Keys.typeSlowly(Sharing.setUpCommand)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        Keys.press(28)
    }

    // MARK: Jobs and events

    func send(_ raw: String) {
        let prompt = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        add(.user, .said, prompt)
        // Agent off (1.5.0): no model call, no plan, no click and no typing. Only a plain question
        // about what is on the Mac screen is answered, and that answer only reads.
        guard VibeSettings.agentOn else {
            if vmState == 1, case .ask = VibeScreen.request(prompt) {
                runScreenInput(prompt)
                return
            }
            let line = "Agent off. The agent will not touch the Mac. You control it. Turn Agent on in Settings when you want the agent to work on the Mac."
            add(.agent, .status, line)
            return
        }
        // Short direct commands for the Mac (for example "disable VoiceOver") are planned on the
        // iPhone, so they work with any model choice and need no key.
        if let direct = AppleModelPlanner.directPlan(prompt: prompt) {
            add(.agent, .status, "Running that command on the Mac.")
            enqueue(prompt, plan: direct, voiceOver: AppleModelPlanner.voiceOverChange(prompt: prompt))
            return
        }
        // Talk about the Mac screen in plain words: "what is on screen", "2", "United States",
        // "Continue", "Back", "click Agree". Handled on the iPhone, with no model call and no key.
        if handleScreenChat(prompt) {
            runScreenInput(prompt)
            return
        }
        if agentReady { screenAwaitingAnswer = false }
        // Version 2.5.0: the local model on this iPhone is the agent's only brain.
        // No cloud model, no API key and no internet are used for an agent turn.
        guard VibeLocalModelStore.isReady else {
            let why = "The local model is not downloaded yet. Open Settings, Local model, and download or import a model first."
            add(.agent, .error, why)
            announce("Problem. \(why)")
            return
        }
        enqueueLocal(prompt)
    }

    /// Queues a prompt for the local agent. It runs even while the Mac is early in Setup
    /// Assistant or still starting, so Andrew can talk to the agent at any point.
    private func enqueueLocal(_ prompt: String) {
        guard VibeSettings.agentOn else {
            add(.agent, .status, "Agent off. The agent will not touch the Mac. You control it.")
            return
        }
        pendingLocalPrompts.append(prompt)
        if !planning, !busy, activeJobId == nil, pipelineJobId == nil, localTurnTask == nil {
            dispatchLocalPrompt()
        }
    }

    func dispatchLocalPrompt() {
        guard VibeSettings.agentOn, !planning, localTurnTask == nil else { return }
        guard let prompt = pendingLocalPrompts.first else { return }
        guard VibeLocalModelStore.isReady else {
            pendingLocalPrompts.removeFirst()
            let why = "The local model is not downloaded yet. Open Settings, Local model, and download or import a model first."
            add(.agent, .error, why)
            announce("Problem. \(why)")
            return
        }
        pendingLocalPrompts.removeFirst()
        planning = true
        add(.agent, .status, "Thinking on this iPhone with the local model.")
        localTurnTask = Task { @MainActor [weak self] in
            await self?.runLocalTurn(prompt: prompt)
        }
    }

    private func enqueue(_ prompt: String, plan: AppleModelPlanner.Plan?, voiceOver: Bool? = nil) {
        guard VibeSettings.agentOn else {
            add(.agent, .status, "Agent off. The agent will not touch the Mac. You control it.")
            return
        }
        pendingPrompts.append(PendingPrompt(prompt: prompt, plan: plan, voiceOver: voiceOver))
        if agentReady, !busy {
            dispatchNext()
        } else if !agentReady {
            add(.agent, .status, "The Mac is not ready yet. I will send this as soon as it is.")
        }
    }

    private func dispatchNext() {
        guard VibeSettings.agentOn else {
            pendingPrompts.removeAll()
            return
        }
        guard !busy, activeJobId == nil, axJobId == nil, agentReady, !pendingPrompts.isEmpty else { return }
        let pending = pendingPrompts[0]
        let prompt = pending.prompt
        let id = UUID().uuidString
        var job: [String: Any] = ["id": id,
                                  "prompt": prompt,
                                  "sudoPassword": VibeSettings.macPassword,
                                  "searchEndpoint": VibeSettings.searchEndpoint,
                                  "workspace": "Henge",
                                  "maxSteps": 28]
        if let plan = pending.plan {
            job["mode"] = "applePlan"
            job["summary"] = plan.summary
            job["plan"] = plan.steps.map { ["purpose": $0.purpose, "command": $0.command] }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: job), let json = String(data: data, encoding: .utf8) else {
            pendingPrompts.removeFirst()
            add(.agent, .error, "I could not prepare the request.")
            return
        }
        let queued = json.withCString { hv_vibe_put_job($0) }
        if queued == 0 {
            pendingPrompts.removeFirst()
            activeJobId = id
            activeSince = Date()
            activeVoiceOverChange = pending.voiceOver
            busy = true
        } else if queued != -2 {
            pendingPrompts.removeFirst()
            add(.agent, .error, "I could not give the request to the Mac helper.")
        }
    }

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
            // Build loop jobs also use their own job id and never appear in the chat.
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
            // Screen accessibility reads use their own job id and never appear in the chat.
            if let axJobId, jobId == axJobId {
                if kind == "elements" {
                    let parsed = body.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                    resumeAX(parsed)
                }
                continue
            }
            guard let activeJobId, jobId == activeJobId else { continue }
            guard !body.isEmpty else { continue }
            switch kind {
            case "status":
                add(.agent, .status, body)
            case "command":
                add(.agent, .command, body)
            case "output":
                add(.agent, .output, body)
            case "result":
                add(.agent, .result, body)
                announce("Agent finished. \(body)")
                if let change = activeVoiceOverChange {
                    macVoiceOverOn = change
                }
                finishBusy()
                if body.lowercased().contains("ipa") {
                    Task { [weak self] in
                        _ = await Task.detached(priority: .utility) { Sharing.syncDropToShared() }.value
                        guard let self, !Task.isCancelled else { return }
                        self.builtIPA = Sharing.newestIPA()
                    }
                }
            case "approval":
                if let data = body.data(using: .utf8),
                   let ask = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let request = VibeInstallRequest(name: ask["name"] as? String ?? "a tool",
                                                     purpose: ask["purpose"] as? String ?? "The agent needs this tool.",
                                                     command: ask["command"] as? String ?? "",
                                                     jobId: jobId)
                    pendingApproval = request
                    add(.agent, .status, "The agent asks to install \(request.name). \(request.purpose) Approve or deny in the app.")
                }
            case "error":
                add(.agent, .error, body)
                announce("Problem. \(body)")
            default:
                add(.agent, .status, body)
            }
        }
    }

    /// The user's answer to the agent's install request. The Mac helper runs the command only
    /// after a yes.
    func answerApproval(_ approve: Bool) {
        guard let request = pendingApproval else { return }
        pendingApproval = nil
        if request.jobId.hasPrefix("local-") {
            // The local agent runs on this iPhone, so its install approval resumes here.
            if let cont = localApprovalContinuation {
                localApprovalContinuation = nil
                cont.resume(returning: approve)
            }
            add(.agent, .status, approve
                ? "Approved. Installing \(request.name)."
                : "Denied. The agent will not install \(request.name).")
            return
        }
        if let job = activeJobId, job == request.jobId {
            _ = job.withCString { hv_vibe_decide_approval($0, approve ? 1 : 0) }
        }
        add(.agent, .status, approve
            ? "Approved. Installing \(request.name)."
            : "Denied. The agent will not install \(request.name).")
    }

    /// Runs commands in the Mac for the build loop. No model is called and nothing goes to chat.
    func runMacPlan(summary: String, steps: [(purpose: String, command: String)]) async -> (ok: Bool, output: String) {
        let plans: [[String: Any]] = steps.map { ["purpose": $0.purpose, "command": $0.command] }
        return await runMacPipeline(summary: summary, planSteps: plans)
    }


    /// Runs one plan of shell steps on the Mac through the helper and collects the output.
    /// No model call is made here; the local model on the iPhone decided the step.
    func runMacPipeline(summary: String, planSteps: [[String: Any]]) async -> (ok: Bool, output: String) {
        guard agentReady, vmState == 1 else {
            return (false, "The Mac is not ready yet. Start the Mac and wait for the helper.")
        }
        guard activeJobId == nil, pipelineJobId == nil else {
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
        activeJobId = nil
        pendingApproval = nil
        activeSince = nil
        activeVoiceOverChange = nil
    }

    func resumeAX(_ json: [String: Any]?) {
        axJobId = nil
        let cont = axContinuation
        axContinuation = nil
        cont?.resume(returning: json)
    }

    func add(_ role: VibeRole, _ kind: VibeKind, _ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        messages.append(VibeMessage(role: role, kind: kind, text: clean))
        if messages.count > 180 { messages.removeFirst(messages.count - 180) }
        VibeHistory.save(messages)
        if role == .agent, kind == .status || kind == .result {
            announce(clean)
        }
    }

    func announce(_ text: String) {
        guard text != lastAnnouncement else { return }
        lastAnnouncement = text
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    // MARK: User controls

    func stopCurrentTask() {
        if planning || localTurnTask != nil {
            localTurnTask?.cancel()
            VibeLocalModelRunner.shared.cancel()
            pendingLocalPrompts.removeAll()
            if localApprovalContinuation != nil {
                pendingApproval = nil
                stopLocalApproval()
            }
            add(.agent, .status, "Stopping the current task.")
            return
        }
        if let activeJobId {
            hv_vibe_cancel(activeJobId)
            add(.agent, .status, "Stopping the current task.")
        } else if let pipelineJobId {
            hv_vibe_cancel(pipelineJobId)
        } else if !pendingPrompts.isEmpty {
            pendingPrompts.removeAll()
            add(.agent, .status, "Cleared the waiting prompts.")
        }
    }

    func startMac() {
        wantsRunning = true
        errorNote = nil
        bootStartedAt = Date()
        nextBootstrapAt = Date.distantPast
        bootstrapAttempts = 0
        loginTried = false
        stalledSetupNotified = false
        resetSetup()
        clearBootProgress()
        add(.agent, .status, "Starting the Mac.")
    }

    func stopMac() {
        if let activeJobId { hv_vibe_cancel(activeJobId) }
        pendingPrompts.removeAll()
        pendingLocalPrompts.removeAll()
        localTurnTask?.cancel()
        localTurnTask = nil
        VibeLocalModelRunner.shared.cancel()
        if localApprovalContinuation != nil {
            pendingApproval = nil
            stopLocalApproval()
        }
        planning = false
        wantsRunning = false
        bootNote = nil
        clearBootProgress()
        resetSetup()
        VibeKeepAwake.shared.setMacRunning(false)
        agentReady = false
        if henge_vm_state() == 1 || henge_vm_state() == 4 {
            henge_vm_stop()
            add(.agent, .status, "Stopping the Mac.")
        }
        finishBusy()
    }

    /// 2.6.2: Settings, Mac account, **Set up the Mac account and skip Setup Assistant**.
    /// Runs the same single-user account setup as the first Start (VibeProvision.swift) on the
    /// newest Mac, even when that Mac is already installed and sitting at Setup Assistant.
    /// It stops the running Mac first, posts each step in the chat and starts the Mac normally
    /// at the end, so a created account opens at the desktop. No agent turn is used, and the
    /// password never appears in a chat message, a status line or a log.
    func setUpMacAccountAndRestart() async -> String {
        guard !VibeProvision.isRunning else { return "The Mac account setup is already running." }
        let account = VibeSavedAccount(fullName: VibeSettings.setupFullName,
                                       accountName: VibeSettings.setupAccountName,
                                       password: VibeSettings.setupPassword)
        if let problem = VibeAccountFillPolicy.accountProblem(account) { return problem }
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
            self.add(.agent, .status, line)
        }
        if case .cancelled = outcome {
            startMac()
            return "The Mac account setup was cancelled. The Mac is starting normally."
        }
        mac.vibeSetupPending = false
        if case .skipped = outcome {
            // No complete saved account: leave the Mac unchecked.
        } else {
            mac.vibeSetupChecked = true
        }
        mac.lastUsed = Date()
        Machines.shared.update(mac)
        let done = steps.joined(separator: " ")
        let result: String
        switch outcome {
        case .created:
            result = (done.isEmpty ? "" : done + " ") + "Mac account ready. The Mac restarts at the desktop as \(account.accountName), with no Setup Assistant."
        case .alreadySetUp:
            result = "This Mac is already set up, so the setup-done flag was not changed. The Mac is starting normally."
        case .skipped(let line):
            result = line
        case .failed(let reason):
            result = (done.isEmpty ? "" : done + " ") + "Setup stopped: \(reason) The Mac is starting normally. Use Fill Mac account in Setup Assistant if the flag cannot be written."
        case .cancelled:
            result = "The Mac account setup was cancelled. The Mac is starting normally."
        }
        add(.agent, .status, result)
        startMac()
        return result
    }

    func wakeAgent() {
        // Agent off: the helper wake types in the Mac, so it stays off. The Mac itself still starts.
        guard VibeSettings.agentOn else {
            if henge_vm_state() == 0 || henge_vm_state() == 2 {
                startMac()
            } else {
                add(.agent, .status, "Agent off. The agent will not touch the Mac. You control it.")
            }
            return
        }
        nextBootstrapAt = Date.distantPast
        bootstrapAttempts = 0
        loginTried = false
        bootStartedAt = Date().addingTimeInterval(-95)
        errorNote = nil
        if henge_vm_state() == 0 || henge_vm_state() == 2 {
            startMac()
        } else {
            bootNote = "Waking the helper inside the Mac."
            add(.agent, .status, "I am trying to wake the helper inside the Mac.")
        }
    }

    /// The Agent switch in Settings (1.5.0). The same switch turns the agent off and back on.
    /// Off: the agent stops at once and never touches the Mac. The Mac keeps running and Andrew
    /// controls it by hand from the phone keys, trackpad and the web remote page.
    func setAgentEnabled(_ on: Bool) {
        agentOn = on
        VibeSettings.agentOn = on
        if on {
            add(.agent, .status, "Agent on. The agent can work on the Mac.")
        } else {
            if let activeJobId { hv_vibe_cancel(activeJobId) }
            pendingPrompts.removeAll()
            pendingLocalPrompts.removeAll()
            localTurnTask?.cancel()
            localTurnTask = nil
            VibeLocalModelRunner.shared.cancel()
            if localApprovalContinuation != nil {
                pendingApproval = nil
                stopLocalApproval()
            }
            finishBusy()
            planning = false
            add(.agent, .status, "Agent off. The agent will not touch the Mac. You control it.")
        }
    }

    func clearError() {
        errorNote = nil
    }

    // MARK: Boot progress

    private func beginBootProgress() {
        bootFraction = 0.04
        bootKernelAt = nil
        bootGraphicsAt = nil
        bootLoginAt = nil
        bootHelperAt = nil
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

        // Fallback when the screen cannot be read as Setup Assistant: never sit at 97 percent.
        if bootHelperAt == nil, bootLoginAt == nil, let graphicsAt = bootGraphicsAt, now.timeIntervalSince(graphicsAt) > 75 {
            if !stalledSetupNotified {
                stalledSetupNotified = true
                bootProgress = nil
                bootStageText = nil
                bootNote = "The Mac is waiting at a first screen and needs a step from you. Tell me what to click in the chat."
                add(.agent, .status, "The Mac is waiting at a first screen and needs a step from you. Say what is on screen, and I will list what I can read.")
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
        // Stage 4: macOS graphics (login screen or desktop) starts drawing.
        if let graphicsAt = bootGraphicsAt {
            let since = now.timeIntervalSince(graphicsAt)
            stage = max(stage, 0.68 + min(since / 40.0, 1) * 0.08)
        }
        // Stage 5: automatic sign-in and the helper inside the Mac.
        if bootLoginAt != nil { stage = max(stage, 0.78) }
        if let helperAt = bootHelperAt {
            let since = now.timeIntervalSince(helperAt)
            stage = max(stage, 0.88 + min(since / 90.0, 1) * 0.09)
        }
        stage = min(max(stage, bootFraction), 0.97)
        bootFraction = stage
        bootProgress = stage

        let text: String
        if bootHelperAt != nil { text = "Setting up the helper inside the Mac." }
        else if bootLoginAt != nil { text = "Signing in to the Mac." }
        else if bootGraphicsAt != nil { text = "The macOS desktop is starting." }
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
            if crossed == 75 { line = "The macOS desktop is starting." }
            else { line = "macOS is loading." }
            announce("Mac boot progress: \(crossed) percent. \(line)")
        }
    }

    // MARK: Setup Assistant help and automatic first-boot setup

    private func resetSetup() {
        setupScreen = nil
        setupActive = false
        setupNeedsYou = false
        setupActing = false
        setupLastStepKey = ""
        setupWaitingSince = Date()
        setupWaitingPosted = false
        setupAutoPausedUntil = .distantPast
        macVoiceOverOn = false
        // The Mac stopped, restarted or changed hands: let go of held keys and go back to chat typing.
        MacKeyboardState.shared.resetForStoppedMac()
    }

    private func setupTick() async {
        guard wantsRunning, vmState == 1, !agentReady, setupDisplayWidth > 0, setupDisplayHeight > 0 else { return }
        guard setupActive || setupNeedsYou || Date().timeIntervalSince(bootStartedAt) < 420 else { return }
        guard VibeBootProgress.graphicsStarted else { return }
        guard !setupActing, Date() >= setupAutoPausedUntil else { return }
        // Mac VoiceOver can make OCR reading and automatic clicks harder: pause automatic clicks.
        // Setup Assistant belongs to Andrew. The automatic driver only runs when its Settings
        // switch is on; by default the app never clicks or types there on its own.
        // Agent off (1.5.0): no automatic step anywhere, including Setup Assistant.
        let auto = VibeSettings.setupAuto && VibeSettings.agentOn && !macVoiceOverOn
        await refreshSetup(auto: auto)
    }

    /// Reads the Mac screen. While Setup Assistant is on screen the percentage bar stops and the
    /// app speaks a plain line. With `auto`, it also tries the next safe step on its own.
    private func refreshSetup(auto: Bool) async {
        let width = setupDisplayWidth, height = setupDisplayHeight
        guard width > 0, height > 0, vmState == 1 else { return }
        let screen = await Task.detached(priority: .utility) {
            VibeSetup.readScreen(displayWidth: width, displayHeight: height)
        }.value
        guard !Task.isCancelled, vmState == 1, !agentReady else { return }
        setupScreen = screen
        guard let screen else {
            if setupActive || setupNeedsYou {
                setupActive = false
                setupNeedsYou = false
                setupLastStepKey = ""
            }
            return
        }
        let wasActive = setupActive
        setupActive = true
        // The Mac waits at setup. Stop the bar: this is not 97 percent of a boot.
        if bootProgress != nil { bootProgress = nil }
        if bootStageText != nil { bootStageText = nil }
        let view = VibeScreen.fromVision(screen)
        liveScreen = view
        let key = screen.kind.rawValue + "|" + screen.choices.map(\.label).joined(separator: "|")
        let line = setupLine("Setup Assistant is waiting for you. " + view.shortLine)
        if !wasActive {
            setupLastStepKey = key
            setupNeedsYou = false
            setupWaitingSince = Date()
            setupWaitingPosted = false
            bootNote = setupWaitingNote
            postScreenText(line, force: true)
        } else if key != setupLastStepKey {
            setupLastStepKey = key
            setupNeedsYou = false
            setupWaitingSince = Date()
            setupWaitingPosted = false
            bootNote = setupWaitingNote
            postScreenText(line, force: true)
        } else if !auto, !setupWaitingPosted, Date().timeIntervalSince(setupWaitingSince) > 45 {
            // The Mac is still sitting at Setup Assistant: say plainly that it is waiting for Andrew.
            setupWaitingPosted = true
            let again = setupLine("The Mac is still at Setup Assistant and is waiting for you. " + view.shortLine)
            postScreenText(again, force: true)
        }
        if auto, VibeSettings.agentOn, !macVoiceOverOn { await autoSetup(screen) }
    }

    /// The plain line for Setup Assistant when it waits for Andrew.
    private var setupWaitingNote: String {
        if !VibeSettings.agentOn { return "The Mac is at Setup Assistant and is waiting for you. Use the Mac keys, trackpad or web remote." }
        return VibeSettings.setupAuto
            ? "The Mac is at Setup Assistant. The automatic setup driver is on in Settings."
            : "The Mac is at Setup Assistant and is waiting for you. Answer in the chat."
    }

    /// With Agent off, the chat never clicks for Andrew, so the setup line says how to pick by hand.
    func setupLine(_ base: String) -> String {
        guard !VibeSettings.agentOn else { return base }
        let clean = base.replacingOccurrences(of: " Say a number or a word to pick one.", with: "")
        return clean + " Use the Mac keys, trackpad or web remote to pick one."
    }

    /// The automatic driver reached a step it cannot do alone. Post the numbered options in the
    /// chat itself and wait for Andrew's answer.
    private func markSetupNeedsYou(_ detail: String? = nil) {
        bootNote = "The Mac is at setup and needs a step from you."
        if setupNeedsYou {
            // Already waiting for Andrew: only post again when he has not seen this screen yet.
            if let view = liveScreen { postScreenText(view.shortLine, force: false) }
            return
        }
        setupNeedsYou = true
        let view = setupScreen.map { VibeScreen.fromVision($0) } ?? liveScreen
        var line = view?.shortLine ?? "The Mac is at setup and needs a step from you. I could not read the screen."
        if let detail, !detail.isEmpty { line = detail + " " + line }
        liveScreen = view
        // The same short line was just posted with the screen: do not repeat it in the chat.
        if line == lastScreenPosted, Date().timeIntervalSince(lastScreenPostedAt) < 10 { return }
        postScreenText(line, force: true)
    }

    private func autoSetup(_ screen: VibeSetup.Screen) async {
        guard VibeSettings.agentOn, !macVoiceOverOn, Date() >= setupAutoPausedUntil, !setupActing else { return }
        func exact(_ labels: [String]) -> VibeSetup.Item? {
            screen.items.first { item in
                labels.contains(item.label.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " …<>‹›.-–—")))
            }
        }
        switch screen.kind {
        case .hello, .privacy, .location, .timezone, .siri, .screenTime, .analytics, .appearance, .unknown:
            if let primary = screen.primary, !primary.isBack { await performSetupTap(primary); return }
        case .language:
            // macOS must be English: pick English first, then Continue. No language step is left for Andrew.
            if let english = screen.items.first(where: { $0.label.lowercased().contains("english") && !$0.isBack && !$0.isPrimary }) {
                await performSetupTap(english)
                if let primary = screen.primary, !primary.isBack { await performSetupTap(primary) }
                return
            }
            // Do not tap Continue on a language screen unless English was found first.
            markSetupNeedsYou("I could not find English on the language screen. Pick English so macOS stays in English.")
            return
        case .country:
            if let us = exact(["united states", "united states of america"]) { await performSetupTap(us); return }
        case .network:
            if let safer = exact(["not now", "set up later", "skip", "other network", "join other network"]) { await performSetupTap(safer); return }
        case .appleAccount:
            if let skip = exact(["set up later", "skip", "not now", "continue without signing in", "don't sign in", "do not sign in"]) { await performSetupTap(skip); return }
        case .transfer:
            if let fresh = exact(["don't transfer any data", "dont transfer any data", "set up as new", "skip", "not now"]) { await performSetupTap(fresh); return }
        case .terms:
            if let agree = exact(["agree"]) { await performSetupTap(agree); return }
        case .account:
            let fullName = VibeSettings.setupFullName
            let accountName = VibeSettings.setupAccountName
            let password = VibeSettings.setupPassword.isEmpty ? VibeSettings.macPassword : VibeSettings.setupPassword
            guard !fullName.isEmpty, !accountName.isEmpty, !password.isEmpty else {
                markSetupNeedsYou("Save your Mac account full name, account name and password in Settings, Mac account, so I can create the computer account, or tell me what to do.")
                return
            }
            if await fillSetupAccount(screen, fullName: fullName, accountName: accountName, password: password) { return }
        case .ready:
            if let primary = screen.primary, !primary.isBack { await performSetupTap(primary); return }
        }
        markSetupNeedsYou()
    }

    private func performSetupTap(_ item: VibeSetup.Item) async {
        guard VibeSettings.agentOn else { return }
        setupActing = true
        defer { setupActing = false }
        await VibeSetup.click(item, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
    }

    /// Creates the computer account for Andrew on the first-boot Setup Assistant screen, using the
    /// Mac password saved in Settings. The fields are found by their labels on the Mac screen.
    private func fillSetupAccount(_ screen: VibeSetup.Screen, fullName: String, accountName: String, password: String) async -> Bool {
        guard VibeSettings.agentOn else { return false }
        func field(_ words: [String]) -> VibeSetup.Item? {
            screen.fields.first { item in words.contains { item.label.lowercased().contains($0) } }
        }
        guard let full = field(["full name"]),
              let account = field(["account name", "username", "user name"]) else { return false }
        let passwordFields = screen.fields.filter { item in
            let l = item.label.lowercased()
            return !l.contains("hint") && (l.contains("password") || l.contains("verify") || l.contains("re-enter") || l.contains("confirm") || l.contains("again"))
        }.sorted { $0.point.y < $1.point.y }
        guard let firstPassword = passwordFields.first else { return false }
        let verify = passwordFields.count > 1 ? passwordFields[1] : nil
        setupActing = true
        defer { setupActing = false }
        let w = setupDisplayWidth, h = setupDisplayHeight
        func clickAndType(_ item: VibeSetup.Item, _ text: String) async {
            await VibeSetup.click(item, displayWidth: w, displayHeight: h)
            try? await Task.sleep(nanoseconds: 350_000_000)
            await Keys.typeSlowly(text)
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        await clickAndType(full, fullName)
        await clickAndType(account, accountName)
        await clickAndType(firstPassword, password)
        if let verify { await clickAndType(verify, password) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        if let primary = screen.primary {
            await VibeSetup.click(primary, displayWidth: w, displayHeight: h)
        } else {
            Keys.press(28)
        }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        return true
    }
}
