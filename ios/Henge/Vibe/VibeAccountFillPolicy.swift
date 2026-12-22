import Foundation

/// Saved Mac account details for Setup Assistant. The password never appears in a status line,
/// a chat message or a log.
struct VibeSavedAccount: Equatable {
    var fullName: String
    var accountName: String
    var password: String

    var isComplete: Bool { !fullName.isEmpty && !accountName.isEmpty && !password.isEmpty }
}

/// One control on the Mac screen, as far as the fill safety check needs it.
struct VibeAccountFocusControl: Equatable {
    var role: String
    var label: String
}

/// What the Mac accessibility tree says right now: the frontmost app, the focused control and
/// the fields on the screen.
struct VibeAccountFocusSnapshot: Equatable {
    var app: String = ""
    var focusedRole: String = ""
    var focusedLabel: String = ""
    var controls: [VibeAccountFocusControl] = []

    /// True when the screen has a confirm (verify) password field.
    var hasConfirmPasswordField: Bool {
        controls.contains { control in
            let key = VibeAccountFillPolicy.clean(control.label)
            return control.role.lowercased() == "secure text field" && VibeAccountFillPolicy.isConfirmLabel(key)
        }
    }
}

/// The fields of the Setup Assistant Mac account form, in the order they are filled.
enum VibeAccountField: Int, CaseIterable, Equatable {
    case fullName
    case accountName
    case password
    case confirmPassword

    /// Plain words for the field when the app waits for its focus.
    var waitPhrase: String {
        switch self {
        case .fullName: return "name field"
        case .accountName: return "account name field"
        case .password: return "password field"
        case .confirmPassword: return "confirm password field"
        }
    }

    /// Short spoken line after the field is filled.
    var filledLine: String {
        switch self {
        case .fullName: return "Name filled"
        case .accountName: return "Account name filled"
        case .password: return "Password filled"
        case .confirmPassword: return "Confirm password filled"
        }
    }

    /// Full spoken line after this field is filled, with the next field to focus or the done line.
    /// Each line is a full literal so the IPA string check can find it in the built app.
    func lineFilled(next: VibeAccountField?) -> String {
        switch (self, next) {
        case (.fullName, .accountName): return "Name filled. Waiting for the account name field."
        case (.accountName, .password): return "Account name filled. Waiting for the password field."
        case (.password, .confirmPassword): return "Password filled. Waiting for the confirm password field."
        case (.password, nil): return "Password filled. Mac account filled."
        case (.confirmPassword, nil): return "Confirm password filled. Mac account filled."
        default: return filledLine
        }
    }

    /// True for the two fields that hold the password. They take text only from a secure field.
    var isSecure: Bool { self == .password || self == .confirmPassword }
}

/// What one press of the Settings button should do right now.
enum VibeAccountFillAction: Equatable {
    /// Say this line and type nothing.
    case stop(String)
    /// Type `text` into `field`, say `line`, then remember `nextStep`.
    case type(field: VibeAccountField, text: String, line: String, nextStep: Int)
}

/// Safety checks for the in-app Mac account fill. The app types only when Setup Assistant is the
/// frontmost app and the field that has focus is the next field in order. It never types the
/// password into a plain field. No agent, chat message or model is involved.
enum VibeAccountFillPolicy {
    static let notFrontmostLine = "Setup Assistant is not in front."
    static let noAccountLine = "No Mac account is saved. Open Settings, Mac account, and save your full name, account name and password first."
    static let incompleteAccountLine = "The saved Mac account is not complete. Open Settings, Mac account, and save your full name, account name and password first."
    static let macNotRunningLine = "The Mac is not running."
    static let cannotReadLine = "I cannot read the Mac screen now. Nothing typed."
    static let noFieldsLine = "The Mac screen does not show the account fields. Nothing typed."
    static let completeLine = "Mac account filled."

