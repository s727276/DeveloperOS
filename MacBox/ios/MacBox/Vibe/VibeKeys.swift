import Foundation
import SwiftUI
import UIKit

/// Names for the Mac's keys, in plain words for VoiceOver.
enum VibeMacKey {
    /// Canonical order for modifiers in a chord: Control, Option, Shift, Command.
    static let modifierOrder: [UInt16] = [Keys.control, Keys.option, Keys.shift, Keys.command]

    static func ordered(_ set: Set<UInt16>) -> [UInt16] {
        modifierOrder.filter { set.contains($0) }
    }

    static func modifierName(_ code: UInt16) -> String {
        switch code {
        case Keys.control: return "Control"
        case Keys.option: return "Option"
        case Keys.shift: return "Shift"
        case Keys.command: return "Command"
        default: return "Key"
        }
    }
}

/// A key in the More shortcuts list: its label, plain spoken name and Linux input key code.
struct VibeMacKeyOption: Identifiable {
    let id: String
    let label: String
    let spoken: String
    let code: UInt16

    static let all: [VibeMacKeyOption] = build()

    private static func build() -> [VibeMacKeyOption] {
        var list: [VibeMacKeyOption] = []
        for letter in "abcdefghijklmnopqrstuvwxyz" {
            if let code = Keys.code(for: letter) {
                let upper = String(letter).uppercased()
                list.append(VibeMacKeyOption(id: "letter-\(letter)", label: upper, spoken: upper, code: code))
            }
        }
        for digit in "1234567890" {
            if let code = Keys.code(for: digit) {
                list.append(VibeMacKeyOption(id: "digit-\(digit)", label: String(digit), spoken: String(digit), code: code))
            }
        }
        let specials: [(String, String, UInt16)] = [
            ("Return", "Return", Keys.returnKey),
            ("Tab", "Tab", Keys.tab),
            ("Escape", "Escape", Keys.escape),
            ("Space", "Space", Keys.space),
            ("Delete", "Delete", Keys.backspace),
            ("Fwd Delete", "Forward Delete", Keys.deleteForward),
            ("←", "Left Arrow", Keys.left),
            ("→", "Right Arrow", Keys.right),
            ("↑", "Up Arrow", Keys.up),
            ("↓", "Down Arrow", Keys.down),
            ("-", "Minus", 12),
            ("=", "Equals", 13),
            ("[", "Left Bracket", 26),
            ("]", "Right Bracket", 27),
            (";", "Semicolon", 39),
            ("'", "Quote", 40),
            ("`", "Grave Accent", 41),
            ("\\", "Backslash", 43),
            (",", "Comma", 51),
            (".", "Period", 52),
            ("/", "Slash", 53)
        ]
        for item in specials {
            list.append(VibeMacKeyOption(id: "special-\(item.1)", label: item.0, spoken: item.1, code: item.2))
        }
        let functions: [(String, UInt16)] = [
            ("F1", Keys.f1), ("F2", Keys.f2), ("F3", Keys.f3), ("F4", Keys.f4), ("F5", Keys.f5), ("F6", Keys.f6),
            ("F7", Keys.f7), ("F8", Keys.f8), ("F9", Keys.f9), ("F10", Keys.f10), ("F11", Keys.f11), ("F12", Keys.f12)
        ]
        for item in functions {
            list.append(VibeMacKeyOption(id: "key-\(item.0)", label: item.0, spoken: item.0, code: item.1))
        }
        return list
    }
}

/// One common macOS shortcut shown as a single button in the Mac key row.
struct MacShortcut: Identifiable {
    let id: String
    let title: String
    let keyLabel: String
    let modifiers: [UInt16]
    let key: UInt16

    /// Plain spoken name, for example "Command Shift 4".
    var spoken: String {
        (modifiers.map(VibeMacKey.modifierName) + [keyLabel]).joined(separator: " ")
    }

