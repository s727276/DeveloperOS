import SwiftUI
import UIKit

/// The Mac key row that sits above the normal iPhone keyboard. It is an input accessory view,
/// not a keyboard: the typed keys come from the standard iOS keyboard. Every button is plain
/// and big, with a short VoiceOver label and a spoken result.
struct VibeMacKeyRow: View {
    @ObservedObject private var keys = MacKeyboardState.shared
    @AppStorage("vibe.keyboard.returnLineBreak") private var returnLineBreak = true
    /// Type sends the text in the box into the Mac with no Return. Return sends the text, then
    /// presses Return in the Mac when the Settings switch "Return key sends line breaks" is on.
    var onType: (() -> Void)? = nil
    var onReturn: (() -> Void)? = nil

    private let modifiers: [KeyRowItem] = [
        KeyRowItem(id: "control", title: "⌃ Control", code: Keys.control, name: "Control"),
        KeyRowItem(id: "option", title: "⌥ Option", code: Keys.option, name: "Option"),
        KeyRowItem(id: "command", title: "⌘ Command", code: Keys.command, name: "Command"),
        KeyRowItem(id: "shift", title: "⇧ Shift", code: Keys.shift, name: "Shift")
    ]

    private let keyButtons: [KeyRowItem] = [
        KeyRowItem(id: "escape", title: "esc", code: Keys.escape, name: "Escape"),
        KeyRowItem(id: "tab", title: "tab", code: Keys.tab, name: "Tab"),
        KeyRowItem(id: "return", title: "return", code: Keys.returnKey, name: "Return"),
        KeyRowItem(id: "delete", title: "delete", code: Keys.backspace, name: "Delete"),
        KeyRowItem(id: "forward-delete", title: "fwd del", code: Keys.deleteForward, name: "Forward Delete"),
        KeyRowItem(id: "left", title: "←", code: Keys.left, name: "Left Arrow"),
        KeyRowItem(id: "up", title: "↑", code: Keys.up, name: "Up Arrow"),
        KeyRowItem(id: "down", title: "↓", code: Keys.down, name: "Down Arrow"),
        KeyRowItem(id: "right", title: "→", code: Keys.right, name: "Right Arrow")
    ]

