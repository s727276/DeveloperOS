import Foundation
import CoreGraphics

// Minimal stubs so VibeScreen.swift can be compiled alone on a Mac for a mock run of
// find, scroll, type, saved-secret and idle (no automatic action) behaviour.
enum VibeSetup {
    enum Kind: String {
        case hello, language, country, network, transfer, appleAccount, terms, account
        case privacy, location, timezone, siri, screenTime, analytics, appearance, ready, unknown
    }
    struct Item: Identifiable, Equatable {
        let id: String
        let label: String
        let role: String
        let point: CGPoint
        let actionable: Bool
        let isBack: Bool
        let isPrimary: Bool
    }
    struct Screen: Equatable {
        let kind: Kind
        let items: [Item]
        let fields: [Item]
        let readingOrder: [Item]
    }
}

func check(_ name: String, _ ok: Bool) {
    if !ok {
        print("FAIL: \(name)")
        exit(1)
    }
    print("ok: \(name)")
}

func item(_ id: String, _ label: String, _ role: String, x: CGFloat = 100, y: CGFloat = 100, actionable: Bool = true, back: Bool = false, primary: Bool = false) -> MacScreenItem {
    MacScreenItem(id: id, label: label, role: role, value: "", selected: false, checked: nil,
                  point: CGPoint(x: x, y: y), actionable: actionable, isBack: back, isPrimary: primary)
}

// Setup Assistant account screen mock with two "Continue" buttons to test ambiguity.
let view = MacScreenReading(source: .vision, kind: .account, appName: "",
                            lines: [item("t1", "Create a Computer Account", "text", actionable: false)],
                            options: [item("full", "Full Name", "text field", y: 100),
                                      item("acct", "Account Name", "text field", y: 160),
                                      item("pwd", "Password", "secure text field", y: 220),
                                      item("verify", "Verify", "secure text field", y: 280),
                                      item("back", "Back", "button", back: true),
                                      item("c1", "Continue", "button", x: 700, y: 500, primary: true),
                                      item("c2", "Continue", "button", x: 700, y: 560)])

// 1. Find controls by written text; never guess when there are several matches.
check("find full name control", VibeScreen.find("full name", in: view).map(\.id) == ["full"])
check("find language role filter works for buttons", VibeScreen.find("buttons", in: view).allSatisfy { $0.role.contains("button") })
check("find text fields includes plain and secure", Set(VibeScreen.find("text fields", in: view).map(\.id)) == ["full", "acct", "pwd", "verify"])
check("one match is unique", VibeScreen.resolve("select Account Name", in: view) == .item(view.options[1]))
let many = VibeScreen.resolve("select name", in: view)
if case .many(let list) = many { check("two name fields ask which one", list.count == 2) } else { check("two name fields ask which one", false) }
if case .many(let list) = VibeScreen.resolve("select Continue", in: view) { check("two Continue buttons ask which one", list.count == 2) } else { check("two Continue buttons ask which one", false) }
if case .many(let list) = VibeScreen.resolve("continue", in: view) { check("bare continue with two Continue buttons asks which one", list.count == 2) } else { check("bare continue with two Continue buttons asks which one", false) }
check("matching never guesses on prefix clash", { if case .many = VibeScreen.resolve("click Cont", in: view) { return true }; return false }())
check("missing control gives no match", VibeScreen.resolve("click Install", in: view) == .none)
check("find returns empty for missing control", VibeScreen.find("Install", in: view).isEmpty)
let manyLine = VibeScreen.manyLine([view.options[5], view.options[6]], query: "continue", in: view)
check("ambiguity list is numbered and asks", manyLine.contains("5, Continue") && manyLine.contains("6, Continue") && manyLine.contains("Which one"))
check("unique find line names the control", VibeScreen.listLine([view.options[0]], in: view) == "1, Full Name, text field")
check("find with no words lists all controls", VibeScreen.find(nil, in: view).count == 6)

