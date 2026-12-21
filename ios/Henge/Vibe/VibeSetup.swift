import Foundation
import UIKit
import Vision

/// Reads the hidden Mac's screen and turns macOS Setup Assistant into a short spoken line with
/// numbered choices. Nothing here uses a key or the network: text on the Mac screen is read on the
/// iPhone with Apple's Vision framework, and a tap in the app clicks the same spot in the Mac.
enum VibeSetup {
    enum Kind: String {
        case hello, language, country, network, transfer, appleAccount, terms, account
        case privacy, location, timezone, siri, screenTime, analytics, appearance, ready, unknown
    }

    struct Item: Identifiable, Equatable {
        let id: String
        let label: String
        /// Center of the label on the Mac screen, in guest display pixels.
        let point: CGPoint
        let isPrimary: Bool
        let isBack: Bool
        /// Plain role: "button", "text field" or "text".
        let role: String
        var actionable: Bool { role != "text" }
    }

    struct Screen: Equatable {
        let kind: Kind
        let title: String
        /// Buttons and list choices, in reading order, for the numbered list.
        let items: [Item]
        /// Text field labels on the account screen (Full Name, Account Name, Password, Verify).
        let fields: [Item]
        /// Every text line on the screen in reading order, for the chat screen reader.
        let readingOrder: [Item]

        var choices: [Item] { items.filter { !$0.isBack } }
        var primary: Item? { items.first { $0.isPrimary } }
        var back: Item? { items.first { $0.isBack } }

        /// "Step 2 of 8. Choose a country or region. 1, United States. 2, Other."
        var spoken: String {
            var parts = ["Step \(stepNumber) of \(totalSteps).", title + "."]
            for (index, item) in choices.enumerated() {
                parts.append("\(index + 1), \(item.label).")
            }
            return parts.joined(separator: " ")
        }

        var stepNumber: Int {
            switch kind {
            case .hello, .language: return 1
            case .country: return 2
            case .network: return 3
            case .transfer: return 4
            case .appleAccount: return 5
            case .terms: return 6
            case .account: return 7
            case .privacy, .location, .timezone, .siri, .screenTime, .analytics, .appearance, .ready, .unknown: return 8
            }
        }

        private var totalSteps: Int { 8 }
    }

    // MARK: Reading the screen

    private struct Line {
        let text: String
        let rect: CGRect
        let height: CGFloat
    }

    private static let primaryLabels: Set<String> = [
        "continue", "next", "agree", "get started", "done", "create account", "ok", "finish",
        "start using mac", "start using your mac", "allow", "set up as new", "don't transfer any data",
        "dont transfer any data"
    ]

    private static let secondaryLabels: Set<String> = [
        "other", "disagree", "customize", "manual setup", "set up later", "skip", "not now",
        "don't sign in", "do not sign in", "continue without signing in", "use another device",
        "other network", "join other network", "show all", "don't show", "turn on", "not now"
    ]

    private static let backLabels: Set<String> = ["back", "< back", "go back", "previous"]

    private static let fieldLabels = ["full name", "account name", "user name", "username", "password",
                                      "verify", "re-enter", "confirm", "again", "hint"]

    private static let choiceKinds: Set<Kind> = [.country, .network, .language, .timezone]

    private static let titles: [Kind: String] = [
        .hello: "Welcome",
        .language: "Choose a language",
        .country: "Choose a country or region",
        .network: "How do you connect",
        .transfer: "Transfer your data",
        .appleAccount: "Sign in with your Apple Account",
        .terms: "Terms and conditions",
        .account: "Create a computer account",
        .privacy: "Data and privacy",
        .location: "Location services",
        .timezone: "Select your time zone",
        .siri: "Siri",
        .screenTime: "Screen Time",
        .analytics: "Analytics",
        .appearance: "Choose your look",
        .ready: "Your Mac is ready",
        .unknown: "Next setup step"
    ]

