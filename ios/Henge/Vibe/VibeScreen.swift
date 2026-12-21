import Foundation
import CoreGraphics

/// One thing on the Mac screen that the chat can talk about. Built either from the Vision text
/// reader (before login, Setup Assistant) or from the Mac accessibility tree through the agent
/// (after login).
struct MacScreenItem: Identifiable, Equatable {
    let id: String
    let label: String
    let role: String
    let value: String
    let selected: Bool
    let checked: Bool?
    /// Center of the item on the Mac screen, in guest display pixels.
    let point: CGPoint
    let actionable: Bool
    let isBack: Bool
    let isPrimary: Bool
    var focused: Bool = false

    /// Short label with state, for example "United States, selected" or "Install, button".
    var spokenLabel: String {
        var parts: [String] = [label]
        if checked == true { parts.append("checked") }
        else if selected { parts.append("selected") }
        if !value.isEmpty, value != label, role != "text", role != "check box" {
            parts.append(value)
        }
        return parts.joined(separator: ", ")
    }

    /// Lowercased label with punctuation removed, used to match what Andrew types.
    var key: String { MacScreenReading.clean(label) }
}

/// What the Mac shows right now, as short text for the chat.
struct MacScreenReading: Equatable {
    enum Source: Equatable { case vision, ax }

    let source: Source
    let kind: VibeSetup.Kind
    let appName: String
    /// Every readable element in reading order, top to bottom and left to right.
    let lines: [MacScreenItem]
    /// Items Andrew can pick, in numbered order. Back is in this list, but not numbered.
    let options: [MacScreenItem]
    /// What has keyboard focus right now (from the Mac accessibility tree, after login).
    var focusedRole: String = ""
    var focusedLabel: String = ""

    var numbered: [MacScreenItem] { options.filter { !$0.isBack } }
    var back: MacScreenItem? { options.first { $0.isBack } }
    var primary: MacScreenItem? { options.first { $0.isPrimary } }

    /// Where the Mac is, as a short phrase: "country screen", "Safari screen", "desktop".
    var place: String {
        if source == .ax {
            return appName.isEmpty ? "Mac screen" : "\(appName) screen"
        }
        switch kind {
        case .hello: return "welcome screen"
        case .language: return "language screen"
        case .country: return "country screen"
        case .network: return "network screen"
        case .transfer: return "transfer screen"
        case .appleAccount: return "Apple Account screen"
        case .terms: return "terms screen"
        case .account: return "computer account screen"
        case .privacy: return "privacy screen"
        case .location: return "location services screen"
        case .timezone: return "time zone screen"
        case .siri: return "Siri screen"
        case .screenTime: return "Screen Time screen"
        case .analytics: return "analytics screen"
        case .appearance: return "appearance screen"
        case .ready: return "last setup screen"
        case .unknown: return "setup screen"
        }
    }

    var intro: String { "The Mac is on the \(place)." }

    /// One short line with numbered options, posted in the chat.
    var shortLine: String {
        let picks = Array(numbered.prefix(12))
        if picks.isEmpty {
            let text = lines.filter { !$0.actionable && !$0.label.isEmpty }.prefix(3).map { $0.label }
            if text.isEmpty { return "\(intro) There are no options I can read." }
            return "\(intro) I can read: \(text.joined(separator: ", ")). There is no button I can pick."
        }
        return "\(intro) Options: \(numberedLine(picks)). Say a number or a word to pick one."
    }

    /// Longer line for "what else is on screen": what is written plus the options.
    var fullLine: String {
        var parts = [intro]
        let texts = lines.filter { !$0.actionable && !$0.key.isEmpty && $0.key != MacScreenReading.clean(place) }.map { $0.label }
        if !texts.isEmpty {
            parts.append("It shows: \(Array(texts.prefix(14)).joined(separator: ", ")).")
        }
        let picks = Array(numbered.prefix(14))
        if !picks.isEmpty {
            parts.append("Options: \(numberedLine(picks)). Say a number or a word to pick one.")
        } else if let main = options.first(where: { $0.actionable }) {
            parts.append("The main thing I can pick is \(main.spokenLabel). Say its name to pick it.")
        } else {
            parts.append("There are no options I can read.")
        }
        return parts.joined(separator: " ")
    }

