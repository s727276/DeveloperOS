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
    @Published private(set) var jitReady = false
    @Published private(set) var hasMachine = false
    @Published private(set) var errorNote: String?
    @Published private(set) var activeJobId: String?

    private var activated = false
    private var wantsRunning = false
    private var monitorTask: Task<Void, Never>?
    private var bootTask: Task<Void, Never>?
    private var bootstrapTask: Task<Void, Never>?
    private var dropTask: Task<Void, Never>?
    private struct PendingPrompt {
        let prompt: String
        let plan: AppleModelPlanner.Plan?
    }
    private var pendingPrompts: [PendingPrompt] = []
    private var eventCursor: UInt64 = 0
    private var activeSince: Date?
    private var bootStartedAt = Date()
    private var bootstrapAttempts = 0
    private var nextBootstrapAt = Date.distantPast
    private var loginTried = false
    private var lastAnnouncement = ""

    private init() {}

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
        if agentReady { return "The agent is ready. Send a prompt." }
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
            jitReady = JITBootstrap.ready
            hasMachine = !Machines.shared.all.isEmpty
            vmState = henge_vm_state()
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
        var buffer = [CChar](repeating: 0, count: 256)
        let rc = henge_vm_boot(mac.rom.path, mac.disk.path, mac.aux.path, mac.ecid, mac.seed, ram, 4, &buffer, buffer.count)
        if rc != 0 {
            let why = String(cString: buffer)
            errorNote = why
            bootNote = nil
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
                }
            }
            if ready {
                bootstrapAttempts = 0
            } else if vmState == 1 {
                driveAutoBootstrap()
            }
            if vmState == 2 {
                agentReady = false
                bootNote = nil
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
        let elapsed = Date().timeIntervalSince(bootStartedAt)
        let password = VibeSettings.macPassword
        if !loginTried, !password.isEmpty, elapsed > 55, bootstrapAttempts == 0 {
            loginTried = true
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
        nextBootstrapAt = Date().addingTimeInterval(55)
        bootNote = bootstrapAttempts == 1 ? "Waking the helper inside the Mac." : "Still waiting for the Mac helper."
        bootstrapTask = Task { @MainActor in
            await Self.typeHelperSetup()
            bootstrapTask = nil
        }
    }

    private static func typeHelperSetup() async {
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
                    self.add(.agent, .error, why)
                    self.announce("Problem. \(why)")
                }
            }
        }
    }

    private func enqueue(_ prompt: String, plan: AppleModelPlanner.Plan?) {
        pendingPrompts.append(PendingPrompt(prompt: prompt, plan: plan))
        if agentReady, !busy {
            dispatchNext()
        } else if !agentReady {
            add(.agent, .status, "The Mac is not ready yet. I will send this as soon as it is.")
        }
    }

    private func dispatchNext() {
        guard !busy, activeJobId == nil, agentReady, !pendingPrompts.isEmpty else { return }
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
            guard let activeJobId, jobId == activeJobId else { continue }
            let kind = event["kind"] as? String ?? "status"
            let body = (event["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
                finishBusy()
                if body.lowercased().contains("ipa") {
                    Task { [weak self] in
                        _ = await Task.detached(priority: .utility) { Sharing.syncDropToShared() }.value
                        guard let self, !Task.isCancelled else { return }
                        self.builtIPA = Sharing.newestIPA()
                    }
                }
            case "error":
                add(.agent, .error, body)
                announce("Problem. \(body)")
            default:
                add(.agent, .status, body)
            }
        }
    }

    private func finishBusy() {
        busy = false
        activeJobId = nil
        activeSince = nil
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
        add(.agent, .status, "Starting the Mac.")
    }

    func stopMac() {
        if let activeJobId { hv_vibe_cancel(activeJobId) }
        pendingPrompts.removeAll()
        wantsRunning = false
        bootNote = nil
        agentReady = false
        if henge_vm_state() == 1 || henge_vm_state() == 4 {
            henge_vm_stop()
            add(.agent, .status, "Stopping the Mac.")
        }
        finishBusy()
    }

    func wakeAgent() {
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

    func clearError() {
        errorNote = nil
    }
}