    /// Reads the Mac screen at its display size. Returns nil when the screen is not Setup Assistant
    /// (desktop, login window, boot screen, or nothing to read).
    static func readScreen(displayWidth: Int, displayHeight: Int) -> Screen? {
        guard displayWidth > 0, displayHeight > 0 else { return nil }
        let captureWidth = min(displayWidth, 960)
        let captureHeight = max(1, Int(Double(captureWidth) * Double(displayHeight) / Double(displayWidth)))
        guard let image = MacPreview.capture(width: captureWidth, height: captureHeight) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["en-US"]
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return nil
        }
        let scaleX = CGFloat(displayWidth) / CGFloat(captureWidth)
        let scaleY = CGFloat(displayHeight) / CGFloat(captureHeight)
        var lines: [Line] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let box = observation.boundingBox
            // Vision's origin is bottom left; the Mac's pointer origin is top left.
            let rect = CGRect(x: box.minX * CGFloat(captureWidth) * scaleX,
                              y: (1 - box.maxY) * CGFloat(captureHeight) * scaleY,
                              width: box.width * CGFloat(captureWidth) * scaleX,
                              height: box.height * CGFloat(captureHeight) * scaleY)
            lines.append(Line(text: text, rect: rect, height: rect.height))
        }
        guard !lines.isEmpty else { return nil }
        lines.sort { a, b in
            if abs(a.rect.midY - b.rect.midY) > a.rect.height * 0.6 { return a.rect.midY < b.rect.midY }
            return a.rect.minX < b.rect.minX
        }
        return classify(lines: lines, width: CGFloat(displayWidth), height: CGFloat(displayHeight))
    }

    /// Pure classification of the text read from the screen. Kept separate so the rules are easy
    /// to read and adjust.
    private static func classify(lines: [Line], width: CGFloat, height: CGFloat) -> Screen? {
        let text = lines.map { $0.text.lowercased() }.joined(separator: " ")

        // Never treat the login window or a desktop as Setup Assistant.
        if text.contains("enter password") || text.contains("enter your password") || text.contains("forgot your password") {
            return nil
        }

        let kind = kindFor(text: text, lineCount: lines.count)
        guard let kind else { return nil }

        let title = titles[kind] ?? "Next setup step"
        var items: [Item] = []
        var fields: [Item] = []
        var reading: [Item] = []
        var seen = Set<String>()

        for line in lines {
            let cleaned = clean(line.text)
            guard !cleaned.isEmpty else { continue }
            let point = CGPoint(x: line.rect.midX, y: line.rect.midY)
            let shown = display(line.text)

            if kind == .account, fieldLabels.contains(where: { cleaned.contains($0) }) {
                let item = Item(id: "field-\(fields.count)-\(cleaned)", label: shown, point: point, isPrimary: false, isBack: false, role: "text field")
                fields.append(item)
                reading.append(item)
                continue
            }
            if backLabels.contains(cleaned) {
                if !seen.contains("back") {
                    seen.insert("back")
                    let item = Item(id: "back", label: shown, point: point, isPrimary: false, isBack: true, role: "button")
                    items.append(item)
                    reading.append(item)
                }
                continue
            }
            if primaryLabels.contains(cleaned) || secondaryLabels.contains(cleaned) || cleaned.contains("don't transfer") || cleaned.contains("dont transfer") {
                let key = "button-\(cleaned)"
                if seen.contains(key) { continue }
                seen.insert(key)
                let item = Item(id: key, label: shown, point: point, isPrimary: primaryLabels.contains(cleaned), isBack: false, role: "button")
                items.append(item)
                reading.append(item)
                continue
            }
            if choiceKinds.contains(kind), looksLikeChoice(line.text, cleaned: cleaned, title: title, height: height, line: line) {
                let key = "choice-\(cleaned)"
                if seen.contains(key) { continue }
                seen.insert(key)
                let item = Item(id: key, label: shown, point: point, isPrimary: false, isBack: false, role: "button")
                items.append(item)
                reading.append(item)
                continue
            }
            // Any other readable line (title, help text) is still listed for the chat screen reader.
            let key = "text-\(reading.count)-\(cleaned)"
            reading.append(Item(id: key, label: shown, point: point, isPrimary: false, isBack: false, role: "text"))
        }

        // On the country screen put United States first when it is on screen.
        if kind == .country, let index = items.firstIndex(where: { clean($0.label) == "united states" || clean($0.label) == "united states of america" }), index > 0 {
            let us = items.remove(at: index)
            items.insert(us, at: 0)
        }
        // Keep the list short for VoiceOver.
        if items.count > 28 { items = Array(items.prefix(28)) }
        return Screen(kind: kind, title: title, items: items, fields: fields, readingOrder: reading)
    }

    private static func kindFor(text: String, lineCount: Int) -> Kind? {
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if has("create a computer account", "create your computer account") || (text.contains("full name") && text.contains("account name")) {
            return .account
        }
        if has("terms and conditions", "software license agreement") { return .terms }
        if has("apple account", "apple id") && !has("account name") { return .appleAccount }
        if has("transfer information", "transfer your data", "migration assistant", "don't transfer any data", "set up as new") { return .transfer }
        if has("country or region") { return .country }
        if has("how do you connect", "choose a wi-fi network", "wi-fi network") && !has("country or region") { return .network }
        if has("data & privacy", "data and privacy") { return .privacy }
        if has("location services") { return .location }
        if has("time zone") { return .timezone }
        if has("screen time") { return .screenTime }
        if has("analytics") || has("share with apple") || has("share analytics") { return .analytics }
        if has("choose your look", "appearance") { return .appearance }
        if has("your mac is ready", "start using your mac", "start using mac") { return .ready }
        if has("siri") && !has("siri suggestions") { return .siri }
        if has("choose a language", "select your language") || (has("language") && has("english")) { return .language }
        if has("choose a country", "country or region") { return .country }
        if has("set up your mac", "welcome to mac") { return .hello }
        if has("hello") && lineCount <= 8 { return .hello }
        return nil
    }

    private static func clean(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "<>‹›«»→•-–— "))
        return t.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }

    private static func display(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "<>‹›«»→•-–— "))
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "…"))
        return t
    }

    private static func looksLikeChoice(_ raw: String, cleaned: String, title: String, height: CGFloat, line: Line) -> Bool {
        if cleaned.count < 2 || cleaned.count > 34 { return false }
        if cleaned.contains("?") || cleaned.contains(".") || cleaned.contains(":") { return false }
        let words = cleaned.split(separator: " ")
        if words.count > 5 { return false }
        if cleaned == clean(title) { return false }
        let banned = ["step", "search", "apple", "privacy", "continue", "back", "next", "learn more", "not seeing", "select", "choose", "setup", "set up", "wi-fi", "password", "click", "press", "enter"]
        if banned.contains(where: { cleaned.contains($0) }) { return false }
        if line.rect.midY < height * 0.08 { return false }
        if raw.hasPrefix("•") { return false }
        return true
    }

    // MARK: Pressing things in the Mac

    /// Moves the Mac's pointer to a point on its screen and clicks it. Coordinates are guest
    /// display pixels.
    @MainActor
    static func click(_ item: Item, displayWidth: Int, displayHeight: Int) async {
        await click(point: item.point, displayWidth: displayWidth, displayHeight: displayHeight)
    }

    /// Moves the Mac's pointer to a point on its screen and clicks it once. Silent: it posts no
    /// announcements, so VoiceOver reads the new item without the app talking over it.
    @MainActor
    static func click(point: CGPoint, displayWidth: Int, displayHeight: Int, button: Int32 = 0) async {
        let targetX = Int32(max(0, min(CGFloat(displayWidth - 1), point.x)))
        let targetY = Int32(max(0, min(CGFloat(displayHeight - 1), point.y)))
        var px: Int32 = 0, py: Int32 = 0
        for _ in 0..<2500 {
            guard henge_vm_pointer(&px, &py) == 0 else { break }
            let dx = targetX - px, dy = targetY - py
            if abs(dx) < 3 && abs(dy) < 3 { break }
            henge_vm_mouse_move(max(-16, min(16, dx)), max(-16, min(16, dy)))
            try? await Task.sleep(nanoseconds: 8_000_000)
        }
        henge_vm_mouse_button(button, 1)
        try? await Task.sleep(nanoseconds: 120_000_000)
        henge_vm_mouse_button(button, 0)
    }

    /// Moves the Mac pointer to the middle of the screen and scrolls the wheel. Positive dy scrolls
    /// up, negative scrolls down (same as the two-finger trackpad path). Screen points in guest
    /// display pixels.
    @MainActor
    static func scroll(dy: Int32, displayWidth: Int, displayHeight: Int) async {
        let targetX = Int32(max(1, displayWidth / 2))
        let targetY = Int32(max(1, displayHeight / 2))
        var px: Int32 = 0, py: Int32 = 0
        for _ in 0..<2500 {
            guard henge_vm_pointer(&px, &py) == 0 else { break }
            let dx = targetX - px, ddy = targetY - py
            if abs(dx) < 3 && abs(ddy) < 3 { break }
            henge_vm_mouse_move(max(-16, min(16, dx)), max(-16, min(16, ddy)))
            try? await Task.sleep(nanoseconds: 8_000_000)
        }
        let steps = max(1, Int(abs(dy)) / 3)
        let sign: Int32 = dy < 0 ? -1 : 1
        for _ in 0..<steps {
            henge_vm_mouse_scroll(0, sign * 3)
            try? await Task.sleep(nanoseconds: 45_000_000)
        }
    }
}