    func numberedLine(_ picks: [MacScreenItem]) -> String {
        picks.enumerated().map { "\($0.offset + 1), \($0.element.spokenLabel)" }.joined(separator: ". ")
    }

    static func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -"))
        let scalars = trimmed.unicodeScalars.map { allowed.contains($0) ? Character(String($0)) : " " }
        return String(scalars).split(separator: " ").joined(separator: " ")
    }
}

/// What Andrew's message asks the app to do with the Mac screen.
enum MacScreenRequest: Equatable {
    case ask
    case number(Int)
    case back
    case next
    /// "click Agree", "tap Back", "choose 2" and other messages with a verb.
    case click(String)
    /// A bare word or phrase, for example "United States" or "2".
    case phrase(String)
    /// "find language", "where is the close button", "find buttons".
    case find(String?)
    /// Scroll the Mac screen up or down, a little or a lot.
    case scroll(VibeScrollMove)
    /// "type hello in the name field" (text is normal text, never a saved secret).
    case type(String, field: String?)
    /// Fill a password field from the app keychain only.
    case saved(VibeSavedField)
    /// Fill the Mac account form in Setup Assistant from the app keychain.
    case fillAccount
    case unknown
}

enum VibeScrollMove: Equatable {
    case upSmall, upBig, downSmall, downBig

    /// Mac wheel delta: positive scrolls up, negative scrolls down.
    var dy: Int32 {
        switch self {
        case .upSmall: return 3
        case .upBig: return 15
        case .downSmall: return -3
        case .downBig: return -15
        }
    }

    var spoken: String {
        switch self {
        case .upSmall: return "up a little"
        case .upBig: return "up a lot"
        case .downSmall: return "down a little"
        case .downBig: return "down a lot"
        }
    }
}

enum VibeSavedField: Equatable {
    case password
    case appleID
    case applePassword
}

enum MacScreenMatch: Equatable {
    case item(MacScreenItem)
    case many([MacScreenItem])
    case pressReturn
    case ask
    case none
}

/// Reads the Mac accessibility tree answer, builds screen views from either source, and matches
/// Andrew's plain words to one option. Nothing here uses a key, a model or the network.
enum VibeScreen {
    struct AXAnswer {
        let view: MacScreenReading?
        /// nil when the tree was read. "not_trusted" when macOS has not allowed Accessibility for
        /// the helper. Other short codes: "no_window", "unknown".
        let error: String?
        let appName: String
    }

    // MARK: Building the view

    static func fromVision(_ screen: VibeSetup.Screen) -> MacScreenReading {
        func make(_ item: VibeSetup.Item, actionable: Bool, isBack: Bool, isPrimary: Bool) -> MacScreenItem {
            MacScreenItem(id: "vision-\(item.id)",
                          label: item.label,
                          role: item.role,
                          value: "",
                          selected: false,
                          checked: nil,
                          point: item.point,
                          actionable: actionable,
                          isBack: isBack,
                          isPrimary: isPrimary)
        }
        let lines = screen.readingOrder.map { make($0, actionable: $0.actionable, isBack: $0.isBack, isPrimary: $0.isPrimary) }
        let fields = screen.fields.map { make($0, actionable: true, isBack: false, isPrimary: false) }
        let options = screen.items.map { make($0, actionable: true, isBack: $0.isBack, isPrimary: $0.isPrimary) } + fields
        return MacScreenReading(source: .vision, kind: screen.kind, appName: "", lines: lines, options: options)
    }