// 2. Scroll commands: up/down, little/lot, page and ends.
check("scroll down a little", VibeScreen.request("scroll down a little") == .scroll(.downSmall))
check("scroll down a lot", VibeScreen.request("scroll down a lot") == .scroll(.downBig))
check("scroll down", VibeScreen.request("scroll down") == .scroll(.downSmall))
check("scroll up", VibeScreen.request("scroll up") == .scroll(.upSmall))
check("scroll up a lot", VibeScreen.request("scroll up a lot") == .scroll(.upBig))
check("page down", VibeScreen.request("page down") == .scroll(.downBig))
check("scroll to top", VibeScreen.request("scroll to top") == .scroll(.upBig))
check("scroll to the end", VibeScreen.request("scroll to the bottom") == .scroll(.downBig))
check("scroll deltas have right sign", VibeScrollMove.downSmall.dy < 0 && VibeScrollMove.upBig.dy > 0 && abs(VibeScrollMove.downBig.dy) > abs(VibeScrollMove.downSmall.dy))
check("scroll does not resolve to a click", VibeScreen.resolve("scroll down", in: view) == .none)

// 3. Type normal text, and saved secrets only from the keychain path.
check("type normal text", VibeScreen.request("type hello") == .type("hello", field: nil))
check("type text in a named field", VibeScreen.request("type hello world in the name field") == .type("hello world", field: "name field"))
check("type password uses keychain command", VibeScreen.request("type password") == .saved(.password))
check("spoken password value is never typed as text", VibeScreen.request("type secret123 in the password field") == .saved(.password))
check("type my password", VibeScreen.request("type my password") == .saved(.password))
check("type apple id uses keychain command", VibeScreen.request("type apple id") == .saved(.appleID))
check("type apple id password uses keychain command", VibeScreen.request("type apple id password") == .saved(.applePassword))
check("fill account uses keychain command", VibeScreen.request("fill account") == .fillAccount)
check("type/fill/saved commands do not resolve to a click", VibeScreen.resolve("type hello", in: view) == .none && VibeScreen.resolve("fill account", in: view) == .none && VibeScreen.resolve("type password", in: view) == .none)

// 4. Setup Assistant words stay: find, pick, scroll, select.
check("find language parse", VibeScreen.request("find language") == .find("language"))
check("find the close button parse", VibeScreen.request("find the close button") == .find("close"))
check("pick English still works", VibeScreen.request("pick English") == .click("english"))
check("select United States still works", VibeScreen.request("select United States") == .click("united states"))
let langView = MacScreenReading(source: .vision, kind: .language, appName: "",
                                lines: [item("t", "Choose Your Language", "text", actionable: false)],
                                options: [item("en", "English", "button"), item("fr", "Français", "button"), item("next", "Continue", "button", primary: true)])
check("pick English matches one", VibeScreen.resolve("pick English", in: langView) == .item(langView.options[0]))
check("continue with one Continue still clicks it", VibeScreen.resolve("continue", in: langView) == .item(langView.options[2]))
check("find language falls back to controls on language screen", VibeScreen.find("language", in: langView).count == 3)

// 5. AX tree answer with focus, secure field and close button.
let axJSON: [String: Any] = [
    "ok": true, "app": "Safari", "width": 1000, "height": 800,
    "focusedRole": "secure text field", "focusedLabel": "Password",
    "elements": [
        ["label": "Close", "role": "close button", "x": 10, "y": 10, "w": 20, "h": 20],
        ["label": "Password", "role": "secure text field", "x": 100, "y": 200, "w": 160, "h": 30, "focused": true],
        ["label": "Search", "role": "text field", "x": 100, "y": 60, "w": 200, "h": 30]
    ]
]
let ax = VibeScreen.parseAX(axJSON, displayWidth: 1000, displayHeight: 800)
check("AX answer parses", ax.view != nil)
check("AX focus role and label are kept", ax.view?.focusedRole == "secure text field" && ax.view?.focusedLabel == "Password")
check("AX focused item is marked", ax.view?.lines.first(where: { $0.focused })?.label == "Password")
let axView = ax.view!
check("find close button by role", VibeScreen.find("close button", in: axView).map(\.label) == ["Close"])
check("find secure field by role", VibeScreen.find("password field", in: axView).map(\.label) == ["Password"])
check("find text fields includes secure", VibeScreen.find("text fields", in: axView).count == 2)
check("close button role is not mistaken for text", VibeScreen.find("close", in: axView).map(\.role) == ["close button"])

print("All mock checks passed.")
