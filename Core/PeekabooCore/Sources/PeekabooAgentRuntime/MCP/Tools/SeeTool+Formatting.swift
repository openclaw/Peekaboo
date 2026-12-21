import Foundation
import PeekabooAutomation

struct SeeElementTextFormatter {
    static let interactionHint =
        "Use opaque element IDs for interaction only when the element is marked actionable."

    static let maxSummaryBytes = 32 * 1024

    static func section(_ elements: [UIElement], byteBudget: Int = maxSummaryBytes) -> [String] {
        let listing = self.listing(elements, byteBudget: byteBudget)
        var lines = listing.lines
        if listing.omitted > 0 {
            lines.append("")
            lines.append(self.omissionMessage(listing.omitted))
        }
        return lines
    }

    static func listing(_ elements: [UIElement], byteBudget: Int) -> (lines: [String], omitted: Int) {
        let title = "UI Elements:"
        var lines = [title]
        var remaining = byteBudget - title.utf8.count - self.omissionMessage(elements.count).utf8.count - 2
        var groups: [String: [(index: Int, text: String)]] = [:]
        var omitted = elements.count
        for actionable in [true, false] {
            for (index, element) in elements.enumerated() where element.isActionable == actionable {
                guard element.id.utf8.count <= remaining else { continue }
                let text = self.describe(element)
                var cost = text.utf8.count + 1
                if groups[element.role] == nil {
                    // Reserve both counts at their widest before the displayed group size is known.
                    cost += self.heading(element.role, count: elements.count, actionable: elements.count).utf8.count + 2
                }
                guard cost <= remaining else {
                    if actionable {
                        continue
                    }
                    break
                }
                remaining -= cost
                groups[element.role, default: []].append((index, text))
                omitted -= 1
            }
        }
        for (role, rows) in groups.sorted(by: { $0.key < $1.key }) {
            let actionable = rows.count(where: { elements[$0.index].isActionable })
            lines.append("")
            lines.append(self.heading(role, count: rows.count, actionable: actionable))
            lines.append(contentsOf: rows.sorted(by: { $0.index < $1.index }).map(\.text))
        }
        return (lines, omitted)
    }

    private static func heading(_ role: String, count: Int, actionable: Int) -> String {
        "\(ObservationDisplayText.clipped(role)) (\(count) found, \(actionable) actionable):"
    }

    private static func omissionMessage(_ count: Int) -> String {
        let noun = count == 1 ? "element" : "elements"
        return "\(count) additional \(noun) omitted from text output. Use include_elements: true for the full table."
    }

    static func describe(_ element: UIElement) -> String {
        var parts = ["  \(element.id)"]
        if let label = self.primaryLabel(for: element) {
            parts.append("\"\(label)\"")
        }
        let sizeText = "size \(Int(element.frame.width))×\(Int(element.frame.height))"
        parts
            .append(
                "at (\(Int(element.frame.origin.x)), \(Int(element.frame.origin.y))) \(sizeText)")
        if let value = element.value, element.title != nil || element.label != nil {
            parts.append("value: \"\(ObservationDisplayText.clipped(value))\"")
        }
        if let desc = element.description, !desc.isEmpty {
            parts.append("desc: \"\(ObservationDisplayText.clipped(desc))\"")
        }
        if let help = element.help, !help.isEmpty {
            parts.append("help: \"\(ObservationDisplayText.clipped(help))\"")
        }
        if let shortcut = element.keyboardShortcut, !shortcut.isEmpty {
            parts.append("shortcut: \(ObservationDisplayText.clipped(shortcut))")
        }
        if let identifier = element.identifier, !identifier.isEmpty {
            parts.append("identifier: \(ObservationDisplayText.clipped(identifier))")
        }
        if let confidence = element.confidence {
            parts.append(String(format: "confidence: %.0f%%", confidence * 100))
        }
        if let isValueSettable = element.isValueSettable {
            parts.append(isValueSettable ? "[value settable]" : "[value read-only]")
        }
        if !element.isActionable {
            parts.append("[not actionable]")
        }
        return parts.joined(separator: " - ")
    }

    static func primaryLabel(for element: UIElement) -> String? {
        if let title = element.title {
            return ObservationDisplayText.clipped(title)
        }
        if let label = element.label {
            return ObservationDisplayText.clipped(label)
        }
        if let value = element.value {
            return "value: \(ObservationDisplayText.clipped(value))"
        }
        return nil
    }
}