    /// Lowercased label with punctuation removed, the same cleaning the 2.2.0 focus check uses.
    static func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -"))
        let scalars = trimmed.unicodeScalars.map { allowed.contains($0) ? Character(String($0)) : " " }
        return String(scalars).split(separator: " ").joined(separator: " ")
    }

    /// True only when the Mac's frontmost app is Setup Assistant.
    static func isSetupAssistant(_ app: String) -> Bool {
        let key = clean(app)
        return key == "setup assistant" || key == "setupassistant"
    }

    /// True for a confirm (verify) password field label.
    static func isConfirmLabel(_ key: String) -> Bool {
        key.contains("verify") || key.contains("confirm") || key.contains("re enter") || key.contains("again")
    }

    /// The account field a focused control belongs to, or nil when it is not one of the account
    /// fields. A password matches only when the control is a secure text field.
    static func field(role: String, label: String) -> VibeAccountField? {
        let r = role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let k = clean(label)
        if r == "secure text field" {
            if isConfirmLabel(k) { return .confirmPassword }
            if k.contains("password") { return .password }
            return nil
        }
        if r == "text field" {
            if k.contains("password") || k.contains("secure") || k.contains("hint") { return nil }
            if k.contains("account name") || k.contains("username") || k.contains("user name") || k.contains("short name") { return .accountName }
            if k.contains("full name") || k == "name" || k.contains("name") { return .fullName }
        }
        return nil
    }

    /// The fields to fill in order. The confirm password field is included only when the screen
    /// has one.
    static func sequence(confirmExists: Bool) -> [VibeAccountField] {
        var fields: [VibeAccountField] = [.fullName, .accountName, .password]
        if confirmExists { fields.append(.confirmPassword) }
        return fields
    }

    /// Plain words when no full Mac account is saved, or nil when it is ready.
    static func accountProblem(_ account: VibeSavedAccount) -> String? {
        guard !account.isComplete else { return nil }
        if account.fullName.isEmpty && account.accountName.isEmpty && account.password.isEmpty {
            return noAccountLine
        }
        return incompleteAccountLine
    }

    /// Short spoken line when the app waits for a field to get focus. Nothing is typed.
    static func waitingLine(_ field: VibeAccountField) -> String {
        switch field {
        case .fullName: return "Waiting for the name field. Nothing typed."
        case .accountName: return "Waiting for the account name field. Nothing typed."
        case .password: return "Waiting for the password field. Nothing typed."
        case .confirmPassword: return "Waiting for the confirm password field. Nothing typed."
        }
    }

    /// Builds a focus snapshot from the Setup Assistant screen reader (no Mac helper). The
    /// reader gives the field labels, not the focus. So a field counts as focused only when
    /// the account screen shows its label and it is the field for the current step. Any
    /// other screen or no readable field gives a snapshot that types nothing.
    static func screenSnapshot(kind: String, fieldLabels: [String], step: Int) -> VibeAccountFocusSnapshot {
        guard kind == "account" else { return VibeAccountFocusSnapshot(app: "Setup Assistant") }
        var controls: [VibeAccountFocusControl] = []
        for label in fieldLabels {
            let key = clean(label)
            if isConfirmLabel(key) || key.contains("password") {
                controls.append(VibeAccountFocusControl(role: "secure text field", label: label))
            } else {
                controls.append(VibeAccountFocusControl(role: "text field", label: label))
            }
        }
        var snapshot = VibeAccountFocusSnapshot(app: "Setup Assistant", controls: controls)
        let fields = sequence(confirmExists: snapshot.hasConfirmPasswordField)
        let index = (step >= 0 && step < fields.count) ? step : 0
        let expected = fields[index]
        if let match = controls.first(where: { field(role: $0.role, label: $0.label) == expected }) {
            snapshot.focusedRole = match.role
            snapshot.focusedLabel = match.label
        }
        return snapshot
    }

    /// Decides what one press does. Nothing is typed unless Setup Assistant is in front and the
    /// focused control is the next account field with the right role (plain or secure).
    static func action(step: Int, snapshot: VibeAccountFocusSnapshot?, account: VibeSavedAccount, macRunning: Bool) -> VibeAccountFillAction {
        if let problem = accountProblem(account) { return .stop(problem) }
        guard macRunning else { return .stop(macNotRunningLine) }
        guard let snapshot else { return .stop(cannotReadLine) }
        guard isSetupAssistant(snapshot.app) else { return .stop(notFrontmostLine) }
        if snapshot.focusedRole.isEmpty && snapshot.controls.isEmpty { return .stop(noFieldsLine) }
        let fields = sequence(confirmExists: snapshot.hasConfirmPasswordField)
        let index = (step >= 0 && step < fields.count) ? step : 0
        let expected = fields[index]
        let focused = field(role: snapshot.focusedRole, label: snapshot.focusedLabel)
        guard focused == expected else { return .stop(waitingLine(expected)) }
        // Check the role again: the password goes only into a secure text field.
        let role = snapshot.focusedRole.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if expected.isSecure {
            guard role == "secure text field" else { return .stop(waitingLine(expected)) }
        } else {
            guard role == "text field" else { return .stop(waitingLine(expected)) }
        }
        let text: String
        switch expected {
        case .fullName: text = account.fullName
        case .accountName: text = account.accountName
        case .password, .confirmPassword: text = account.password
        }
        let next = index + 1
        if next >= fields.count {
            return .type(field: expected, text: text, line: expected.lineFilled(next: nil), nextStep: 0)
        }
        return .type(field: expected, text: text, line: expected.lineFilled(next: fields[next]), nextStep: next)
    }
}
