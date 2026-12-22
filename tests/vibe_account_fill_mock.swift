import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    if ok {
        print("ok   \(what)")
    } else {
        failures += 1
        print("FAIL \(what)")
    }
}

let account = VibeSavedAccount(fullName: "Andrew Example", accountName: "andrew", password: "S3cretPass!42")
let emptyAccount = VibeSavedAccount(fullName: "", accountName: "", password: "")

let formControls: [VibeAccountFocusControl] = [
    VibeAccountFocusControl(role: "text field", label: "Full Name"),
    VibeAccountFocusControl(role: "text field", label: "Account Name"),
    VibeAccountFocusControl(role: "secure text field", label: "Password"),
    VibeAccountFocusControl(role: "secure text field", label: "Verify")
]
let formWithoutConfirm: [VibeAccountFocusControl] = Array(formControls.prefix(3))

func snap(app: String = "Setup Assistant", role: String = "", label: String = "", controls: [VibeAccountFocusControl] = formControls) -> VibeAccountFocusSnapshot {
    VibeAccountFocusSnapshot(app: app, focusedRole: role, focusedLabel: label, controls: controls)
}

func stopLine(_ action: VibeAccountFillAction) -> String? {
    if case .stop(let line) = action { return line }
    return nil
}

func typed(_ action: VibeAccountFillAction) -> (field: VibeAccountField, text: String, line: String, nextStep: Int)? {
    if case .type(let field, let text, let line, let nextStep) = action { return (field, text, line, nextStep) }
    return nil
}

// 1. Missing saved account.
let missing = VibeAccountFillPolicy.action(step: 0, snapshot: snap(role: "text field", label: "Full Name"), account: emptyAccount, macRunning: true)
if case .stop(let line) = missing {
    check(line.contains("No Mac account is saved"), "missing saved account says so in plain words")
    check(line.contains("Settings, Mac account"), "missing saved account points to the Mac account fields")
} else {
    check(false, "missing saved account must not type")
}
let partial = VibeAccountFillPolicy.action(step: 0, snapshot: snap(role: "text field", label: "Full Name"), account: VibeSavedAccount(fullName: "Andrew", accountName: "", password: ""), macRunning: true)
check(stopLine(partial)?.contains("Settings, Mac account") == true, "partial saved account points to the Mac account fields")
check(typed(partial) == nil, "partial saved account must not type")

// 2. Setup Assistant is not the frontmost app.
let wrongApp = VibeAccountFillPolicy.action(step: 0, snapshot: snap(app: "Finder", role: "text field", label: "Full Name"), account: account, macRunning: true)
check(stopLine(wrongApp) == "Setup Assistant is not in front.", "wrong frontmost app says Setup Assistant is not in front")
check(typed(wrongApp) == nil, "wrong frontmost app must not type")

// 3. Field not focused.
let noFocus = VibeAccountFillPolicy.action(step: 0, snapshot: snap(), account: account, macRunning: true)
check(stopLine(noFocus)?.contains("Waiting for the name field") == true, "no focus waits for the name field")
check(typed(noFocus) == nil, "no focus must not type")

let wrongField = VibeAccountFillPolicy.action(step: 0, snapshot: snap(role: "text field", label: "Account Name"), account: account, macRunning: true)
check(stopLine(wrongField)?.contains("Waiting for the name field") == true, "account name focus at step one waits for the name field")
check(typed(wrongField) == nil, "wrong field must not type")

let skipped = VibeAccountFillPolicy.action(step: 0, snapshot: snap(role: "secure text field", label: "Password"), account: account, macRunning: true)
check(stopLine(skipped)?.contains("Waiting for the name field") == true, "password focus does not skip the name field")
check(typed(skipped) == nil, "password field with focus at step one must not type")

let backAtName = VibeAccountFillPolicy.action(step: 1, snapshot: snap(role: "text field", label: "Full Name"), account: account, macRunning: true)
check(stopLine(backAtName)?.contains("Waiting for the account name field") == true, "step two waits for the account name field")

// 4. Never type the password into a plain field.
let plainPassword = VibeAccountFillPolicy.action(step: 2, snapshot: snap(role: "text field", label: "Password"), account: account, macRunning: true)
check(stopLine(plainPassword)?.contains("Waiting for the password field") == true, "plain Password field waits for the secure password field")
check(typed(plainPassword) == nil, "password is never typed into a plain text field")

let hintField = VibeAccountFillPolicy.action(step: 2, snapshot: snap(role: "text field", label: "Password Hint"), account: account, macRunning: true)
check(typed(hintField) == nil, "password hint field is not the password field")
check(stopLine(hintField)?.contains("Waiting for the password field") == true, "password hint waits for the password field")

let confirmFocusedTooSoon = VibeAccountFillPolicy.action(step: 2, snapshot: snap(role: "secure text field", label: "Verify"), account: account, macRunning: true)
check(stopLine(confirmFocusedTooSoon)?.contains("Waiting for the password field") == true, "verify field waits for the password field first")
check(typed(confirmFocusedTooSoon) == nil, "verify field is not typed before the password field")