    static let common: [MacShortcut] = {
        func letter(_ c: Character) -> UInt16 { Keys.code(for: c) ?? 0 }
        return [
            MacShortcut(id: "cmd-c", title: "Cmd+C", keyLabel: "C", modifiers: [Keys.command], key: letter("c")),
            MacShortcut(id: "cmd-v", title: "Cmd+V", keyLabel: "V", modifiers: [Keys.command], key: letter("v")),
            MacShortcut(id: "cmd-x", title: "Cmd+X", keyLabel: "X", modifiers: [Keys.command], key: letter("x")),
            MacShortcut(id: "cmd-a", title: "Cmd+A", keyLabel: "A", modifiers: [Keys.command], key: letter("a")),
            MacShortcut(id: "cmd-z", title: "Cmd+Z", keyLabel: "Z", modifiers: [Keys.command], key: letter("z")),
            MacShortcut(id: "cmd-s", title: "Cmd+S", keyLabel: "S", modifiers: [Keys.command], key: letter("s")),
            MacShortcut(id: "cmd-q", title: "Cmd+Q", keyLabel: "Q", modifiers: [Keys.command], key: letter("q")),
            MacShortcut(id: "cmd-w", title: "Cmd+W", keyLabel: "W", modifiers: [Keys.command], key: letter("w")),
            MacShortcut(id: "cmd-n", title: "Cmd+N", keyLabel: "N", modifiers: [Keys.command], key: letter("n")),
            MacShortcut(id: "cmd-t", title: "Cmd+T", keyLabel: "T", modifiers: [Keys.command], key: letter("t")),
            MacShortcut(id: "cmd-tab", title: "Cmd+Tab", keyLabel: "Tab", modifiers: [Keys.command], key: Keys.tab),
            MacShortcut(id: "cmd-space", title: "Cmd+Space", keyLabel: "Space", modifiers: [Keys.command], key: Keys.space),
            MacShortcut(id: "cmd-opt-esc", title: "Cmd+Opt+Esc", keyLabel: "Escape", modifiers: [Keys.command, Keys.option], key: Keys.escape),
            MacShortcut(id: "cmd-shift-3", title: "Cmd+Shift+3", keyLabel: "3", modifiers: [Keys.command, Keys.shift], key: letter("3")),
            MacShortcut(id: "cmd-shift-4", title: "Cmd+Shift+4", keyLabel: "4", modifiers: [Keys.command, Keys.shift], key: letter("4"))
        ]
    }()
}

/// State of the Mac keyboard row and the Mac VoiceOver key. Text typed with the iPhone keyboard
/// goes to the Mac. Keys go to the Mac's own virtual keyboard device, so they work at setup,
/// at the login window and on the desktop, with or without the helper running.
final class MacKeyboardState: ObservableObject {
    static let shared = MacKeyboardState()

    /// True while typed text and key buttons go to the Mac. MacBox has no chat, so it starts true.
    @Published var macMode = true
    /// One-shot modifiers: a tap arms one, the next key or shortcut sends with it, then it clears.
    @Published var armed: Set<UInt16> = []
    /// Latched modifiers on the Mac tab: a tap holds one down in the Mac until the next key is
    /// sent or it is tapped again. They stay down for Mac screen trackpad gestures.
    @Published var held: Set<UInt16> = []
    /// The Mac VoiceOver key: holds Control and Option together while on.
    @Published var voiceOverKeyDown = false
    @Published var moreShortcuts = false
    /// Bumped to ask the Mac text field to become first responder.
    @Published var focusTicket = 0

    private init() {}

    private func running() -> Bool {
        if henge_vm_state() == 1 { return true }
        UIAccessibility.post(notification: .announcement, argument: "The Mac is not running.")
        return false
    }

