import Foundation

/// What this install was actually signed with: the entitlements in the project are only a
/// request, and a signing certificate without them leaves them out.
enum Entitlements {
    /// Read again on each use, so the Diagnostics checker and a new boot show the real state now.
    static var increasedMemory: Bool { has("com.apple.developer.kernel.increased-memory-limit") }
    /// Extra memory while developing and testing (the debugging variant of the memory limit).
    static var increasedDebuggingMemory: Bool { has("com.apple.developer.kernel.increased-debugging-memory-limit") }
    static var extendedAddressing: Bool { has("com.apple.developer.kernel.extended-virtual-addressing") }
    /// What iOS allowed when the app opened, before the JIT region took its share.
    static let memoryLimitAtLaunch = henge_available_memory()

    /// The same answers as one read, for the Diagnostics section. `lowMemorySkip` is the GPU replay
    /// rule: skip a Mac frame when memory is low only when the increased memory limit is not in force.
    struct Snapshot {
        let increasedMemory: Bool
        let increasedDebuggingMemory: Bool
        let extendedAddressing: Bool
        let memoryLimitAtLaunch: UInt64
        let memoryLimitText: String
        let lowMemorySkip: Bool
        /// One short plain line that says which memory limit this install got.
        let limitLine: String
    }

    static func snapshot() -> Snapshot {
        let increased = has("com.apple.developer.kernel.increased-memory-limit")
        let debugging = has("com.apple.developer.kernel.increased-debugging-memory-limit")
        let extended = has("com.apple.developer.kernel.extended-virtual-addressing")
        let limit = UInt64(memoryLimitAtLaunch)
        let text = limit > 0 ? String(format: "%.1f GB", Double(limit) / 1_073_741_824.0) : "Not reported"
        let which: String
        switch (increased, debugging) {
        case (true, true): which = "Both memory limits are on: the increased memory limit and the debugging memory limit."
        case (true, false): which = "Only the increased memory limit is on. The debugging memory limit is off."
        case (false, true): which = "Only the debugging memory limit is on. The increased memory limit is off."
        default: which = "Neither memory limit is on."
        }
        let limitLine = "\(which) Limit at launch: \(text)."
        return Snapshot(increasedMemory: increased, increasedDebuggingMemory: debugging, extendedAddressing: extended,
                        memoryLimitAtLaunch: limit, memoryLimitText: text, lowMemorySkip: !increased, limitLine: limitLine)
    }

    /// One short VoiceOver-friendly line for Settings and the Mac tab: which memory limit this install got.
    static var limitLine: String { snapshot().limitLine }

    /// Plain words for the Diagnostics section. The first sentence says which memory limit this install got.
    static var explanation: String {
        "\(snapshot().limitLine) The entitlement checker reads what iOS gave this install, not what the app asked for. Increased memory limit lets MacBox hold the Mac's memory outside the normal app limit; the Mac gets the memory you chose, up to the safe limit, and the GPU replay draws every valid Mac frame even when free memory is low. Without it, MacBox gives the Mac less memory and skips a Mac frame when free memory is low, so the Metal driver does not abort the app. The debugging memory limit is for development and internal testing; it may allow more memory than the normal limit, and it is not meant for release builds. Extended virtual addressing gives the app more room for the Mac's memory. JIT must be on for the Mac to run."
    }

    /// Writes the state of this install to Documents/henge.log and returns the plain line.
    @discardableResult
    static func logState(_ tag: String = "entitlement") -> String {
        let s = snapshot()
        let line = "Memory limits: increased \(s.increasedMemory ? "yes" : "no"), debugging \(s.increasedDebuggingMemory ? "yes" : "no"); extended virtual addressing: \(s.extendedAddressing ? "on" : "off"); memory limit at launch: \(s.memoryLimitText); low memory pass skip: \(s.lowMemorySkip ? "on" : "off")"
        HengeLog.log(tag, line)
        return line
    }

    /// Tells the GPU replay how to treat low memory, before a Mac starts, and logs the mode.
    static func applyLowMemorySkipMode() {
        let s = snapshot()
        henge_vm_set_low_memory_skip(s.lowMemorySkip ? 1 : 0)
        HengeLog.log("entitlement", "pvg: low memory skip \(s.lowMemorySkip ? "on" : "off") (increased memory limit \(s.increasedMemory ? "yes" : "no"), debugging memory limit \(s.increasedDebuggingMemory ? "yes" : "no"))")
    }

    private typealias CreateFromSelf = @convention(c) (CFAllocator?) -> CFTypeRef?
    private typealias CopyValue = @convention(c) (CFTypeRef, CFString, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> CFTypeRef?

    static func has(_ name: String) -> Bool {
        let handle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let create = dlsym(handle, "SecTaskCreateFromSelf"), let copy = dlsym(handle, "SecTaskCopyValueForEntitlement") else { return false }
        guard let task = unsafeBitCast(create, to: CreateFromSelf.self)(nil) else { return false }
        return (unsafeBitCast(copy, to: CopyValue.self)(task, name as CFString, nil) as? NSNumber)?.boolValue ?? false
    }

    /// A string entitlement this install carries, or nil when it is not there.
    static func string(_ name: String) -> String? {
        let handle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let create = dlsym(handle, "SecTaskCreateFromSelf"), let copy = dlsym(handle, "SecTaskCopyValueForEntitlement") else { return nil }
        guard let task = unsafeBitCast(create, to: CreateFromSelf.self)(nil) else { return nil }
        return unsafeBitCast(copy, to: CopyValue.self)(task, name as CFString, nil) as? String
    }
}