    var body: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    modeButton
                    if keys.macMode {
                        divider
                        typeTextButton
                        returnTextButton
                    }
                    divider
                    ForEach(modifiers) { item in
                        modifierButton(item.title, item.code, item.name)
                    }
                    divider
                    ForEach(keyButtons) { item in
                        keyButton(item.title, item.code, item.name)
                    }
                }
                .padding(.horizontal, 8)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(MacShortcut.common) { shortcut in
                        shortcutButton(shortcut)
                    }
                    Button {
                        keys.moreShortcuts = true
                    } label: {
                        rowLabel("More shortcuts…", on: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("More shortcuts")
                    .accessibilityHint("Opens a list where you pick modifiers and then any key to send to the Mac.")
                }
                .padding(.horizontal, 8)
            }
        }
        .padding(.vertical, 6)
        .frame(height: 100)
        .frame(maxWidth: .infinity)
        .background(Desk.tabBar)
        .overlay(alignment: .top) { Rectangle().fill(Desk.hairline).frame(height: 0.5) }
    }

    private var divider: some View {
        Rectangle()
            .fill(Desk.hairline)
            .frame(width: 1, height: 26)
            .padding(.horizontal, 2)
            .accessibilityHidden(true)
    }

    private func rowLabel(_ text: String, on: Bool) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(on ? Color.white : Desk.text)
            .padding(.horizontal, 12)
            .frame(minWidth: 56, minHeight: 40)
            .background(on ? Desk.accent : Desk.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// The Type key: types the text box into the Mac with no Return.
    private var typeTextButton: some View {
        Button {
            onType?()
        } label: {
            rowLabel("Type", on: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Type. Types your text into the Mac with no Return.")
        .accessibilityHint("Double tap to type your text into the Mac with no Return. The text box clears after it.")
    }

    /// The Return key: types the text box into the Mac, then presses Return once when the switch
    /// "Return key sends line breaks" is on. With the switch off it types the text with no Return.
    private var returnTextButton: some View {
        Button {
            onReturn?()
        } label: {
            rowLabel("Return", on: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(returnLineBreak
            ? "Return. Types your text, then presses Return in the Mac."
            : "Return. Types your text into the Mac with no Return.")
        .accessibilityHint("Double tap to type your text into the Mac. The text box clears after it.")
    }

    private var modeButton: some View {
        Button {
            keys.setMacMode(!keys.macMode)
        } label: {
            rowLabel(keys.macMode ? "To Mac: on" : "To Chat", on: keys.macMode)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mac keyboard")
        .accessibilityValue(keys.macMode ? "on. Text goes to the Mac." : "off. Text goes to the chat.")
        .accessibilityHint("Double tap to switch where typed text goes.")
    }

    private func modifierButton(_ title: String, _ code: UInt16, _ name: String) -> some View {
        let on = keys.armed.contains(code)
        return Button {
            keys.toggleArmed(code)
        } label: {
            rowLabel(title, on: on)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name) modifier")
        .accessibilityValue(on ? "armed. The next key sends with it, then it clears." : "off")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint("Double tap to arm or clear this modifier for the next key or shortcut.")
    }

    private func keyButton(_ title: String, _ code: UInt16, _ name: String) -> some View {
        Button {
            keys.send(key: code, keyLabel: name)
        } label: {
            rowLabel(title, on: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityHint("Sends \(name) to the Mac.")
    }

    private func shortcutButton(_ shortcut: MacShortcut) -> some View {
        Button {
            keys.send(key: shortcut.key, modifiers: shortcut.modifiers, keyLabel: shortcut.keyLabel)
        } label: {
            rowLabel(shortcut.title, on: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(shortcut.spoken)
        .accessibilityHint("Sends \(shortcut.spoken) to the Mac.")
    }
}

/// One button in the Mac key row.
private struct KeyRowItem: Identifiable {
    let id: String
    let title: String
    let code: UInt16
    let name: String
}

/// One modifier button in the More shortcuts list.
private struct ModifierItem: Identifiable {
    let id: String
    let code: UInt16
    let name: String
}

/// The chat text field. It uses the normal iOS keyboard and adds `VibeMacKeyRow` as its input
/// accessory view. In chat mode text goes into the chat box; in Mac mode text goes to the Mac.
struct MacComposerField: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var onSubmit: () -> Void
    /// Type key in the Mac key row: sends the box text into the Mac with no Return.
    var onType: () -> Void = {}
    /// Return key in the Mac key row and the iPhone keyboard's return key: sends the box text,
    /// then presses Return in the Mac when the Settings switch is on.
    var onReturn: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.onTextChange = { [weak coordinator = context.coordinator] value in
            coordinator?.textChanged(value)
        }
        field.font = .preferredFont(forTextStyle: .title3)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = UIColor(Desk.text)
        field.tintColor = UIColor(Desk.accentLight)
        field.backgroundColor = .clear
        field.borderStyle = .none
        field.returnKeyType = .send
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.inputAccessoryView = context.coordinator.makeAccessory()
        field.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        context.coordinator.field = field
        configure(field)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        // Only write the box when the text changed outside the field (a send cleared it, or the
        // chat draft came back). Never overwrite while the field has marked text, as dictation
        // and iPhone VoiceOver use while they compose characters.
        if field.text != text && field.markedTextRange == nil {
            field.text = text
        }
        configure(field)
        let ticket = MacKeyboardState.shared.focusTicket
        if ticket != context.coordinator.lastFocusTicket {
            context.coordinator.lastFocusTicket = ticket
            DispatchQueue.main.async { field.becomeFirstResponder() }
        }
    }

    private func configure(_ field: Field) {
        let state = MacKeyboardState.shared
        let newPlaceholder = state.macMode ? "Text for the Mac, then Return or Type" : placeholder
        let newLabel = state.macMode ? "Mac keyboard input" : "Prompt"
        let newHint = state.macMode
            ? "Text you type stays in this box until you tap Return or Type in the row above the keyboard. Text goes to the Mac then. Tap Mac keyboard in the row to type in the chat again."
            : "Type or dictate what you want the agent to build or install."
        // Set these only when they change, so iPhone VoiceOver does not re-read the field on
        // every typed character.
        if field.placeholder != newPlaceholder { field.placeholder = newPlaceholder }
        if field.accessibilityLabel != newLabel { field.accessibilityLabel = newLabel }
        if field.accessibilityHint != newHint { field.accessibilityHint = newHint }
        field.applyMode(state.macMode)
    }

    final class Field: UITextField {
        var onTextChange: ((String) -> Void)?
        private(set) var macMode = false

        override func insertText(_ text: String) {
            super.insertText(text)
            onTextChange?(self.text ?? "")
        }

        override func deleteBackward() {
            super.deleteBackward()
            onTextChange?(self.text ?? "")
        }

        override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
            super.setMarkedText(markedText, selectedRange: selectedRange)
            onTextChange?(self.text ?? "")
        }

        override func unmarkText() {
            super.unmarkText()
            onTextChange?(self.text ?? "")
        }

        func applyMode(_ mac: Bool) {
            let changed = mac != macMode
            macMode = mac
            // Mac mode uses the return key, not the send key: it types the text into the Mac.
            // Change each trait only when it differs, so typing does not reload the keyboard.
            let keyType: UIReturnKeyType = mac ? .default : .send
            if returnKeyType != keyType { returnKeyType = keyType }
            let autocorrect: UITextAutocorrectionType = mac ? .no : .default
            if autocorrectionType != autocorrect { autocorrectionType = autocorrect }
            let autocapitalize: UITextAutocapitalizationType = mac ? .none : .sentences
            if autocapitalizationType != autocapitalize { autocapitalizationType = autocapitalize }
            let spell: UITextSpellCheckingType = mac ? .no : .default
            if spellCheckingType != spell { spellCheckingType = spell }
            let quotes: UITextSmartQuotesType = mac ? .no : .default
            if smartQuotesType != quotes { smartQuotesType = quotes }
            let dashes: UITextSmartDashesType = mac ? .no : .default
            if smartDashesType != dashes { smartDashesType = dashes }
            if changed { reloadInputViews() }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: MacComposerField
        weak var field: Field?
        var lastFocusTicket = 0
        private var rowHost: UIHostingController<VibeMacKeyRow>?

        init(_ parent: MacComposerField) {
            self.parent = parent
        }

        func makeAccessory() -> UIView {
            let row = VibeMacKeyRow(onType: { [weak self] in self?.parent.onType() },
                                    onReturn: { [weak self] in self?.parent.onReturn() })
            let host = UIHostingController(rootView: row)
            host.sizingOptions = []
            host.view.backgroundColor = .clear
            host.view.frame = CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 100)
            host.view.autoresizingMask = .flexibleWidth
            rowHost = host
            return host.view
        }

        func textChanged(_ text: String) {
            if parent.text != text { parent.text = text }
        }

        @objc func editingChanged(_ field: UITextField) {
            textChanged(field.text ?? "")
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if MacKeyboardState.shared.macMode {
                // The return key types the box text into the Mac and then presses Return.
                parent.onReturn()
            } else {
                parent.onSubmit()
            }
            return false
        }
    }
}

/// "More shortcuts": pick any modifiers, then tap any key. Sends the full shortcut to the Mac.
struct MoreShortcutsView: View {
    @ObservedObject private var keys = MacKeyboardState.shared
    @Environment(\.dismiss) private var dismiss
    @State private var modifiers: Set<UInt16> = []

    private let modifierList: [ModifierItem] = [
        ModifierItem(id: "control", code: Keys.control, name: "Control"),
        ModifierItem(id: "option", code: Keys.option, name: "Option"),
        ModifierItem(id: "command", code: Keys.command, name: "Command"),
        ModifierItem(id: "shift", code: Keys.shift, name: "Shift")
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(summaryLine)
                        .font(.headline)
                        .foregroundStyle(Desk.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Pick one or more modifiers. They stay picked for every key you tap here. Then pick a key.")
                        .font(.footnote)
                        .foregroundStyle(Desk.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        ForEach(modifierList) { item in
                            let on = modifiers.contains(item.code)
                            Button {
                                toggle(item.code)
                            } label: {
                                Text(item.name)
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: 52)
                                    .background(on ? Desk.accent : Desk.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(item.name) modifier")
                            .accessibilityValue(on ? "picked" : "not picked")
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .accessibilityHint("Double tap to pick or unpick this modifier.")
                        }
                    }
                    Text("Keys")
                        .font(.headline)
                        .foregroundStyle(Desk.text)
                        .accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], spacing: 8) {
                        ForEach(VibeMacKeyOption.all) { option in
                            Button {
                                send(option)
                            } label: {
                                Text(option.label)
                                    .font(.system(size: 16, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                    .foregroundStyle(Desk.text)
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: 46)
                                    .background(Desk.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(option.spoken)
                            .accessibilityHint(hint(for: option))
                        }
                    }
                }
                .padding(16)
            }
            .background(Desk.page.ignoresSafeArea())
            .navigationTitle("More shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Desk.tabBar, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityLabel("Done with more shortcuts")
                }
            }
        }
    }

    private var chosen: [UInt16] { VibeMacKey.ordered(modifiers) }

    private var summaryLine: String {
        let names = chosen.map(VibeMacKey.modifierName).joined(separator: " ")
        return names.isEmpty
            ? "No modifiers picked. Tap a key to send it alone."
            : "\(names) picked. Tap a key to send \(names) with it."
    }

    private func toggle(_ code: UInt16) {
        if modifiers.contains(code) { modifiers.remove(code) } else { modifiers.insert(code) }
        let names = chosen.map(VibeMacKey.modifierName).joined(separator: " ")
        UIAccessibility.post(notification: .announcement, argument: names.isEmpty ? "No modifiers picked." : "\(names) picked.")
    }

    private func hint(for option: VibeMacKeyOption) -> String {
        let names = chosen.map(VibeMacKey.modifierName).joined(separator: " ")
        return names.isEmpty ? "Sends \(option.spoken) to the Mac." : "Sends \(names) \(option.spoken) to the Mac."
    }

    private func send(_ option: VibeMacKeyOption) {
        keys.send(key: option.code, modifiers: chosen, keyLabel: option.spoken, useArmed: false)
    }
}
