import SwiftUI
import UIKit

/// Types into the Mac. Two invisible views take turns holding the keyboard: one that asks for the
/// on-screen keyboard, with a row of the Mac's own keys above it, and one that doesn't, so that a
/// hardware keyboard works whether or not that is open.
struct KeyboardCatcher: UIViewRepresentable {
    @Binding var active: Bool

    func makeUIView(context: Context) -> Holder { Holder() }

    func updateUIView(_ view: Holder, context: Context) {
        view.typer.onHide = { active = false }
        view.typing = active
        DispatchQueue.main.async { view.takeKeyboard() }
    }

    final class Holder: UIView {
        let listener = KeyListener()
        let typer = CatcherView()
        var typing = false
        private var hiding: NSObjectProtocol?

        override init(frame: CGRect) {
            super.init(frame: frame)
            addSubview(listener)
            addSubview(typer)
            hiding = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillHideNotification,
                                                            object: nil, queue: .main) { [weak self] _ in
                self?.keyboardHid()
            }
        }

        required init?(coder: NSCoder) { fatalError("made in code") }

        deinit {
            if let hiding { NotificationCenter.default.removeObserver(hiding) }
        }

        /// iPadOS's own hide-keyboard key closes the keyboard without asking the app, which then went on
        /// keeping the Mac small, with room for a keyboard that was gone. Stop typing as the row's button does.
        /// A sheet taking the keyboard isn't that: it is handed back when the sheet closes.
        private func keyboardHid() {
            guard typing, let window, window.rootViewController?.presentedViewController == nil else { return }
            typer.onHide()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            takeKeyboard()
        }

        /// Called often, which also takes the keyboard back after a sheet has had it.
        func takeKeyboard() {
            guard let window, window.rootViewController?.presentedViewController == nil else { return }
            let holder: UIView = typing ? typer : listener
            if !holder.isFirstResponder { holder.becomeFirstResponder() }
        }
    }

    /// Whichever view holds the keyboard hears a hardware keyboard's keys here.
    class KeyListener: UIView {
        override var canBecomeFirstResponder: Bool { true }
        /// Fingers belong to the session (they drive the Mac's trackpad), not to iPadOS's undo/copy/paste bar.
        override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = HardwareKeys.send(presses, down: true)
            if !rest.isEmpty { super.pressesBegan(rest, with: event) }
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = HardwareKeys.send(presses, down: false)
            if !rest.isEmpty { super.pressesEnded(rest, with: event) }
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = HardwareKeys.send(presses, down: false)
            if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
        }
    }

    final class CatcherView: KeyListener, UIKeyInput {
        var onHide: () -> Void = {}
        private lazy var row: UIHostingController<ModifierRow> = {
            let host = UIHostingController(rootView: ModifierRow(hide: { [weak self] in self?.onHide() }))
            host.sizingOptions = []
            host.view.backgroundColor = .clear
            host.view.frame = CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 56)
            host.view.autoresizingMask = .flexibleWidth
            return host
        }()

        override var inputAccessoryView: UIView? { row.view }
        var hasText: Bool { true }
        var autocorrectionType: UITextAutocorrectionType = .no
        var autocapitalizationType: UITextAutocapitalizationType = .none
        var spellCheckingType: UITextSpellCheckingType = .no
        var smartQuotesType: UITextSmartQuotesType = .no
        var smartDashesType: UITextSmartDashesType = .no

        func insertText(_ text: String) {
            guard !HardwareKeys.keyJustPressed else { return }
            for c in text { Keys.type(c) }
            StickyKeys.shared.releaseAll()
        }

        func deleteBackward() {
            guard !HardwareKeys.keyJustPressed else { return }
            Keys.press(Keys.backspace)
            StickyKeys.shared.releaseAll()
        }
    }
}