    /// Reads the JSON the guest agent sends for an `ax` job. Positions are screen points and are
    /// scaled to guest display pixels so a click lands on the element's own place.
    static func parseAX(_ json: [String: Any], displayWidth: Int, displayHeight: Int) -> AXAnswer {
        guard (json["ok"] as? Bool) == true else {
            let app = (json["app"] as? String) ?? ""
            return AXAnswer(view: nil, error: (json["error"] as? String) ?? "unknown", appName: app)
        }
        let frameWidth = max(1, (json["width"] as? Double) ?? Double(displayWidth))
        let frameHeight = max(1, (json["height"] as? Double) ?? Double(displayHeight))
        let scaleX = CGFloat(displayWidth) / CGFloat(frameWidth)
        let scaleY = CGFloat(displayHeight) / CGFloat(frameHeight)
        let raw = (json["elements"] as? [[String: Any]]) ?? []
        var lines: [MacScreenItem] = []
        var options: [MacScreenItem] = []
        for (index, item) in raw.enumerated() {
            guard let label = (item["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { continue }
            let role = (item["role"] as? String) ?? ""
            let x = (item["x"] as? Double) ?? 0
            let y = (item["y"] as? Double) ?? 0
            let w = (item["w"] as? Double) ?? 0
            let h = (item["h"] as? Double) ?? 0
            let point = CGPoint(x: (CGFloat(x) + CGFloat(w) / 2) * scaleX,
                                y: (CGFloat(y) + CGFloat(h) / 2) * scaleY)
            guard point.x >= 0, point.y >= 0, point.x < CGFloat(displayWidth), point.y < CGFloat(displayHeight) else { continue }
            let actionable: Bool
            switch role {
            case "text", "heading", "image":
                actionable = false
            default:
                actionable = true
            }
            let key = MacScreenReading.clean(label)
            let isBack = actionable && (key == "back" || key == "go back" || key == "previous")
            let primaryKeys: Set<String> = ["continue", "next", "agree", "done", "ok", "get started",
                                            "install", "allow", "finish", "start using mac", "start using your mac"]
            let isPrimary = actionable && primaryKeys.contains(key)
            let selected = (item["selected"] as? Bool) ?? false
            let checked = item["checked"] as? Bool
            let value = (item["value"] as? String) ?? ""
            let element = MacScreenItem(id: "ax-\(index)-\(role)-\(label)",
                                        label: label,
                                        role: role,
                                        value: value,
                                        selected: selected,
                                        checked: checked,
                                        point: point,
                                        actionable: actionable,
                                        isBack: isBack,
                                        isPrimary: isPrimary,
                                        focused: (item["focused"] as? Bool) ?? false)
            lines.append(element)
            if actionable { options.append(element) }
        }
        // Keep the numbered list short enough to speak comfortably.
        let view = MacScreenReading(source: .ax,
                                 kind: .unknown,
                                 appName: (json["app"] as? String) ?? "",
                                 lines: Array(lines.prefix(60)),
                                 options: Array(options.prefix(20)),
                                 focusedRole: (json["focusedRole"] as? String) ?? "",
                                 focusedLabel: (json["focusedLabel"] as? String) ?? "")
        return AXAnswer(view: view, error: nil, appName: view.appName)
    }

    // MARK: Reading Andrew's words

    private static let askPhrases: [String] = [
        "what else is on the screen", "what else is on screen", "what else", "what is on the screen",
        "what is on screen", "whats on the screen", "whats on screen", "what is showing",
        "whats showing", "what is on the mac", "whats on the mac", "what is on the mac screen",
        "what do you see", "what can you see", "read the screen", "read the mac screen",
        "read the mac", "read mac screen", "read it again", "read again", "read the screen again",
        "say the options", "what are the options", "what are my options", "what can i choose",
        "what can i pick", "list the options", "tell me what is on the screen", "tell me what is on screen",
        "screen again", "what else is there", "whats on the screen now"
    ]

    private static let numberWords: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
        "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "first": 1, "second": 2, "third": 3,
        "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10
    ]

    private static let backPhrases: Set<String> = [
        "back", "go back", "previous", "previous screen", "back button", "click back", "tap back",
        "press back", "go to the previous screen", "go back one", "back one", "back please"
    ]

    private static let nextPhrases: Set<String> = [
        "next", "next button", "click next", "tap next", "press next", "continue", "continue button",
        "click continue", "tap continue", "press continue", "go on", "move on", "move forward",
        "next please", "continue please", "go to the next screen", "next screen"
    ]

    private static let verbs: [String] = [
        "click on the ", "click on ", "click the ", "click ", "tap on the ", "tap on ", "tap the ", "tap ",
        "press the ", "press ", "choose the ", "choose ", "pick the ", "pick ", "select the ", "select ",
        "hit the ", "hit ", "touch ", "open the ", "open ", "activate ", "go to "
    ]

    private static let tails: [String] = [" button", " option", " choice", " please", " now", " for me", " on the mac", " in the mac"]

    private static func normalize(_ raw: String) -> String {
        MacScreenReading.clean(raw)
    }

    private static func stripTail(_ text: String) -> String {
        var t = text
        var changed = true
        while changed {
            changed = false
            for tail in tails where t.hasSuffix(tail) {
                t = String(t.dropLast(tail.count)).trimmingCharacters(in: .whitespaces)
                changed = true
            }
        }
        return t
    }

    /// Finds controls on any screen, scrolls, and types into a checked field. These commands are
    /// separate from picking an option so they work on every Mac screen, not only Setup Assistant.
    private static func controlCommand(_ n: String) -> MacScreenRequest? {
        let tokens = n.split(separator: " ").map(String.init)
        // Scroll up or down, a little or a lot.
        if n == "scroll" || n == "page" { return .scroll(.downSmall) }
        if tokens.contains("scroll") || n == "page down" || n == "page up" || n == "page down a lot" || n == "page up a lot" {
            if tokens.contains("top") || tokens.contains("beginning") || tokens.contains("start") { return .scroll(.upBig) }
            if tokens.contains("bottom") || tokens.contains("end") { return .scroll(.downBig) }
            let down = tokens.contains("down") || tokens.contains("downward") || tokens.contains("below")
            let up = tokens.contains("up") || tokens.contains("upward") || tokens.contains("above")
            if !down && !up { return .scroll(.downSmall) }
            let big = tokens.contains("lot") || tokens.contains("much") || tokens.contains("page") || tokens.contains("far") || tokens.contains("more") || tokens.contains("many") || tokens.contains("big") || n.contains("a lot")
            return .scroll(down ? (big ? .downBig : .downSmall) : (big ? .upBig : .upSmall))
        }
        // Fill the whole Setup Assistant account form from the keychain.
        let fillAccountPhrases: Set<String> = ["fill account", "fill the account", "fill account form", "fill the account form", "fill setup account", "fill the setup account", "fill in the account", "fill computer account", "fill the computer account", "fill mac account", "fill the mac account"]
        if fillAccountPhrases.contains(n) { return .fillAccount }
        // Saved secrets only: never type a spoken password value.
        let passwordPhrases: Set<String> = ["type password", "enter password", "write password", "type the password", "enter the password", "type my password", "enter my password", "fill password", "fill the password", "fill in password", "fill in the password", "type saved password", "enter saved password", "type the saved password", "enter the saved password"]
        if passwordPhrases.contains(n) { return .saved(.password) }
        let applePasswordPhrases: Set<String> = ["type apple password", "enter apple password", "type apple id password", "enter apple id password", "type the apple id password", "enter the apple id password", "type my apple id password", "enter my apple id password"]
        if applePasswordPhrases.contains(n) { return .saved(.applePassword) }
        let appleIDPhrases: Set<String> = ["type apple id", "enter apple id", "type the apple id", "enter the apple id", "type my apple id", "enter my apple id", "fill apple id", "fill the apple id", "fill in apple id", "fill in the apple id", "type apple account", "enter apple account"]
        if appleIDPhrases.contains(n) { return .saved(.appleID) }
        // Find controls by their written text. Never guesses.
        let findPrefixes = ["find the ", "find a ", "find an ", "find ", "look for the ", "look for ", "where is the ", "where is ", "where's the ", "where's ", "search for the ", "search for ", "show me the ", "show me "]
        if n == "find" || n == "find it" || n == "where is it" { return .find(nil) }
        for prefix in findPrefixes where n.hasPrefix(prefix) {
            var rest = String(n.dropFirst(prefix.count))
            for tail in [" on the mac screen", " on the mac", " on the screen", " on screen", " in the mac", " on this screen"] where rest.hasSuffix(tail) {
                rest = String(rest.dropLast(tail.count))
            }
            rest = rest.trimmingCharacters(in: .whitespaces)
            if rest == "it" || rest == "them" { return .find(nil) }
            return .find(rest.isEmpty ? nil : rest)
        }
        // Type normal text, optionally into a named field: "type hello in the name field".
        let typePrefixes = ["type ", "enter ", "write ", "input ", "put "]
        for prefix in typePrefixes where n.hasPrefix(prefix) {
            let rest = String(n.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty { continue }
            if rest.contains("password") && !rest.contains(" in ") && !rest.contains(" into ") {
                // "type my password" and similar: only the saved keychain value is allowed.
                return .saved(.password)
            }
            var text = rest
            var field: String? = nil
            for sep in [" into the ", " into ", " in the ", " in ", " on the "] {
                if let range = text.range(of: sep, options: .backwards), range.lowerBound != text.startIndex {
                    let left = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let right = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !left.isEmpty && !right.isEmpty { text = left; field = right; break }
                }
            }
            if text.isEmpty { continue }
            if let field, field.contains("password") || field.contains("secure") { return .saved(.password) }
            if field == nil && text == "my password" { return .saved(.password) }
            return .type(text, field: field)
        }
        return nil
    }

    static func request(_ raw: String) -> MacScreenRequest {
        let n = stripTail(normalize(raw))
        guard !n.isEmpty else { return .unknown }
        if askPhrases.contains(n) { return .ask }
        if let command = controlCommand(n) { return command }
        if askPhrases.contains(where: { n.hasPrefix($0 + " ") || n.hasSuffix(" " + $0) }) { return .ask }
        // Number words: "two", "number two", "option two".
        let tokens = n.split(separator: " ").map(String.init)
        if let first = tokens.first, let number = Int(first), number >= 1, number <= 30 { return .number(number) }
        if tokens.count >= 2, ["number", "option", "choice", "pick", "choose", "select", "tap", "click", "press"].contains(tokens[0]),
           let number = Int(tokens[1]), number >= 1, number <= 30 {
            return .number(number)
        }
        if tokens.count >= 2,
           ["number", "option", "choice", "pick", "choose", "select", "tap", "click", "press"].contains(tokens[0]),
           let word = tokens.last, let number = numberWords[word], number <= 12 {
            return .number(number)
        }
        if tokens.count == 1, let number = numberWords[tokens[0]] {
            // "first" or "one" alone picks that option; other single words are matched as labels.
            return .number(number)
        }
        if backPhrases.contains(n) || n.hasPrefix("go back") { return .back }
        if nextPhrases.contains(n) { return .next }
        for verb in verbs where n.hasPrefix(verb) {
            let rest = stripTail(String(n.dropFirst(verb.count)))
            guard !rest.isEmpty else { continue }
            if ["back", "previous"].contains(rest) { return .back }
            // "click next" and "click continue" go through matching so two Continue buttons ask.
            return .click(rest)
        }
        return .phrase(n)
    }

    /// True when the message starts with a verb like "click" or "tap".
    static func hasVerb(_ raw: String) -> Bool {
        if case .click = request(raw) { return true }
        return false
    }

    private static let synonyms: [String: [String]] = [
        "done": ["done", "continue", "next", "ok", "finish", "get started"],
        "finish": ["finish", "done", "continue", "next"],
        "ok": ["ok", "continue", "done", "allow"],
        "okay": ["ok", "continue", "done", "allow"],
        "yes": ["continue", "agree", "allow", "turn on", "ok", "done"],
        "yeah": ["yes", "continue", "agree", "allow", "ok"],
        "yep": ["yes", "continue", "agree", "allow", "ok"],
        "no": ["not now", "disagree", "skip", "don't sign in", "do not sign in", "set up later", "don't allow"],
        "nope": ["not now", "disagree", "skip", "don't sign in", "do not sign in", "set up later"],
        "skip": ["skip", "not now", "set up later", "don't sign in", "do not sign in", "continue without signing in", "other network", "join other network", "don't show"],
        "later": ["set up later", "not now", "skip"],
        "accept": ["agree", "accept"],
        "allow": ["allow", "ok", "continue"],
        "disagree": ["disagree"],
        "decline": ["disagree", "don't allow", "do not allow", "not now"],
        "deny": ["don't allow", "do not allow", "disagree"],
        "dont allow": ["don't allow", "do not allow"],
        "don't allow": ["don't allow", "do not allow"],
        "dont sign in": ["don't sign in", "do not sign in", "continue without signing in", "set up later", "skip", "not now"],
        "don't sign in": ["don't sign in", "do not sign in", "continue without signing in", "set up later", "skip", "not now"],
        "without signing in": ["continue without signing in", "don't sign in", "do not sign in"],
        "set up later": ["set up later", "skip", "not now"],
        "not now": ["not now", "skip", "set up later"],
        "united states": ["united states", "united states of america"],
        "usa": ["united states", "united states of america"],
        "us": ["united states", "united states of america"],
        "america": ["united states", "united states of america"],
        "uk": ["united kingdom"],
        "wifi": ["wi-fi", "wifi"],
        "wi-fi": ["wi-fi", "wifi"],
        "wireless": ["wi-fi", "wifi", "other network", "join other network"],
        "english": ["english", "english (us)", "english (u.s.)"],
        "set up as new": ["set up as new", "don't transfer any data", "dont transfer any data"],
        "new mac": ["set up as new", "don't transfer any data", "dont transfer any data"],
        "don't transfer": ["don't transfer any data", "dont transfer any data", "set up as new"],
        "dont transfer": ["don't transfer any data", "dont transfer any data", "set up as new"],
        "erase": ["don't transfer any data", "dont transfer any data", "set up as new"]
    ]

    /// Matches plain words to one item. Numbers are handled by the caller, since they are
    /// positions in the numbered list.
    static func matchWords(_ raw: String, in view: MacScreenReading) -> MacScreenItem? {
        let matches = findMatches(raw, in: view)
        return matches.count == 1 ? matches[0] : nil
    }

    /// All controls that match Andrew's words. Returns every match so the app can ask which one
    /// instead of guessing when two or more controls fit.
    static func findMatches(_ raw: String, in view: MacScreenReading) -> [MacScreenItem] {
        var w = stripTail(normalize(raw))
        guard !w.isEmpty else { return [] }
        for verb in verbs where w.hasPrefix(verb) {
            w = stripTail(String(w.dropFirst(verb.count)))
            break
        }
        guard !w.isEmpty else { return [] }
        var all: [MacScreenItem] = []
        for item in view.numbered + view.lines where item.actionable && !item.isBack {
            if !all.contains(where: { $0.id == item.id }) { all.append(item) }
        }
        func dedupe(_ items: [MacScreenItem]) -> [MacScreenItem] {
            var out: [MacScreenItem] = []
            for item in items {
                if !out.contains(where: { $0.id == item.id || ($0.key == item.key && abs($0.point.x - item.point.x) < 3 && abs($0.point.y - item.point.y) < 3) }) {
                    out.append(item)
                }
            }
            return out
        }
        var keys = [w]
        if let terms = synonyms[w] { keys.append(contentsOf: terms.map { normalize($0) }) }
        // Exact label first.
        let exact = all.filter { item in keys.contains(item.key) }
        if !exact.isEmpty { return dedupe(exact) }
        // Prefix match for longer words.
        let prefixes = keys.filter { $0.count >= 4 }
        if !prefixes.isEmpty {
            let pre = all.filter { item in prefixes.contains { item.key.hasPrefix($0) } }
            if !pre.isEmpty { return dedupe(pre) }
        }
        // Every word Andrew said is part of the label.
        let words = w.split(separator: " ").map(String.init)
        if !words.isEmpty {
            let loose = all.filter { item in
                let label = item.key
                return words.allSatisfy { label.contains($0) } && (w.count >= 3 || item.key == w)
            }
            if !loose.isEmpty { return dedupe(loose) }
        }
        return []
    }

    /// Controls Andrew can pick on this screen, in numbered order.
    static func allControls(in view: MacScreenReading) -> [MacScreenItem] {
        view.numbered.filter { $0.actionable && !$0.isBack }
    }

    /// "find buttons", "find text fields", "find menus", "find close button".
    static func roleFilter(_ raw: String) -> String? {
        switch MacScreenReading.clean(raw) {
        case "button", "buttons": return "button"
        case "close button", "close buttons", "close": return "close button"
        case "text field", "text fields", "field", "fields", "input", "inputs", "text box", "text boxes": return "text field"
        case "secure field", "secure fields", "password field", "password fields": return "secure text field"
        case "check box", "check boxes", "checkbox", "checkboxes": return "check box"
        case "radio button", "radio buttons", "radio": return "radio button"
        case "menu", "menus", "pop up button", "pop up buttons", "popup button", "popup buttons": return "menu"
        case "menu item", "menu items": return "menu item"
        case "link", "links": return "link"
        case "tab", "tabs": return "tab"
        case "slider", "sliders": return "slider"
        default: return nil
        }
    }

    static func controls(role query: String, in view: MacScreenReading) -> [MacScreenItem] {
        allControls(in: view).filter { item in
            let role = item.role
            switch query {
            case "button": return role == "button" || role == "close button" || role == "pop-up button" || role == "menu button" || role == "radio button"
            case "menu": return role == "menu" || role == "menu item" || role == "pop-up button" || role == "menu button"
            case "text field": return role == "text field" || role == "secure text field"
            default: return role == query || role.contains(query)
            }
        }
    }

    /// Finds controls by written text. An empty or general query lists every control.
    static func find(_ query: String?, in view: MacScreenReading) -> [MacScreenItem] {
        guard let query, !MacScreenReading.clean(query).isEmpty else { return allControls(in: view) }
        let q = MacScreenReading.clean(query)
        if ["controls", "control", "everything", "all", "options", "things", "what can i pick", "what is here", "buttons and fields"].contains(q) {
            return allControls(in: view)
        }
        if let role = roleFilter(q) { return controls(role: role, in: view) }
        let found = findMatches(query, in: view)
        if !found.isEmpty { return found }
        // "find language" on the language screen: list the controls there.
        let placeKey = MacScreenReading.clean(view.place)
        if !placeKey.isEmpty, q.split(separator: " ").allSatisfy({ placeKey.contains(String($0)) }) {
            return allControls(in: view)
        }
        return []
    }

    /// Plain words for a list of found controls, with the same numbers Andrew can say.
    static func listLine(_ items: [MacScreenItem], in view: MacScreenReading) -> String {
        let picks = Array(items.prefix(12))
        let numbered = view.numbered
        let parts = picks.enumerated().map { index, item -> String in
            let number = numbered.firstIndex(where: { $0.id == item.id }).map { $0 + 1 }
            let numberText = number.map { "\($0), " } ?? ""
            let roleText = item.role.isEmpty ? "" : ", \(item.role)"
            return "\(numberText)\(item.spokenLabel)\(roleText)"
        }
        return parts.joined(separator: ". ")
    }

    /// Asks which match Andrew means, with a short numbered list. Never picks one by guess.
    static func manyLine(_ items: [MacScreenItem], query: String, in view: MacScreenReading) -> String {
        let count = items.count
        return "I found \(count) matches for \(query): \(listLine(items, in: view)). Which one do you mean? Say its number or a more exact name."
    }

    /// Resolves a typed message to what the app should do on the current screen.
    static func resolve(_ raw: String, in view: MacScreenReading) -> MacScreenMatch {
        switch request(raw) {
        case .ask:
            return .ask
        case .number(let number):
            let picks = view.numbered
            guard number >= 1, number <= picks.count else { return .none }
            return .item(picks[number - 1])
        case .back:
            if let back = view.back { return .item(back) }
            return .none
        case .next:
            let nexts = view.numbered.filter { $0.key == "next" || $0.key == "continue" }
            if nexts.count == 1 { return .item(nexts[0]) }
            if nexts.count > 1 { return .many(nexts) }
            if let main = view.primary { return .item(main) }
            return .pressReturn
        case .click(let words), .phrase(let words):
            let matches = findMatches(words, in: view)
            if matches.count == 1 { return .item(matches[0]) }
            if matches.count > 1 { return .many(matches) }
            return .none
        case .find, .scroll, .type, .saved, .fillAccount, .unknown:
            return .none
        }
    }
}