// 5. Full success with a confirm password field.
let focuses: [(role: String, label: String)] = [
    ("text field", "Full Name"),
    ("text field", "Account Name"),
    ("secure text field", "Password"),
    ("secure text field", "Verify")
]
var step = 0
var lines: [String] = []
var texts: [String] = []
var fields: [VibeAccountField] = []
for focus in focuses {
    let action = VibeAccountFillPolicy.action(step: step, snapshot: snap(role: focus.role, label: focus.label), account: account, macRunning: true)
    guard let t = typed(action) else {
        check(false, "full success types \(focus.label)")
        break
    }
    fields.append(t.field)
    texts.append(t.text)
    lines.append(t.line)
    step = t.nextStep
    check(!t.line.contains(account.password), "spoken line for \(focus.label) does not contain the password")
}
check(fields == [.fullName, .accountName, .password, .confirmPassword], "fills name, account name, password and confirm password in order")
check(texts.count == 4 && texts[0] == account.fullName && texts[1] == account.accountName, "name and account name are the saved values")
check(texts.count == 4 && texts[2] == account.password && texts[3] == account.password, "password and confirm password are the saved password")
check(lines.count == 4 && lines[0] == "Name filled. Waiting for the account name field.", "name filled line")
check(lines.count == 4 && lines[1] == "Account name filled. Waiting for the password field.", "account name filled line")
check(lines.count == 4 && lines[2] == "Password filled. Waiting for the confirm password field.", "password filled line")
check(lines.count == 4 && lines[3] == "Confirm password filled. Mac account filled.", "confirm password filled line ends with Mac account filled")
check(step == 0, "progress resets after the form is filled")

// 6. Full success without a confirm password field.
let passwordAction = VibeAccountFillPolicy.action(step: 2, snapshot: snap(role: "secure text field", label: "Password", controls: formWithoutConfirm), account: account, macRunning: true)
if let t = typed(passwordAction) {
    check(t.field == .password, "no confirm field means password is the last field")
    check(t.text == account.password, "no confirm field types the saved password")
    check(t.line == "Password filled. Mac account filled.", "no confirm field ends with Mac account filled")
    check(t.nextStep == 0, "no confirm field resets progress")
    check(!t.line.contains(account.password), "final line does not contain the password")
} else {
    check(false, "no confirm field full success must type")
}

// 7. Other stops keep plain words.
let macOff = VibeAccountFillPolicy.action(step: 0, snapshot: snap(role: "text field", label: "Full Name"), account: account, macRunning: false)
check(stopLine(macOff) == "The Mac is not running.", "Mac not running says so plainly")
let noRead = VibeAccountFillPolicy.action(step: 0, snapshot: nil, account: account, macRunning: true)
check(stopLine(noRead) == "I cannot read the Mac screen now. Nothing typed.", "unreadable screen says so plainly")

// 8. Setup Assistant screen reader fallback (no helper).
let screenForm = VibeAccountFillPolicy.screenSnapshot(kind: "account", fieldLabels: ["Full Name", "Account Name", "Password", "Verify"], step: 0)
check(typed(VibeAccountFillPolicy.action(step: 0, snapshot: screenForm, account: account, macRunning: true))?.field == .fullName, "screen reader fallback types the name field at step one")
let screenAccount = VibeAccountFillPolicy.screenSnapshot(kind: "account", fieldLabels: ["Full Name", "Account Name", "Password", "Verify"], step: 1)
check(typed(VibeAccountFillPolicy.action(step: 1, snapshot: screenAccount, account: account, macRunning: true))?.field == .accountName, "screen reader fallback types the account name at step two")
let screenPassword = VibeAccountFillPolicy.screenSnapshot(kind: "account", fieldLabels: ["Full Name", "Account Name", "Password", "Verify"], step: 2)
check(typed(VibeAccountFillPolicy.action(step: 2, snapshot: screenPassword, account: account, macRunning: true))?.field == .password, "screen reader fallback types the password in the secure field at step three")
let screenConfirm = VibeAccountFillPolicy.screenSnapshot(kind: "account", fieldLabels: ["Full Name", "Account Name", "Password", "Verify"], step: 3)
check(typed(VibeAccountFillPolicy.action(step: 3, snapshot: screenConfirm, account: account, macRunning: true))?.field == .confirmPassword, "screen reader fallback types the confirm password at step four")
let screenNoConfirm = VibeAccountFillPolicy.screenSnapshot(kind: "account", fieldLabels: ["Full Name", "Account Name", "Password"], step: 2)
if let t = typed(VibeAccountFillPolicy.action(step: 2, snapshot: screenNoConfirm, account: account, macRunning: true)) {
    check(t.field == .password && t.line == "Password filled. Mac account filled.", "screen reader fallback without confirm ends after the password")
} else {
    check(false, "screen reader fallback without confirm must type the password")
}
let screenOther = VibeAccountFillPolicy.screenSnapshot(kind: "language", fieldLabels: [], step: 0)
let screenOtherAction = VibeAccountFillPolicy.action(step: 0, snapshot: screenOther, account: account, macRunning: true)
check(stopLine(screenOtherAction) == "The Mac screen does not show the account fields. Nothing typed.", "other setup screen types nothing")
let screenMissing = VibeAccountFillPolicy.screenSnapshot(kind: "account", fieldLabels: ["Full Name", "Password", "Verify"], step: 1)
let screenMissingAction = VibeAccountFillPolicy.action(step: 1, snapshot: screenMissing, account: account, macRunning: true)
check(stopLine(screenMissingAction)?.contains("Waiting for the account name field") == true, "missing account name field waits at step two")
check(typed(screenMissingAction) == nil, "missing account name field must not type")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILURE(S)")
exit(failures == 0 ? 0 : 1)
