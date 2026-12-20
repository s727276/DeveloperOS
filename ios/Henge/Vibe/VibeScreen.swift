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
    case unknown
}

enum MacScreenMatch: Equatable {
    case item(MacScreenItem)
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
        let options = screen.items.map { make($0, actionable: true, isBack: $0.isBack, isPrimary: $0.isPrimary) }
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
                                        isPrimary: isPrimary)
            lines.append(element)
            if actionable { options.append(element) }
        }
        // Keep the numbered list short enough to speak comfortably.
        let view = MacScreenReading(source: .ax,
                                 kind: .unknown,
                                 appName: (json["app"] as? String) ?? "",
                                 lines: Array(lines.prefix(60)),
                                 options: Array(options.prefix(20)))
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

    static func request(_ raw: String) -> MacScreenRequest {
        let n = stripTail(normalize(raw))
        guard !n.isEmpty else { return .unknown }
        if askPhrases.contains(n) { return .ask }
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
            if ["next", "continue"].contains(rest) { return .next }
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
        var w = stripTail(normalize(raw))
        guard !w.isEmpty else { return nil }
        for verb in verbs where w.hasPrefix(verb) {
            w = stripTail(String(w.dropFirst(verb.count)))
            break
        }
        guard !w.isEmpty else { return nil }
        let all = view.options + view.lines.filter { $0.actionable }
        func find(_ keys: [String], prefixAllowed: Bool) -> MacScreenItem? {
            for key in keys {
                // Exact label first.
                if let item = view.options.first(where: { $0.key == key }) { return item }
                if let item = all.first(where: { $0.key == key }) { return item }
            }
            if prefixAllowed {
                for key in keys where key.count >= 4 {
                    if let item = view.options.first(where: { $0.key.hasPrefix(key) }) { return item }
                    if let item = all.first(where: { $0.key.hasPrefix(key) }) { return item }
                }
            }
            return nil
        }
        if let item = find([w], prefixAllowed: true) { return item }
        if let terms = synonyms[w] {
            let cleaned = terms.map { normalize($0) }
            if let item = find(cleaned, prefixAllowed: true) { return item }
        }
        // Last try: every word Andrew said is part of the label ("continue button", "other region").
        let words = w.split(separator: " ").map(String.init)
        if words.count >= 1 {
            if let item = view.options.first(where: { item in
                let label = item.key
                return words.allSatisfy { label.contains($0) } && (w.count >= 3 || item.key == w)
            }) { return item }
        }
        return nil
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
            if let next = view.numbered.first(where: { $0.key == "next" || $0.key == "continue" }) { return .item(next) }
            if let main = view.primary { return .item(main) }
            return .pressReturn
        case .click(let words):
            if let item = matchWords(words, in: view) { return .item(item) }
            return .none
        case .phrase(let words):
            if let item = matchWords(words, in: view) { return .item(item) }
            return .none
        case .unknown:
            return .none
        }
    }
}