/// Linux input key codes, which the Mac's keyboard device takes.
enum Keys {
    static let backspace: UInt16 = 14
    static let shift: UInt16 = 42
    static let escape: UInt16 = 1
    static let tab: UInt16 = 15
    static let control: UInt16 = 29
    static let option: UInt16 = 56
    static let command: UInt16 = 125
    static let up: UInt16 = 103
    static let left: UInt16 = 105
    static let right: UInt16 = 106
    static let down: UInt16 = 108
    static let returnKey: UInt16 = 28
    static let deleteForward: UInt16 = 111
    static let space: UInt16 = 57
    static let f1: UInt16 = 59
    static let f2: UInt16 = 60
    static let f3: UInt16 = 61
    static let f4: UInt16 = 62
    static let f5: UInt16 = 63
    static let f6: UInt16 = 64
    static let f7: UInt16 = 65
    static let f8: UInt16 = 66
    static let f9: UInt16 = 67
    static let f10: UInt16 = 68
    static let f11: UInt16 = 87
    static let f12: UInt16 = 88
    private static let letters: [Character: UInt16] = [
        "q": 16, "w": 17, "e": 18, "r": 19, "t": 20, "y": 21, "u": 22, "i": 23, "o": 24, "p": 25,
        "a": 30, "s": 31, "d": 32, "f": 33, "g": 34, "h": 35, "j": 36, "k": 37, "l": 38,
        "z": 44, "x": 45, "c": 46, "v": 47, "b": 48, "n": 49, "m": 50,
    ]
    private static let plain: [Character: UInt16] = [
        "1": 2, "2": 3, "3": 4, "4": 5, "5": 6, "6": 7, "7": 8, "8": 9, "9": 10, "0": 11,
        "-": 12, "=": 13, "\t": 15, "[": 26, "]": 27, "\n": 28, ";": 39, "'": 40, "`": 41, "\\": 43,
        ",": 51, ".": 52, "/": 53, " ": 57,
    ]
    private static let shifted: [Character: UInt16] = [
        "!": 2, "@": 3, "#": 4, "$": 5, "%": 6, "^": 7, "&": 8, "*": 9, "(": 10, ")": 11,
        "_": 12, "+": 13, "{": 26, "}": 27, ":": 39, "\"": 40, "~": 41, "|": 43,
        "<": 51, ">": 52, "?": 53,
    ]

    /// Characters on the Option layer of the Mac's US keyboard (1.7.2), so punctuation and
    /// symbols that need Option go in as the same character instead of disappearing.
    private static let optioned: [Character: UInt16] = [
        "¡": 2, "™": 3, "£": 4, "¢": 5, "∞": 6, "§": 7, "¶": 8, "•": 9, "ª": 10, "º": 11,
        "–": 12, "≠": 13, "“": 26, "‘": 27, "«": 43, "…": 39, "æ": 40, "≤": 51, "≥": 52, "÷": 53,
        "å": 30, "∫": 48, "ç": 46, "∂": 32, "ƒ": 33, "©": 34, "˙": 35, "∆": 36, "˚": 37, "¬": 38,
        "µ": 50, "ø": 24, "π": 25, "œ": 16, "®": 19, "ß": 31, "†": 20, "√": 47, "∑": 17, "≈": 45,
        "¥": 21, "Ω": 44
    ]
    private static let optionedShift: [Character: UInt16] = [
        "€": 3, "—": 12, "±": 13, "°": 9, "”": 26, "’": 27, "»": 43, "Æ": 40, "¯": 51, "˘": 52, "¿": 53,
        "Å": 30, "Ç": 46, "Ø": 24, "∏": 25, "Œ": 16
    ]

    /// One key press, with Shift and/or Option for characters on those layers.
    static func press(_ code: UInt16, shifted: Bool = false, optioned: Bool = false) {
        if shifted { henge_vm_key(shift, 1) }
        if optioned { henge_vm_key(option, 1) }
        henge_vm_key(code, 1)
        henge_vm_key(code, 0)
        if optioned { henge_vm_key(option, 0) }
        if shifted { henge_vm_key(shift, 0) }
    }

    /// A letter (or space) with a modifier held.
    static func chord(_ modifier: UInt16, _ c: Character) {
        henge_vm_key(modifier, 1)
        type(c)
        henge_vm_key(modifier, 0)
    }

    /// How one character is pressed: its key code and whether Shift or Option is needed.
    private static func stroke(for c: Character) -> (code: UInt16, shifted: Bool, optioned: Bool)? {
        if c == "\n" || c == "\r" { return (returnKey, false, false) }
        if let code = letters[c] { return (code, false, false) }
        if let lower = c.lowercased().first, lower != c, let code = letters[lower] { return (code, true, false) }
        if let code = plain[c] { return (code, false, false) }
        if let code = shifted[c] { return (code, true, false) }
        if let code = optioned[c] { return (code, false, true) }
        if let code = optionedShift[c] { return (code, true, true) }
        return nil
    }

