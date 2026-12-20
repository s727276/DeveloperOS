import Foundation
import CoreGraphics

/// One thing on the Mac screen, shown as a real iOS accessibility element in Mac touch mode.
/// VoiceOver swipes through these in reading order; a double-tap clicks the element's own place
/// in the Mac.
struct TouchElement: Identifiable, Equatable {
    let id: String
    let label: String
    let role: String
    let value: String
    let selected: Bool
    let checked: Bool?
    /// Center of the element on the Mac screen, in guest display pixels.
    let point: CGPoint
    let actionable: Bool

    /// What VoiceOver reads on the element itself: "Continue, button", "United States, selected",
    /// "Install, button". A button element gets the system button trait, so its role is not repeated
    /// in the label here. Other roles are part of the label.
    var accessibilityLabel: String {
        var parts: [String] = [label]
        if !role.isEmpty && role != "button" { parts.append(role) }
        if let checked {
            parts.append(checked ? "checked" : "not checked")
        } else if selected {
            parts.append("selected")
        }
        if !value.isEmpty && value != label && !role.isEmpty && role != "text" && role != "check box" {
            parts.append(value)
        }
        return parts.joined(separator: ", ")
    }

    /// The full phrase used in spoken summary lines and the numbered button labels.
    var spokenLabel: String {
        var parts: [String] = [label]
        if !role.isEmpty { parts.append(role) }
        if let checked {
            parts.append(checked ? "checked" : "not checked")
        } else if selected {
            parts.append("selected")
        }
        if !value.isEmpty && value != label && !role.isEmpty && role != "text" && role != "check box" {
            parts.append(value)
        }
        return parts.joined(separator: ", ")
    }
}

enum VibeTouch {
    /// Elements from the Vision text reader, used before login (Setup Assistant) or when the
    /// accessibility tree is not available.
    static func elements(from screen: VibeSetup.Screen?, displayWidth: Int, displayHeight: Int) -> [TouchElement] {
        guard let screen else { return [] }
        var out: [TouchElement] = []
        for item in screen.readingOrder {
            let label = item.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { continue }
            let role = item.role
            out.append(TouchElement(id: "vision-\(item.id)",
                                    label: label,
                                    role: role,
                                    value: "",
                                    selected: false,
                                    checked: nil,
                                    point: item.point,
                                    actionable: item.actionable))
        }
        return out
    }

    struct AXResult {
        let elements: [TouchElement]
        /// nil when the tree was read. "not_trusted" when macOS has not allowed Accessibility for
        /// the helper. Other short codes for no window or a bad answer.
        let error: String?
        let appName: String
    }

    /// Reads the JSON the guest agent sends for an `ax` job. Positions are in screen points; they
    /// are scaled to guest display pixels so a click lands on the element's own place.
    static func parseAX(_ json: [String: Any], displayWidth: Int, displayHeight: Int) -> AXResult {
        guard (json["ok"] as? Bool) == true else {
            return AXResult(elements: [], error: (json["error"] as? String) ?? "unknown", appName: "")
        }
        let frameWidth = max(1, (json["width"] as? Double) ?? Double(displayWidth))
        let frameHeight = max(1, (json["height"] as? Double) ?? Double(displayHeight))
        let scaleX = CGFloat(displayWidth) / CGFloat(frameWidth)
        let scaleY = CGFloat(displayHeight) / CGFloat(frameHeight)
        let raw = (json["elements"] as? [[String: Any]]) ?? []
        var elements: [TouchElement] = []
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
            let selected = (item["selected"] as? Bool) ?? false
            let checked = item["checked"] as? Bool
            let value = (item["value"] as? String) ?? ""
            let actionable: Bool
            switch role {
            case "text", "heading", "image":
                actionable = false
            default:
                actionable = true
            }
            elements.append(TouchElement(id: "ax-\(index)-\(role)-\(label)",
                                         label: label,
                                         role: role,
                                         value: value,
                                         selected: selected,
                                         checked: checked,
                                         point: point,
                                         actionable: actionable))
        }
        return AXResult(elements: elements, error: nil, appName: (json["app"] as? String) ?? "")
    }
}