    private func announce(_ text: String) {
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    // MARK: Mode

    func setMacMode(_ on: Bool) {
        guard on != macMode else { return }
        if on, !running() { return }
        macMode = on
        if !on { armed.removeAll() }
    }

    func requestFocus() {
        focusTicket += 1
    }

    // MARK: Sticky one-shot modifiers

    func toggleArmed(_ code: UInt16) {
        guard running() else { return }
        if armed.contains(code) {
            armed.remove(code)
            announce("\(VibeMacKey.modifierName(code)) off. The next key sends without it.")
        } else {
            armed.insert(code)
            let names = VibeMacKey.ordered(armed).map(VibeMacKey.modifierName).joined(separator: " and ")
            announce("\(names) armed. The next key or shortcut sends with it, then it clears.")
        }
    }

    // MARK: Latched (held) modifiers on the Mac tab

    private func joinedNames(_ set: Set<UInt16>) -> String {
        VibeMacKey.ordered(set).map(VibeMacKey.modifierName).joined(separator: " and ")
    }

    /// A tap latches the modifier: the key goes down in the Mac and stays down while the user
    /// touches the Mac screen trackpad or taps another key. A second tap releases it. A key
    /// press releases it too, like sticky keys. The held state lives here, not in a view, so it
    /// survives VoiceOver focus moving away from the button.
    func toggleHeld(_ code: UInt16) {
        guard running() else { return }
        let name = VibeMacKey.modifierName(code)
        if held.contains(code) {
            held.remove(code)
            if !(voiceOverKeyDown && (code == Keys.control || code == Keys.option)) {
                henge_vm_key(code, 0)
            }
            let rest = held.isEmpty ? "No modifiers are held." : "\(joinedNames(held)) still held."
            announce("\(name) released. \(rest)")
        } else {
            henge_vm_key(code, 1)
            held.insert(code)
            announce("\(joinedNames(held)) held down. Use the Mac screen trackpad or tap a key. Tap again to release.")
        }
    }

    // MARK: Sending keys

    /// Sends one key, with its own modifiers plus any armed or held ones, then clears the armed
    /// and held ones. Held modifiers are already down in the Mac, so they are not pressed again.
    func send(key: UInt16, modifiers: [UInt16] = [], keyLabel: String, useArmed: Bool = true, announce spoken: Bool = true) {
        guard running() else { return }
        let heldNow = held
        var set = Set(modifiers)
        if useArmed { set.formUnion(armed) }
        set.formUnion(heldNow)
        let mods = VibeMacKey.ordered(set)
        for m in mods where !heldNow.contains(m) { henge_vm_key(m, 1) }
        henge_vm_key(key, 1)
        henge_vm_key(key, 0)
        for m in mods.reversed() { henge_vm_key(m, 0) }
        if useArmed { armed.removeAll() }
        if !heldNow.isEmpty { held.removeAll() }
        if spoken {
            let full = (mods.map(VibeMacKey.modifierName) + [keyLabel]).joined(separator: " ")
            let released = heldNow.isEmpty ? "" : " \(joinedNames(heldNow)) released."
            announce("Sent \(full) to the Mac.\(released)")
        }
    }

    // MARK: Real Return key

    /// Return presses run in order on their own queue, so the main thread never waits.
    private static let returnQueue = DispatchQueue(label: "macbox.return.key")

    /// Presses Return in the Mac as a real key: down, a short hold, then up. Any armed or
    /// extra modifiers go down before it and up after it, each with a short pause. The Mac's
    /// USB keyboard is read every 10 ms, so the 80 ms hold lets the Mac see the key down for
    /// several reads before the key up. Setup Assistant accepts this Return. The text box
    /// needs no text and no modifier. Says "Sent Return to the Mac." when nothing is armed.
    func sendReturn(extraModifiers: [UInt16] = [], useArmed: Bool = true, announce spoken: Bool = true) {
        guard running() else { return }
        let heldNow = held
        var set = Set(extraModifiers)
        if useArmed { set.formUnion(armed) }
        set.formUnion(heldNow)
        let mods = VibeMacKey.ordered(set)
        if useArmed { armed.removeAll() }
        if !heldNow.isEmpty { held.removeAll() }
        let full = (mods.map(VibeMacKey.modifierName) + ["Return"]).joined(separator: " ")
        let released = heldNow.isEmpty ? "" : " \(joinedNames(heldNow)) released."
        MacKeyboardState.returnQueue.async {
            for m in mods where !heldNow.contains(m) {
                henge_vm_key(m, 1)
                usleep(20_000)
            }
            henge_vm_key(Keys.returnKey, 1)
            usleep(80_000)
            henge_vm_key(Keys.returnKey, 0)
            usleep(20_000)
            for m in mods.reversed() {
                henge_vm_key(m, 0)
                usleep(20_000)
            }
            if spoken {
                DispatchQueue.main.async {
                    UIAccessibility.post(notification: .announcement, argument: "Sent \(full) to the Mac.\(released)")
                }
            }
        }
    }

    /// Types text from the iPhone keyboard into the Mac. An armed or held modifier applies to the first character.
    func typeText(_ text: String) {
        guard running() else { return }
        let heldNow = held
        var first = true
        for c in text {
            if first, !armed.isEmpty || !heldNow.isEmpty {
                let mods = VibeMacKey.ordered(armed.union(heldNow))
                for m in mods where !heldNow.contains(m) { henge_vm_key(m, 1) }
                Keys.type(c)
                for m in mods.reversed() { henge_vm_key(m, 0) }
                armed.removeAll()
                if !heldNow.isEmpty { held.removeAll() }
            } else {
                Keys.type(c)
            }
            first = false
        }
    }

    /// The last typing job, so two taps never mix their keys.
    private var typingQueue: Task<Void, Never>?

    /// Types text from the phone text box into the Mac (1.7.2). The characters go one at a time
    /// with a short pause after each keyboard report, so the Mac's USB keyboard keeps up and
    /// none go missing. Text with a character the keyboard has no key for (emoji, accents) is
    /// inserted from the helper's clipboard with Command-V when the helper is running. When
    /// `pressReturnAfter` is true, it then presses Return in the Mac once, with nothing else.
    /// An armed or held modifier applies to the first character (or to Return when the text is
    /// empty), then clears. Held modifiers are already down in the Mac and let go after the
    /// first character. `completion` runs on the main thread when typing is done. Returns false
    /// when the Mac is not running.
    @MainActor
    @discardableResult
    func sendText(_ text: String, pressReturnAfter: Bool, completion: (() -> Void)? = nil) -> Bool {
        guard running() else { return false }
        let usesArmed = !text.isEmpty || pressReturnAfter
        let heldNow = usesArmed ? held : []
        let armedMods = usesArmed ? VibeMacKey.ordered(armed) : []
        let mods = VibeMacKey.ordered(Set(armedMods).union(heldNow))
        if usesArmed {
            if !armedMods.isEmpty { armed.removeAll() }
            if !heldNow.isEmpty { held.removeAll() }
        }
        let body = text
        let previous = typingQueue
        typingQueue = Task { @MainActor in
            await previous?.value
            var pasted = false
            var heldReleased = heldNow.isEmpty
            if !body.isEmpty {
                if body.contains(where: { !Keys.canType($0) }) {
                    // Let go of held modifiers before a clipboard paste, so the paste is a plain Cmd+V.
                    for m in VibeMacKey.ordered(heldNow).reversed() {
                        henge_vm_key(m, 0)
                        try? await Task.sleep(nanoseconds: 12_000_000)
                    }
                    heldReleased = true
                    pasted = await Sharing.pasteExact(body)
                }
                if !pasted {
                    var first = true
                    for c in body {
                        _ = await Keys.typePaced(c, extraModifiers: first ? armedMods : [])
                        if first, !heldReleased {
                            for m in VibeMacKey.ordered(heldNow).reversed() {
                                henge_vm_key(m, 0)
                                try? await Task.sleep(nanoseconds: 12_000_000)
                            }
                            heldReleased = true
                        }
                        first = false
                    }
                }
            }
            if pressReturnAfter {
                if pasted {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                } else if !body.isEmpty {
                    try? await Task.sleep(nanoseconds: 80_000_000)
                }
                let returnMods = body.isEmpty ? mods.filter { !heldNow.contains($0) } : []
                let releaseMods = body.isEmpty ? mods : []
                for m in returnMods {
                    henge_vm_key(m, 1)
                    try? await Task.sleep(nanoseconds: 12_000_000)
                }
                henge_vm_key(Keys.returnKey, 1)
                try? await Task.sleep(nanoseconds: 80_000_000)
                henge_vm_key(Keys.returnKey, 0)
                for m in releaseMods.reversed() {
                    henge_vm_key(m, 0)
                    try? await Task.sleep(nanoseconds: 12_000_000)
                }
            }
            completion?()
        }
        return true
    }

    /// The iPhone keyboard's Delete key while Mac mode is on.
    func typeBackspace() {
        guard running() else { return }
        let heldNow = held
        let mods = VibeMacKey.ordered(armed.union(heldNow))
        for m in mods where !heldNow.contains(m) { henge_vm_key(m, 1) }
        henge_vm_key(Keys.backspace, 1)
        henge_vm_key(Keys.backspace, 0)
        for m in mods.reversed() { henge_vm_key(m, 0) }
        if !armed.isEmpty { armed.removeAll() }
        if !heldNow.isEmpty { held.removeAll() }
    }

    /// The iPhone keyboard's Return key while Mac mode is on: a real, paced Return key press.
    func pressReturn() {
        sendReturn(announce: false)
    }

    // MARK: Mac VoiceOver key (holds Control and Option)

    func toggleVoiceOverKey() {
        if voiceOverKeyDown {
            releaseVoiceOverKey(silent: false)
        } else {
            guard running() else { return }
            if !held.contains(Keys.control) { henge_vm_key(Keys.control, 1) }
            if !held.contains(Keys.option) { henge_vm_key(Keys.option, 1) }
            voiceOverKeyDown = true
            announce("Mac VoiceOver key, on. Control and Option are held down in the Mac.")
        }
    }

    func releaseVoiceOverKey(silent: Bool) {
        guard voiceOverKeyDown else { return }
        if !held.contains(Keys.option) { henge_vm_key(Keys.option, 0) }
        if !held.contains(Keys.control) { henge_vm_key(Keys.control, 0) }
        voiceOverKeyDown = false
        if !silent { announce("Mac VoiceOver key, off. Control and Option are released.") }
    }

    /// The Mac stopped or restarted: let go of every held key.
    func resetForStoppedMac() {
        if voiceOverKeyDown {
            henge_vm_key(Keys.option, 0)
            henge_vm_key(Keys.control, 0)
            voiceOverKeyDown = false
        }
        for m in VibeMacKey.ordered(held).reversed() { henge_vm_key(m, 0) }
        if !held.isEmpty { held.removeAll() }
        if !armed.isEmpty { armed.removeAll() }
    }
}