    /// True when the Mac keyboard has a key press for this character.
    static func canType(_ c: Character) -> Bool { stroke(for: c) != nil }

    /// The Mac's USB keyboard is read every 10 ms, so each report needs a short gap.
    private static let reportGap: UInt64 = 12_000_000

    /// One character with a short pause after each keyboard report, so the Mac's USB keyboard
    /// (read every 10 ms) never loses a press. `extraModifiers` are armed one-shot modifiers.
    /// Returns false when no key press can type the character.
    @MainActor
    @discardableResult
    static func typePaced(_ c: Character, extraModifiers: [UInt16] = []) async -> Bool {
        guard let s = stroke(for: c) else { return false }
        var mods = Set(extraModifiers)
        if s.shifted { mods.insert(shift) }
        if s.optioned { mods.insert(option) }
        let ordered = VibeMacKey.ordered(mods)
        for m in ordered {
            henge_vm_key(m, 1)
            try? await Task.sleep(nanoseconds: reportGap)
        }
        henge_vm_key(s.code, 1)
        try? await Task.sleep(nanoseconds: reportGap)
        henge_vm_key(s.code, 0)
        try? await Task.sleep(nanoseconds: reportGap)
        for m in ordered.reversed() {
            henge_vm_key(m, 0)
            try? await Task.sleep(nanoseconds: reportGap)
        }
        return true
    }

    /// One character at a time, for what the Mac has to keep up with.
    @MainActor static func typeSlowly(_ text: String) async {
        for c in text {
            _ = await typePaced(c)
        }
    }

    static func type(_ c: Character) {
        guard let s = stroke(for: c) else { return }
        press(s.code, shifted: s.shifted, optioned: s.optioned)
    }

    /// The key code for one typed character, or nil for a character the Mac keyboard has no key for.
    static func code(for c: Character) -> UInt16? {
        if let code = letters[c] { return code }
        if let lower = c.lowercased().first, let code = letters[lower] { return code }
        if let code = plain[c] { return code }
        if let code = shifted[c] { return code }
        return nil
    }
}

/// ⌃, ⌥ and ⌘ stay down from a tap until the next key or click, so a shortcut takes one finger.
final class StickyKeys: ObservableObject {
    static let shared = StickyKeys()
    @Published private(set) var down: Set<UInt16> = []

    func toggle(_ code: UInt16) {
        if down.contains(code) {
            henge_vm_key(code, 0)
            down.remove(code)
        } else {
            henge_vm_key(code, 1)
            down.insert(code)
        }
    }

    func releaseAll() {
        guard !down.isEmpty else { return }
        for code in down { henge_vm_key(code, 0) }
        down.removeAll()
    }
}

/// The keys an on-screen keyboard doesn't have, in the slot above it.
struct ModifierRow: View {
    let hide: () -> Void
    @ObservedObject private var sticky = StickyKeys.shared

    var body: some View {
        HStack(spacing: 5) {
            HeldKey(label: "esc", code: Keys.escape)
            HeldKey(label: "tab", code: Keys.tab)
            modifier("⌃", Keys.control, "Control")
            modifier("⌥", Keys.option, "Option")
            modifier("⌘", Keys.command, "Command")
            HeldKey(label: "←", code: Keys.left)
            HeldKey(label: "↑", code: Keys.up)
            HeldKey(label: "↓", code: Keys.down)
            HeldKey(label: "→", code: Keys.right)
            Button(action: hide) {
                Image(systemName: "keyboard.chevron.compact.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Desk.text)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Desk.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .accessibilityLabel("Hide keyboard")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(height: 56)
    }

    private func modifier(_ symbol: String, _ code: UInt16, _ name: String) -> some View {
        let on = sticky.down.contains(code)
        return Button {
            sticky.toggle(code)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            Text(symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(on ? Color.white : Desk.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(on ? Desk.accent : Desk.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .accessibilityLabel(name)
    }
}

/// A key that goes down when touched and up when let go, so holding it repeats as on a Mac.
private struct HeldKey: View {
    let label: String
    let code: UInt16
    @State private var down = false

    var body: some View {
        Text(label)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Desk.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(down ? Desk.accent : Desk.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !down else { return }
                        down = true
                        henge_vm_key(code, 1)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                    .onEnded { _ in
                        down = false
                        henge_vm_key(code, 0)
                        StickyKeys.shared.releaseAll()
                    }
            )
            .accessibilityLabel(label)
    }
}
