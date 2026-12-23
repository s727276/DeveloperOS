import Foundation
import CoreGraphics

/// One thing on the Mac screen, for the web remote text buttons and the VoiceOver explore layer
/// on the Mac screen. Built only from the Mac accessibility tree through the Mac helper.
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
    /// Size of the item on the Mac screen, in guest display pixels. Used for the VoiceOver
    /// touch area over the live Mac screen.
    var size: CGSize = CGSize(width: 40, height: 40)

    var spokenLabel: String {
        var parts: [String] = [label]
        if checked == true { parts.append("checked") }
        else if selected { parts.append("selected") }
        if !value.isEmpty, value != label, role != "text", role != "check box" {
            parts.append(value)
        }
        return parts.joined(separator: ", ")
    }

    /// Lowercased label with punctuation removed.
    var key: String { MacScreenReading.clean(label) }
}

/// What the Mac shows right now, read from the Mac accessibility tree through the Mac helper.
/// It is used for the web remote text buttons and for VoiceOver exploring the Mac screen.
struct MacScreenReading: Equatable {
    let appName: String
    /// Every readable element in reading order, top to bottom and left to right.
    let lines: [MacScreenItem]
    /// Items Andrew can pick, in numbered order. Back is in this list, but not numbered.
    let options: [MacScreenItem]
    /// What has keyboard focus right now (from the Mac accessibility tree).
    var focusedRole: String = ""
    var focusedLabel: String = ""

    var numbered: [MacScreenItem] { options.filter { !$0.isBack } }
    var back: MacScreenItem? { options.first { $0.isBack } }
    var primary: MacScreenItem? { options.first { $0.isPrimary } }

    /// Where the Mac is, as a short phrase: "Safari screen", or "Mac screen" with no app name.
    var place: String {
        appName.isEmpty ? "Mac screen" : "\(appName) screen"
    }

    var intro: String { "The Mac is on the \(place)." }

    /// One short line with numbered options.
    var shortLine: String {
        let picks = Array(numbered.prefix(12))
        if picks.isEmpty {
            let text = lines.filter { !$0.actionable && !$0.label.isEmpty }.prefix(3).map { $0.label }
            if text.isEmpty { return "\(intro) There are no options I can read." }
            return "\(intro) I can read: \(text.joined(separator: ", ")). There is no button I can pick."
        }
        return "\(intro) Options: \(numberedLine(picks))."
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

/// Reads the Mac accessibility tree answer and builds screen views from it.
/// Nothing here uses a key, a model or the network.
enum VibeScreen {
    struct AXAnswer {
        let view: MacScreenReading?
        /// nil when the tree was read. "not_trusted" when macOS has not allowed Accessibility for
        /// the helper. Other short codes: "no_window", "unknown".
        let error: String?
        let appName: String
    }

    // MARK: Building the view

    /// Reads the JSON the Mac helper sends for an `ax` job. Positions are screen points and are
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
            let size = CGSize(width: max(CGFloat(w) * scaleX, 24), height: max(CGFloat(h) * scaleY, 24))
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
                                        focused: (item["focused"] as? Bool) ?? false,
                                        size: size)
            lines.append(element)
            if actionable { options.append(element) }
        }
        // Keep the numbered list short enough to speak comfortably.
        let view = MacScreenReading(appName: (json["app"] as? String) ?? "",
                                 lines: Array(lines.prefix(60)),
                                 options: Array(options.prefix(20)),
                                 focusedRole: (json["focusedRole"] as? String) ?? "",
                                 focusedLabel: (json["focusedLabel"] as? String) ?? "")
        return AXAnswer(view: view, error: nil, appName: view.appName)
    }
}
