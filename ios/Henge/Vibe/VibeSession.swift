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
    @Published private(set) var planning = false
    @Published private(set) var builtIPA: URL?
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
    @Published private(set) var setupActing = false
    /// True after Andrew turns on the Mac's own VoiceOver. Automatic setup clicks pause while it is on.
    @Published private(set) var macVoiceOverOn = false
    /// Agent switch (1.5.0). On by default. When off, the agent never touches the Mac.
    @Published private(set) var agentOn = VibeSettings.agentOn
    @Published private(set) var pendingApproval: VibeInstallRequest?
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
    private var axJobId: String?
    private var axContinuation: CheckedContinuation<[String: Any]?, Never>?
    // The screen the chat last read, so plain words like "United States" or "Continue" can pick it.
    private var liveScreen: MacScreenReading?
    private var screenAwaitingAnswer = false
    private var lastScreenPosted = ""
    private var lastScreenPostedAt = Date.distantPast
    private var lastReadDetail = ""
    private var dropTask: Task<Void, Never>?
    private var setupDisplayWidth = 0
    private var setupDisplayHeight = 0
    // The last screen the web remote read, so its buttons stay in step with its picture.
    private var webView: MacScreenReading?
    private var webViewAt = Date.distantPast
    private var setupAutoPausedUntil = Date.distantPast
    private var setupLastStepKey = ""
    private var setupWaitingSince = Date()
    private var setupWaitingPosted = false
    private var stalledSetupNotified = false
    private struct PendingPrompt {
        let prompt: String
        let plan: AppleModelPlanner.Plan?
        /// Set by a direct VoiceOver command: true to turn it on, false to turn it off.
        let voiceOver: Bool?
    }
    private var pendingPrompts: [PendingPrompt] = []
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
        guard let mac = Machines.shared.all.max(by: { ($0.lastUsed ?? $0.added) < ($1.lastUsed ?? $1.added) }) else {
            wantsRunning = false
            return
        }
        while henge_vm_state() == 3 && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard !Task.isCancelled, wantsRunning else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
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
        switch VibeSettings.modelSource {
        case .network:
            guard VibeSettings.hasAPIKey else {
                let why = "Add your model API key in Settings first. Then send this again."
                add(.agent, .error, why)
                announce("Problem. \(why)")
                return
            }
            enqueue(prompt, plan: nil)
        case .local:
            let why = "The local model is coming later in this version. Choose the Free Apple model or the Network model in Settings, then send this again."
            add(.agent, .error, why)
            announce("Problem. \(why)")
        case .apple:
            planning = true
            add(.agent, .status, "Planning on this iPhone with the free Apple model.")
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let plan = try await AppleModelPlanner.plan(prompt: prompt)
                    self.planning = false
                    self.enqueue(prompt, plan: plan)
                } catch {
                    self.planning = false
                    let why = (error as? AppleModelPlanner.PlanError)?.spoken
                        ?? "The free Apple model could not make a plan just now. Try again, or choose the Network model in Settings."
                    if let local = AppleModelPlanner.localPlan(prompt: prompt) {
                        // Simple requests still get done: the plan is made here on the iPhone.
                        self.add(.agent, .status, "The free Apple model did not answer, so I am using a simple built-in plan on this iPhone.")
                        self.announce("Using a simple built-in plan on this iPhone.")
                        self.enqueue(prompt, plan: local)
                    } else {
                        self.add(.agent, .error, why)
                        self.announce("Problem. \(why)")
                    }
                }
            }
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
        } else {
            job["endpoint"] = VibeSettings.endpoint
            job["model"] = VibeSettings.model
            job["apiKey"] = VibeSettings.apiKey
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
        if let job = activeJobId, job == request.jobId {
            _ = job.withCString { hv_vibe_decide_approval($0, approve ? 1 : 0) }
        }
        add(.agent, .status, approve
            ? "Approved. Installing \(request.name)."
            : "Denied. The agent will not install \(request.name).")
    }

    /// Runs commands in the Mac for the build loop. No model is called and nothing goes to chat.
    func runMacPlan(summary: String, steps: [(purpose: String, command: String)]) async -> (ok: Bool, output: String) {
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
                                  "plan": steps.map { ["purpose": $0.purpose, "command": $0.command] },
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

    private func resumeAX(_ json: [String: Any]?) {
        axJobId = nil
        let cont = axContinuation
        axContinuation = nil
        cont?.resume(returning: json)
    }

    private func add(_ role: VibeRole, _ kind: VibeKind, _ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        messages.append(VibeMessage(role: role, kind: kind, text: clean))
        if messages.count > 180 { messages.removeFirst(messages.count - 180) }
        VibeHistory.save(messages)
        if role == .agent, kind == .status || kind == .result {
            announce(clean)
        }
    }

    private func announce(_ text: String) {
        guard text != lastAnnouncement else { return }
        lastAnnouncement = text
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    // MARK: User controls

    func stopCurrentTask() {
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
    private func setupLine(_ base: String) -> String {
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

    // MARK: Talking about the Mac screen in the chat

    /// Decides if a typed message is about the Mac screen. Build requests still go to the agent
    /// or the model; screen words never need a model call or a key.
    private func handleScreenChat(_ prompt: String) -> Bool {
        guard vmState == 1 else { return false }
        let req = VibeScreen.request(prompt)
        if case .ask = req { return true }
        if !agentReady {
            // Before login the Mac is at setup (or starting): all words are about the screen.
            if setupActive || setupNeedsYou { return true }
            switch req {
            case .number, .back, .next, .click, .find, .scroll, .type, .saved, .fillAccount: return true
            case .phrase(let words):
                guard let view = liveScreen else { return false }
                return !VibeScreen.findMatches(words, in: view).isEmpty
            default: return false
            }
        }
        if screenAwaitingAnswer {
            // Right after the app posted options, short answers belong to the screen.
            switch req {
            case .phrase(let words):
                if let view = liveScreen, !VibeScreen.findMatches(words, in: view).isEmpty { return true }
                return words.split(separator: " ").count <= 2
            default: return true
            }
        }
        switch req {
        case .ask, .number, .back, .click, .scroll, .saved, .fillAccount: return true
        case .find(let query):
            guard !busy else { return false }
            if query == nil { return true }
            let q = MacScreenReading.clean(query ?? "")
            if VibeScreen.roleFilter(q) != nil { return true }
            if ["controls", "control", "everything", "all", "buttons and fields"].contains(q) { return true }
            if let view = liveScreen, !VibeScreen.find(query ?? "", in: view).isEmpty { return true }
            return screenAwaitingAnswer && q.split(separator: " ").count <= 3
        case .type(let text, let field):
            guard !busy, !text.isEmpty else { return false }
            if field != nil { return true }
            guard let view = liveScreen else { return false }
            if view.source == .ax, view.focusedRole == "text field" || view.focusedRole == "secure text field" { return true }
            return screenAwaitingAnswer
        case .next:
            guard !busy, let view = liveScreen else { return false }
            return view.numbered.contains { $0.key == "next" || $0.key == "continue" }
        case .phrase(let words):
            guard !busy, let view = liveScreen else { return false }
            return !VibeScreen.findMatches(words, in: view).isEmpty
        case .unknown: return false
        }
    }

    /// Reads the Mac screen, matches Andrew's words to one option, clicks it at its own place in
    /// the Mac, and posts the new short line in the chat. His choice holds off automatic clicks.
    private func runScreenInput(_ prompt: String) {
        let req = VibeScreen.request(prompt)
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.vmState == 1 else {
                self.add(.agent, .status, "The Mac is not running.")
                return
            }
            // Do not fight a click that the automatic setup driver is making right now.
            var waited = 0
            while self.setupActing && waited < 30 {
                try? await Task.sleep(nanoseconds: 300_000_000)
                waited += 1
            }
            // Andrew's answer wins: automatic setup clicks hold off for a short while.
            self.setupAutoPausedUntil = Date().addingTimeInterval(30)
            let view = await self.readLiveScreen()
            guard let view else {
                self.postScreenText("I could not read the Mac screen. \(self.lastReadDetail) Tell me what you see, or try again in a moment.", force: true, keepAwaiting: false)
                return
            }
            self.liveScreen = view
            switch req {
            case .find(let query):
                self.handleFind(query, view: view)
                return
            case .scroll(let move):
                await self.scrollScreen(move)
                return
            case .type(let text, let field):
                await self.typeTextOnScreen(text, field: field, view: view)
                return
            case .saved(let field):
                await self.typeSavedOnScreen(field, view: view)
                return
            case .fillAccount:
                await self.fillAccountFromKeychain(view: view)
                return
            default:
                break
            }
            switch VibeScreen.resolve(prompt, in: view) {
            case .ask:
                self.postScreenText(self.setupLine(view.fullLine), force: true)
            case .item(let item):
                guard VibeSettings.agentOn else {
                    self.postScreenText("Agent off. The agent will not click the Mac. You control it.", force: true, keepAwaiting: false)
                    return
                }
                await self.actOnScreenItem(item)
            case .many(let items):
                let query = MacScreenReading.clean(prompt)
                self.postScreenText(VibeScreen.manyLine(items, query: query, in: view) + self.idleTail, force: true)
            case .pressReturn:
                guard VibeSettings.agentOn else {
                    self.postScreenText("Agent off. The agent will not press keys in the Mac. You control it.", force: true, keepAwaiting: false)
                    return
                }
                await self.pressReturnOnScreen()
            case .none:
                if req == .back {
                    self.postScreenText("The Mac screen has no Back button. " + view.shortLine, force: true)
                } else {
                    self.postScreenUnmatched(prompt, view: view)
                }
            }
        }
    }

    /// Plain words at the end of each action so Andrew always knows the agent is idle again.
    private var idleTail: String { " I am idle and waiting for your next instruction." }

    // MARK: Finding controls, scrolling and typing on the Mac screen

    private func handleFind(_ query: String?, view: MacScreenReading) {
        let items = VibeScreen.find(query, in: view)
        let q = MacScreenReading.clean(query ?? "")
        if items.isEmpty {
            let controls = VibeScreen.allControls(in: view)
            var line = "I did not find \(query ?? "a control") on the Mac screen. \(view.intro) "
            if controls.isEmpty {
                let labels = view.lines.filter { !$0.label.isEmpty }.prefix(6).map { $0.label }
                line += labels.isEmpty ? "I can read no controls or text." : "I can read: \(labels.joined(separator: ", "))."
            } else {
                line += "Controls I can read: \(VibeScreen.listLine(controls, in: view))."
            }
            postScreenText(line + idleTail, force: true)
            return
        }
        if items.count == 1 {
            let item = items[0]
            let numbered = view.numbered
            let number = numbered.firstIndex(where: { $0.id == item.id }).map { $0 + 1 }
            let numberText = number.map { "Number \($0) on the list. " } ?? ""
            let roleText = item.role.isEmpty ? "" : " It is a \(item.role)."
            postScreenText("I found one match: \(item.spokenLabel). \(numberText)It is on the \(view.place).\(roleText)\(idleTail)", force: true)
            return
        }
        let generic = query == nil || ["controls", "control", "everything", "all", "options", "things", "what can i pick", "what is here", "buttons and fields"].contains(q) || VibeScreen.roleFilter(q) != nil
        if generic {
            let label = query == nil || q == "controls" || q == "control" ? "controls" : (q.hasSuffix("s") ? q : q + "s")
            let line = "I found \(items.count) \(label) on the \(view.place): \(VibeScreen.listLine(items, in: view)). Which one do you mean? Say its number or a more exact name."
            postScreenText(line + idleTail, force: true)
        } else {
            postScreenText(VibeScreen.manyLine(items, query: query ?? "that", in: view) + idleTail, force: true)
        }
    }

    /// Scrolls the Mac screen up or down and reads the new view. Nothing is clicked or typed.
    private func scrollScreen(_ move: VibeScrollMove) async {
        guard VibeSettings.agentOn else {
            postScreenText("Agent off. The agent will not scroll the Mac. You control it.", force: true, keepAwaiting: false)
            return
        }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        setupActing = true
        await VibeSetup.scroll(dy: move.dy, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
        try? await Task.sleep(nanoseconds: 850_000_000)
        let after = await readLiveScreen()
        setupActing = false
        if let after {
            liveScreen = after
            postScreenText("Scrolled \(move.spoken). \(after.shortLine)\(idleTail)", force: true)
        } else {
            postScreenText("Scrolled \(move.spoken), but I cannot read the Mac screen now. \(lastReadDetail)\(idleTail)", force: true, keepAwaiting: false)
        }
    }

    private func fieldItems(in view: MacScreenReading, matching query: String, secure: Bool) -> [MacScreenItem] {
        let all = VibeScreen.allControls(in: view).filter { item in
            secure ? item.role == "secure text field" : item.role == "text field"
        }
        let matches = VibeScreen.findMatches(query, in: view).filter { item in
            all.contains(where: { $0.id == item.id }) || (secure ? item.role == "secure text field" : item.role == "text field")
        }
        if !matches.isEmpty { return matches }
        let key = MacScreenReading.clean(query)
        if key.isEmpty { return all }
        return all.filter { item in key.split(separator: " ").contains(where: { item.key.contains("\($0)") }) }
    }

    /// True only when the field we clicked (or the current focus) is really the focused field.
    /// With the accessibility tree this checks the focused role and label. Before login the Vision
    /// reader cannot see focus, so it confirms the clicked field still exists at its place.
    private func focusIsRight(_ target: MacScreenItem, secure: Bool, in fresh: MacScreenReading) -> Bool {
        guard fresh.source == .ax else { return true }
        let want = secure ? "secure text field" : "text field"
        guard fresh.focusedRole == want else { return false }
        let fl = MacScreenReading.clean(fresh.focusedLabel)
        let tl = MacScreenReading.clean(target.label)
        if !fl.isEmpty && !tl.isEmpty {
            return fl == tl || fl.contains(tl) || tl.contains(fl)
        }
        if let focusedItem = fresh.lines.first(where: { $0.focused }), focusedItem.id == target.id { return true }
        let sameRole = fresh.lines.filter { $0.focused && $0.role == want }
        return !sameRole.isEmpty || (fl.isEmpty && tl.isEmpty)
    }

    /// Clicks a field, waits for it to take focus, and returns the fresh screen when focus is right.
    private func clickAndCheckFocus(_ target: MacScreenItem, secure: Bool) async -> MacScreenReading? {
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        setupActing = true
        defer { setupActing = false }
        await VibeSetup.click(point: target.point, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
        try? await Task.sleep(nanoseconds: 550_000_000)
        var fresh = await readLiveScreen()
        if let f = fresh, focusIsRight(target, secure: secure, in: f) { return f }
        // Nothing has focus yet: wait once more and check again.
        try? await Task.sleep(nanoseconds: 650_000_000)
        fresh = await readLiveScreen()
        if let f = fresh, focusIsRight(target, secure: secure, in: f) { return f }
        return nil
    }

    /// Types normal text only into the focused text field, or into a named field after focus is
    /// verified. It never types when no field has focus.
    private func typeTextOnScreen(_ text: String, field: String?, view: MacScreenReading) async {
        guard VibeSettings.agentOn else {
            postScreenText("Agent off. The agent will not type in the Mac. You control it.", force: true, keepAwaiting: false)
            return
        }
        guard vmState == 1 else { add(.agent, .status, "The Mac is not running."); return }
        var target: MacScreenItem? = nil
        if let field, !MacScreenReading.clean(field).isEmpty {
            let fields = fieldItems(in: view, matching: field, secure: false)
            if fields.isEmpty {
                postScreenText("I did not find a text field called \(field) on the Mac screen. \(view.intro) I did not type. Tell me the field name again.", force: true)
                return
            }
            if fields.count > 1 {
                postScreenText(VibeScreen.manyLine(fields, query: field, in: view) + " I did not type." + idleTail, force: true)
                return
            }
            target = fields[0]
        }
        if let target {
            guard let after = await clickAndCheckFocus(target, secure: false) else {
                postScreenText("The \(target.label) field did not get focus, so I did not type.\(idleTail)", force: true)
                return
            }
            liveScreen = after
            await Keys.typeSlowly(text)
            try? await Task.sleep(nanoseconds: 250_000_000)
            postScreenText("I typed \"\(text)\" in the \(target.label) field. Step done.\(idleTail)", force: true)
            return
        }
        // No field named: use only the field that already has focus, after checking it is a text field.
        let fresh = await readLiveScreen() ?? view
        liveScreen = fresh
        guard fresh.source == .ax else {
            postScreenText("I cannot check which field has focus yet, so I did not type. Tell me the field name, for example: type hello in the name field.\(idleTail)", force: true)
            return
        }
        if fresh.focusedRole == "secure text field" {
            postScreenText("A password field has focus. Say type password so I use the saved password. I did not type.\(idleTail)", force: true)
            return
        }
        guard fresh.focusedRole == "text field" else {
            postScreenText("No text field has focus, so I did not type. Tell me the field name, for example: type hello in the name field.\(idleTail)", force: true)
            return
        }
        let focusedLabel = fresh.focusedLabel.isEmpty ? (fresh.lines.first(where: { $0.focused && $0.role == "text field" })?.label ?? "") : fresh.focusedLabel
        let textFields = VibeScreen.allControls(in: fresh).filter { $0.role == "text field" }
        guard !focusedLabel.isEmpty || textFields.count == 1 else {
            postScreenText("I cannot tell which text field has focus, so I did not type. Tell me the field name, for example: type hello in the name field.\(idleTail)", force: true)
            return
        }
        await Keys.typeSlowly(text)
        try? await Task.sleep(nanoseconds: 250_000_000)
        let name = focusedLabel.isEmpty ? textFields[0].label : focusedLabel
        postScreenText("I typed \"\(text)\" in the \(name) field. Step done.\(idleTail)", force: true)
    }

    /// Types a saved secret from the app keychain into the right focused field, through the same
    /// secure typing path. The value is never posted, spoken or logged.
    private func typeSavedOnScreen(_ field: VibeSavedField, view: MacScreenReading) async {
        guard VibeSettings.agentOn else {
            postScreenText("Agent off. The agent will not type in the Mac. You control it.", force: true, keepAwaiting: false)
            return
        }
        guard vmState == 1 else { add(.agent, .status, "The Mac is not running."); return }
        let secure: Bool
        let savePath: String
        let query: String
        let secret: String
        switch field {
        case .password:
            secure = true
            savePath = "Settings, Mac account"
            query = "password"
            secret = VibeSettings.setupPassword.isEmpty ? VibeSettings.macPassword : VibeSettings.setupPassword
        case .appleID:
            secure = false
            savePath = "Settings, Apple ID"
            query = "apple id"
            secret = VibeSettings.appleID
        case .applePassword:
            secure = true
            savePath = "Settings, Apple ID"
            query = "password"
            secret = VibeSettings.applePassword
        }
        guard !secret.isEmpty else {
            postScreenText("There is no saved value for this field. Save it in \(savePath) first. I did not type.\(idleTail)", force: true)
            return
        }
        var target: MacScreenItem? = nil
        if field == .appleID {
            let fields = VibeScreen.allControls(in: view).filter { $0.role == "text field" }
            let named = fields.filter { item in
                let k = item.key
                return k.contains("apple") || k.contains("email") || k.contains("account") || k.contains("address")
            }
            if named.count == 1 {
                target = named[0]
            } else if named.count > 1 {
                postScreenText(VibeScreen.manyLine(named, query: "Apple ID field", in: view) + " I did not type." + idleTail, force: true)
                return
            } else if view.source == .ax, view.focusedRole == "text field", view.focusedLabel.lowercased().contains("apple") || view.focusedLabel.lowercased().contains("email") || view.focusedLabel.lowercased().contains("account") {
                // Focused field is the Apple ID field; type without clicking.
                await Keys.typeSlowly(secret)
                try? await Task.sleep(nanoseconds: 250_000_000)
                postScreenText("Filled the Apple ID field from the saved keychain. I did not see or say the value. Step done.\(idleTail)", force: true)
                return
            } else {
                postScreenText("I did not find an Apple ID or email text field on the Mac screen. I did not type.\(idleTail)", force: true)
                return
            }
        } else {
            var secureFields = VibeScreen.allControls(in: view).filter { $0.role == "secure text field" }
            if secureFields.isEmpty { secureFields = VibeScreen.allControls(in: view).filter { $0.key.contains("password") } }
            let passwordFields = secureFields.filter { item in
                let k = item.key
                return !k.contains("verify") && !k.contains("confirm") && !k.contains("re enter") && !k.contains("again") && !k.contains("hint")
            }
            let pool = passwordFields.isEmpty ? secureFields : passwordFields
            if pool.count == 1 {
                target = pool[0]
            } else if pool.count > 1 {
                postScreenText(VibeScreen.manyLine(pool, query: "password field", in: view) + " I did not type." + idleTail, force: true)
                return
            } else {
                postScreenText("I did not find a password field on the Mac screen. I did not type.\(idleTail)", force: true)
                return
            }
        }
        guard let target else { return }
        guard let after = await clickAndCheckFocus(target, secure: secure) else {
            postScreenText("The \(target.label) field did not get focus, so I did not type.\(idleTail)", force: true)
            return
        }
        liveScreen = after
        await Keys.typeSlowly(secret)
        try? await Task.sleep(nanoseconds: 250_000_000)
        let name = field == .appleID ? "Apple ID" : target.label
        postScreenText("Filled the \(name) field from the saved keychain. I did not see or say the value. Step done.\(idleTail)", force: true)
    }

    /// Fills the Setup Assistant computer account form from the app keychain, one step at a time,
    /// and says each step it did and which step it is on. The password never appears in chat.
    private func fillAccountFromKeychain(view: MacScreenReading) async {
        guard VibeSettings.agentOn else {
            postScreenText("Agent off. The agent will not type in the Mac. You control it.", force: true, keepAwaiting: false)
            return
        }
        let fullName = VibeSettings.setupFullName
        let accountName = VibeSettings.setupAccountName
        let password = VibeSettings.setupPassword
        guard !fullName.isEmpty, !accountName.isEmpty, !password.isEmpty else {
            postScreenText("I need your Mac account details first. Open Settings, Mac account, and save your full name, account name and password. The password stays in the keychain. I did not type.\(idleTail)", force: true)
            return
        }
        struct Step { let title: String; let query: String; let value: String; let secure: Bool }
        var steps = [Step(title: "Full Name", query: "full name", value: fullName, secure: false),
                     Step(title: "Account Name", query: "account name", value: accountName, secure: false),
                     Step(title: "Password", query: "password", value: password, secure: true)]
        let hasVerify = view.options.contains { item in
            let k = item.key
            return k.contains("verify") || k.contains("re enter") || k.contains("confirm") || k.contains("again")
        }
        if hasVerify { steps.append(Step(title: "Verify Password", query: "verify", value: password, secure: true)) }
        let total = steps.count
        for (index, step) in steps.enumerated() {
            let stepNo = index + 1
            let current = await readLiveScreen() ?? view
            var matches = fieldItems(in: current, matching: step.query, secure: step.secure)
            if step.secure && step.query == "password" {
                let pwd = matches.filter { item in
                    let k = item.key
                    return !k.contains("verify") && !k.contains("confirm") && !k.contains("re enter") && !k.contains("again") && !k.contains("hint")
                }
                if !pwd.isEmpty { matches = pwd }
            }
            if step.query == "verify" && matches.isEmpty {
                matches = VibeScreen.allControls(in: current).filter { item in item.role == "secure text field" && (item.key.contains("verify") || item.key.contains("again") || item.key.contains("confirm") || item.key.contains("re enter")) }
            }
            guard let target = matches.first else {
                postScreenText("Step \(stepNo) of \(total) did not finish: I did not find the \(step.title) field on the Mac screen. I did not type. I am on step \(stepNo) of \(total).\(idleTail)", force: true, keepAwaiting: false)
                return
            }
            guard let after = await clickAndCheckFocus(target, secure: step.secure) else {
                postScreenText("Step \(stepNo) of \(total) did not finish: the \(step.title) field did not get focus, so I did not type. I am still on step \(stepNo) of \(total).\(idleTail)", force: true, keepAwaiting: false)
                return
            }
            liveScreen = after
            await Keys.typeSlowly(step.value)
            try? await Task.sleep(nanoseconds: 250_000_000)
            let secretNote = step.secure ? " I did not see or say the password." : ""
            if stepNo < total {
                postScreenText("Step \(stepNo) of \(total) done: filled \(step.title).\(secretNote) Next is step \(stepNo + 1) of \(total): \(steps[index + 1].title).", force: true)
            } else {
                postScreenText("Step \(stepNo) of \(total) done: filled \(step.title).\(secretNote)", force: true)
            }
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let beforeDone = await readLiveScreen() ?? view
        let primaryKeys: Set<String> = ["continue", "next", "create account", "done", "ok", "set up", "finish"]
        if let primary = VibeScreen.allControls(in: beforeDone).first(where: { primaryKeys.contains($0.key) }) {
            setupActing = true
            await VibeSetup.click(point: primary.point, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            setupActing = false
            let after = await readLiveScreen()
            if let after {
                liveScreen = after
                postScreenText("All \(total) steps done. Clicked \(primary.label). The Mac is on the \(after.place). \(after.shortLine)\(idleTail)", force: true)
            } else {
                postScreenText("All \(total) steps done. Clicked \(primary.label). I cannot read the Mac screen now. I am on the next step.\(idleTail)", force: true, keepAwaiting: false)
            }
        } else {
            Keys.press(28)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let after = await readLiveScreen()
            if let after {
                liveScreen = after
                postScreenText("All \(total) steps done. I pressed Return. The Mac is on the \(after.place). \(after.shortLine)\(idleTail)", force: true)
            } else {
                postScreenText("All \(total) steps done. I pressed Return. I cannot read the Mac screen now.\(idleTail)", force: true, keepAwaiting: false)
            }
        }
    }

    /// One click at the item's own place in the Mac, then read again and post the new line.
    private func actOnScreenItem(_ item: MacScreenItem) async {
        guard VibeSettings.agentOn else {
            postScreenText("Agent off. The agent will not click the Mac. You control it.", force: true, keepAwaiting: false)
            return
        }
        guard vmState == 1 else {
            add(.agent, .status, "The Mac is not running.")
            return
        }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        setupActing = true
        await VibeSetup.click(point: item.point, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        let after = await readLiveScreen()
        setupActing = false
        if let after {
            liveScreen = after
            postScreenText("Clicked \(item.label). \(after.shortLine)\(idleTail)", force: true)
        } else {
            postScreenText("I clicked \(item.label), but I cannot read the Mac screen now. \(lastReadDetail) Tell me what to do next.", force: true, keepAwaiting: false)
        }
    }

    /// Presses Return in the Mac for "next" or "continue" when there is no button to click.
    private func pressReturnOnScreen() async {
        guard VibeSettings.agentOn else {
            postScreenText("Agent off. The agent will not press keys in the Mac. You control it.", force: true, keepAwaiting: false)
            return
        }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        setupActing = true
        Keys.press(28)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        let after = await readLiveScreen()
        setupActing = false
        if let after {
            liveScreen = after
            postScreenText("Pressed Return. \(after.shortLine)\(idleTail)", force: true)
        } else {
            postScreenText("I pressed Return in the Mac, but I cannot read the Mac screen now. \(lastReadDetail) Tell me what to do next.", force: true, keepAwaiting: false)
        }
    }

    private func postScreenUnmatched(_ prompt: String, view: MacScreenReading) {
        let controls = VibeScreen.allControls(in: view)
        let picks = VibeScreen.listLine(controls, in: view)
        var line = "I did not find \"\(prompt)\" on the Mac screen. \(view.intro) "
        if !picks.isEmpty {
            line += "Controls I can read: \(picks)."
        } else {
            let labels = view.lines.filter { !$0.label.isEmpty }.prefix(8).map { $0.label }
            line += labels.isEmpty ? "I found no text or controls." : "I can read: \(labels.joined(separator: ", "))."
        }
        line += " Say a number or a word from that list.\(idleTail)"
        postScreenText(line, force: true)
    }

    /// Posts a screen line in the chat. The message bubble also speaks it through VoiceOver.
    private func postScreenText(_ line: String, force: Bool = true, keepAwaiting: Bool = true) {
        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !force, clean == lastScreenPosted, Date().timeIntervalSince(lastScreenPostedAt) < 10 { return }
        lastScreenPosted = clean
        lastScreenPostedAt = Date()
        screenAwaitingAnswer = keepAwaiting
        add(.agent, .status, clean)
    }

    /// Reads the Mac screen once. After login with the helper running it uses the Mac
    /// accessibility tree through the agent. Before login it uses the Vision text reader.
    /// This only reads. It never clicks or types, so it also works with Agent off.
    private func readLiveScreen() async -> MacScreenReading? {
        let width = setupDisplayWidth, height = setupDisplayHeight
        guard vmState == 1, width > 0, height > 0 else {
            lastReadDetail = "The Mac is not running."
            return nil
        }
        var note = ""
        if agentReady {
            if let ax = await requestAXTree() {
                guard vmState == 1 else { lastReadDetail = "The Mac stopped."; return nil }
                if let view = ax.view, !view.options.isEmpty {
                    lastReadDetail = ""
                    return view
                }
                if let axView = ax.view, axView.options.isEmpty {
                    // The accessibility tree had no controls: try the Vision reader before giving up.
                    let screen = await Task.detached(priority: .utility) {
                        VibeSetup.readScreen(displayWidth: width, displayHeight: height)
                    }.value
                    if let screen {
                        liveScreen = axView
                        lastReadDetail = ""
                        return VibeScreen.fromVision(screen)
                    }
                    lastReadDetail = ""
                    return axView
                }
                if ax.error == "not_trusted" {
                    note = "Accessibility is off in the Mac, and the text reader found nothing."
                } else if ax.error == "no_window" {
                    note = "No Mac window has focus, and the text reader found nothing."
                } else {
                    note = "The Mac accessibility tree could not be read, and the text reader found nothing."
                }
            } else if busy || activeJobId != nil {
                note = "The Mac is busy with another task, and the text reader found nothing."
            } else {
                note = "The Mac agent did not answer, and the text reader found nothing."
            }
        }
        let screen = await Task.detached(priority: .utility) {
            VibeSetup.readScreen(displayWidth: width, displayHeight: height)
        }.value
        if let screen {
            lastReadDetail = ""
            return VibeScreen.fromVision(screen)
        }
        lastReadDetail = note.isEmpty ? "I found no readable text on the screen." : note
        return nil
    }

    /// Sends an `ax` job to the guest helper and waits up to 4 seconds for the elements event.
    /// The helper only reads the accessibility tree for this job. It never clicks or types.
    private func requestAXTree() async -> VibeScreen.AXAnswer? {
        guard agentReady, axJobId == nil, !busy, activeJobId == nil else { return nil }
        let id = UUID().uuidString
        let job: [String: Any] = ["id": id, "mode": "ax", "prompt": "", "workspace": "Henge"]
        guard let data = try? JSONSerialization.data(withJSONObject: job),
              let json = String(data: data, encoding: .utf8) else { return nil }
        let queued = json.withCString { hv_vibe_put_job($0) }
        guard queued == 0 else { return nil }
        axJobId = id
        let answer: [String: Any]? = await withCheckedContinuation { (continuation: CheckedContinuation<[String: Any]?, Never>) in
            axContinuation = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let self, self.axJobId == id else { return }
                self.resumeAX(nil)
            }
        }
        guard let answer else { return nil }
        return VibeScreen.parseAX(answer, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
    }

    /// Reads the Mac accessibility tree for the Settings Mac account fill button. It is read only:
    /// the existing `ax` job runs under its own id, so no agent turn starts and no chat message is added.
    func readSetupAssistantFocus() async -> VibeScreen.AXAnswer? {
        guard vmState == 1, agentReady else { return nil }
        return await requestAXTree()
    }

    // MARK: Web remote on the local network (1.2.0)

    /// The picture size for the web remote, or nil when the Mac is not running.
    func webFrameSize() -> (width: Int, height: Int)? {
        guard vmState == 1, setupDisplayWidth > 0, setupDisplayHeight > 0 else { return nil }
        let w = min(setupDisplayWidth, 800)
        let h = max(1, Int(Double(w) * Double(setupDisplayHeight) / Double(setupDisplayWidth)))
        return (w, h)
    }

    /// Posts one short line in the chat when the web remote starts or stops being used.
    func webRemoteNote(_ text: String) {
        add(.agent, .status, text)
    }

    /// Posts one short line in the chat about the iPad vault.
    func vaultNote(_ text: String) {
        add(.agent, .status, text)
    }

    /// Re-reads the newest unsigned IPA after a vault move changed the shared folder.
    func refreshBuiltIPA() {
        builtIPA = Sharing.newestIPA()
    }

    /// The items the web remote shows as buttons, in the same order the page numbers them.
    private func webRemoteList(_ view: MacScreenReading) -> [MacScreenItem] {
        var list = view.options
        list += view.lines.filter { !$0.actionable && !$0.label.isEmpty && !$0.key.isEmpty }
        return Array(list.prefix(48))
    }

    private func webRemoteReading() async -> MacScreenReading? {
        let width = setupDisplayWidth, height = setupDisplayHeight
        guard vmState == 1, width > 0, height > 0 else { return nil }
        let now = Date()
        if let webView, now.timeIntervalSince(webViewAt) < 1.5 { return webView }
        let view: MacScreenReading?
        if agentReady, !busy, activeJobId == nil, axJobId == nil {
            view = await readLiveScreen()
        } else {
            let screen = await Task.detached(priority: .utility) {
                VibeSetup.readScreen(displayWidth: width, displayHeight: height)
            }.value
            view = screen.map { VibeScreen.fromVision($0) }
        }
        if let view {
            webView = view
            webViewAt = now
        }
        return view
    }

    /// The newest finished answer from the agent, for the web page's Read last answer button.
    private func lastAgentAnswer() -> String {
        messages.last { $0.role == .agent && $0.kind == .result }?.text ?? ""
    }

    /// Text and options for the web remote page. Read at most about once every 1.5 seconds.
    func webRemoteState() async -> WebRemoteState {
        let state = MacKeyboardState.shared
        let armed = VibeMacKey.ordered(state.armed).map(VibeMacKey.modifierName)
        let voKey = state.voiceOverKeyDown
        let agentIsOn = VibeSettings.agentOn
        let agentIsBusy = busy || planning
        let answer = lastAgentAnswer()
        guard vmState == 1, setupDisplayWidth > 0, setupDisplayHeight > 0 else {
            return WebRemoteState(running: false, line: "The Mac is not running.", items: [], voiceOverOn: macVoiceOverOn, armed: armed, voiceOverKeyOn: voKey, agentOn: agentIsOn, agentBusy: agentIsBusy, lastAnswer: answer)
        }
        let width = CGFloat(max(1, setupDisplayWidth)), height = CGFloat(max(1, setupDisplayHeight))
        let lead = agentOn ? "" : "Agent off. You control the Mac. "
        guard let view = await webRemoteReading() else {
            return WebRemoteState(running: true,
                                  line: lead + "I cannot read text on the Mac screen right now. Tap the picture to click.",
                                  items: [], voiceOverOn: macVoiceOverOn, armed: armed, voiceOverKeyOn: voKey, agentOn: agentIsOn, agentBusy: agentIsBusy, lastAnswer: answer)
        }
        let items = webRemoteList(view).enumerated().map { index, item in
            WebRemoteItem(id: index, label: item.label, spoken: item.spokenLabel,
                          kind: item.actionable ? "option" : "text",
                          x: Double(item.point.x / width), y: Double(item.point.y / height))
        }
        return WebRemoteState(running: true, line: lead + view.shortLine, items: items, voiceOverOn: macVoiceOverOn, armed: armed, voiceOverKeyOn: voKey, agentOn: agentIsOn, agentBusy: agentIsBusy, lastAnswer: answer)
    }

    /// A tap on a text or option button: click that item at its own place in the Mac.
    func webRemoteClick(index: Int) async -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        let view: MacScreenReading?
        if let webView {
            view = webView
        } else {
            view = await webRemoteReading()
        }
        guard let view else { return ["ok": false, "error": "The Mac screen cannot be read now. Tap the picture to click instead."] }
        let list = webRemoteList(view)
        guard index >= 0, index < list.count else { return ["ok": false, "error": "That item is not on the Mac screen now. Refresh the screen text and try again."] }
        let item = list[index]
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        await VibeSetup.click(point: item.point, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight)
        return ["ok": true]
    }

    /// A tap on the picture: click at that place, with x and y from 0 to 1 across and down.
    /// `right` is the picture trackpad's two-finger tap: a right click at that place.
    func webRemoteClick(x: Double, y: Double, right: Bool = false) async -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        guard setupDisplayWidth > 0, setupDisplayHeight > 0 else { return ["ok": false, "error": "The Mac screen is not ready."] }
        let nx = max(0, min(1, x)), ny = max(0, min(1, y))
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        let point = CGPoint(x: nx * CGFloat(setupDisplayWidth), y: ny * CGFloat(setupDisplayHeight))
        await VibeSetup.click(point: point, displayWidth: setupDisplayWidth, displayHeight: setupDisplayHeight, button: right ? 1 : 0)
        return ["ok": true]
    }

    // MARK: Full remote on the page (1.4.0)

    /// Raw fingers from the page trackpad, sent to the Mac's own Magic Trackpad device, so the
    /// Mac moves the pointer, scrolls with two fingers, and takes Mac VoiceOver gestures.
    func webRemoteTouch(events: [(id: Int32, phase: Int32, x: Int32, y: Int32)], ts: UInt32, frame: Bool) -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        for e in events {
            let x = max(0, min(8134, e.x)), y = max(0, min(5206, e.y))
            henge_vm_touch(e.id, e.phase, x, y, ts)
        }
        if frame { henge_vm_touch_frame(ts) }
        return ["ok": true]
    }

    /// Pointer buttons and moves from the page: clicks, right clicks, held buttons, small moves
    /// and scroll steps (the buttons that work with iPad VoiceOver).
    func webRemotePointer(action: String, dx: Double, dy: Double, button: Int) -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        let b: Int32 = button == 1 ? 1 : 0
        switch action {
        case "move":
            let ix = Int32(max(-200, min(200, dx.rounded()))), iy = Int32(max(-200, min(200, dy.rounded())))
            if ix == 0 && iy == 0 { return ["ok": false, "error": "The pointer did not move."] }
            henge_vm_mouse_move(ix, iy)
            return ["ok": true]
        case "scroll":
            let ix = Int32(max(-40, min(40, dx.rounded()))), iy = Int32(max(-40, min(40, dy.rounded())))
            if ix == 0 && iy == 0 { return ["ok": false, "error": "Nothing to scroll."] }
            henge_vm_mouse_scroll(ix, iy)
            return ["ok": true]
        case "down":
            henge_vm_mouse_button(b, 1)
            return ["ok": true]
        case "up":
            henge_vm_mouse_button(b, 0)
            return ["ok": true]
        case "click":
            henge_vm_mouse_button(0, 1)
            henge_vm_mouse_button(0, 0)
            return ["ok": true, "line": "Clicked in the Mac."]
        case "rightclick":
            henge_vm_mouse_button(1, 1)
            henge_vm_mouse_button(1, 0)
            return ["ok": true, "line": "Right-clicked in the Mac."]
        default:
            return ["ok": false, "error": "That pointer action is not on this page."]
        }
    }

    /// A modifier button on the page (Command, Option, Control, Shift). A tap arms it for the
    /// next key or typed text, then it clears, as on the phone.
    func webRemoteModifier(_ name: String) -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        let code: UInt16
        switch name.lowercased() {
        case "command", "cmd": code = Keys.command
        case "option", "opt": code = Keys.option
        case "control", "ctrl": code = Keys.control
        case "shift": code = Keys.shift
        default: return ["ok": false, "error": "That is not a modifier key."]
        }
        let state = MacKeyboardState.shared
        state.toggleArmed(code)
        let on = state.armed.contains(code)
        let armed = VibeMacKey.ordered(state.armed).map(VibeMacKey.modifierName)
        let label = VibeMacKey.modifierName(code)
        let line: String
        if on {
            line = armed.count > 1
                ? "\(label) on. Armed: \(armed.joined(separator: " and ")). The next key sends with them, then they turn off."
                : "\(label) on. The next key sends with \(label), then it turns off."
        } else {
            line = "\(label) off."
        }
        return ["ok": true, "on": on, "armed": armed, "line": line]
    }

    /// The Mac VoiceOver key on the page: holds Control and Option together, as on the phone.
    func webRemoteVoiceOverKey(_ want: Bool?) -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        let state = MacKeyboardState.shared
        let target = want ?? !state.voiceOverKeyDown
        if target != state.voiceOverKeyDown {
            if target {
                state.toggleVoiceOverKey()
            } else {
                state.releaseVoiceOverKey(silent: false)
            }
        }
        let on = state.voiceOverKeyDown
        let line = on
            ? "Mac VoiceOver key on. Trackpad gestures now control Mac VoiceOver."
            : "Mac VoiceOver key off. Trackpad gestures no longer control Mac VoiceOver."
        return ["ok": true, "on": on, "line": line]
    }

    /// One key from the web remote page. Armed modifiers go with it, then clear.
    func webRemoteKey(_ name: String) -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        let lower = name.lowercased()
        let code: UInt16?
        let label: String
        switch lower {
        case "esc", "escape": code = Keys.escape; label = "Escape"
        case "tab": code = Keys.tab; label = "Tab"
        case "return", "enter": code = Keys.returnKey; label = "Return"
        case "delete", "backspace": code = Keys.backspace; label = "Delete"
        case "forwarddelete", "fwddelete": code = Keys.deleteForward; label = "Forward Delete"
        case "left": code = Keys.left; label = "Left Arrow"
        case "right": code = Keys.right; label = "Right Arrow"
        case "up": code = Keys.up; label = "Up Arrow"
        case "down": code = Keys.down; label = "Down Arrow"
        case "space": code = Keys.space; label = "Space"
        case "f1": code = Keys.f1; label = "F1"
        case "f2": code = Keys.f2; label = "F2"
        case "f3": code = Keys.f3; label = "F3"
        case "f4": code = Keys.f4; label = "F4"
        case "f5": code = Keys.f5; label = "F5"
        case "f6": code = Keys.f6; label = "F6"
        case "f7": code = Keys.f7; label = "F7"
        case "f8": code = Keys.f8; label = "F8"
        case "f9": code = Keys.f9; label = "F9"
        case "f10": code = Keys.f10; label = "F10"
        case "f11": code = Keys.f11; label = "F11"
        case "f12": code = Keys.f12; label = "F12"
        default:
            if lower.count == 1, let c = lower.first, let k = Keys.code(for: c) {
                code = k
                label = String(c).uppercased()
            } else {
                code = nil
                label = name
            }
        }
        guard let code else { return ["ok": false, "error": "That key is not on this page."] }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        let state = MacKeyboardState.shared
        let armedBefore = VibeMacKey.ordered(state.armed)
        state.send(key: code, modifiers: [], keyLabel: label, useArmed: true, announce: false)
        let armedAfter = VibeMacKey.ordered(state.armed).map(VibeMacKey.modifierName)
        let full = (armedBefore.map(VibeMacKey.modifierName) + [label]).joined(separator: " ")
        return ["ok": true, "sent": full, "line": "Sent \(full) to the Mac.", "armed": armedAfter]
    }

    /// Agent request from the web page (1.7.0). With Agent on it goes to the same agent path as the
    /// phone chat, and the answer appears on the page and in the iPhone chat. With Agent off it says
    /// so and does nothing to the Mac.
    func webRemoteAgentAsk(_ text: String) -> [String: Any] {
        let prompt = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
        guard !prompt.isEmpty else {
            return ["ok": false, "error": "Type a request for the agent first.", "agentOn": VibeSettings.agentOn]
        }
        guard VibeSettings.agentOn else {
            let line = "Agent off. The agent will not touch the Mac. You control it."
            add(.agent, .status, line)
            return ["ok": true, "agentOn": false, "line": line]
        }
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        send(prompt)
        return ["ok": true, "agentOn": true, "line": "Sent to the agent. The answer appears here and in the iPhone chat."]
    }

    /// The Stop button on the web page: stops the job the agent is running, the same as Stop in the chat.
    func webRemoteStopAgent() -> [String: Any] {
        let working = busy || planning || activeJobId != nil || !pendingPrompts.isEmpty
        guard working else { return ["ok": true, "stopped": false, "line": "The agent is not running a job."] }
        stopCurrentTask()
        return ["ok": true, "stopped": true, "line": "Asked the agent to stop. The current job is stopping."]
    }

    /// Text from the web remote page, typed into the Mac through its virtual keyboard.
    /// An armed modifier applies to the first character, then clears. When `pressReturn` is true
    /// the text is typed, then Return is pressed once in the Mac with nothing else. When nil, the
    /// Settings switch "Return key sends line breaks" decides (1.6.0).
    func webRemoteType(_ text: String, pressReturn: Bool? = nil) -> [String: Any] {
        guard vmState == 1 else { return ["ok": false, "error": "The Mac is not running."] }
        let clean = String(text.prefix(400))
        guard !clean.isEmpty else { return ["ok": false, "error": "Type some text in the text box first."] }
        let withReturn = pressReturn ?? VibeSettings.returnSendsLineBreak
        setupAutoPausedUntil = Date().addingTimeInterval(30)
        let state = MacKeyboardState.shared
        let armed = VibeMacKey.ordered(state.armed)
        Task { @MainActor in
            var rest = clean[...]
            if !armed.isEmpty {
                if let first = rest.first {
                    _ = await Keys.typePaced(first, extraModifiers: armed)
                    rest = rest.dropFirst()
                }
                try? await Task.sleep(nanoseconds: 60_000_000)
                state.armed.removeAll()
            }
            if !rest.isEmpty { await Keys.typeSlowly(String(rest)) }
            if withReturn {
                // Only the line break: Return down, Return up, once. Nothing else.
                try? await Task.sleep(nanoseconds: 80_000_000)
                henge_vm_key(Keys.returnKey, 1)
                henge_vm_key(Keys.returnKey, 0)
            }
        }
        return ["ok": true, "text": clean, "withReturn": withReturn,
                "line": withReturn ? "Typed into the Mac and pressed Return." : "Typed into the Mac."]
    }
}
