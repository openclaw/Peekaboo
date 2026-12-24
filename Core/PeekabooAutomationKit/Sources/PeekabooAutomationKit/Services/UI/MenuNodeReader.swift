import ApplicationServices
import AXorcist
import Foundation

@MainActor
struct MenuNodeReader {
    struct Node {
        let role: String?
        let title: String?
        let valueLabel: String?
        let isEnabled: Bool
        let isChecked: Bool
        let commandCharacter: String?
        let commandModifiers: Int?
        let children: [Element]
        var incomplete = false

        var candidateTitles: [String] {
            guard self.role != "AXSeparatorMenuItem" else { return [] }
            return [self.title, self.valueLabel].compactMap(\.self)
        }
    }

    enum Kind {
        case container
        case barItem
        case item
        case leaf
    }

    private static let childNames = DetachedAXObservationWorker.childAttributeNames
    private static let properties = [
        kAXRoleAttribute, kAXTitleAttribute, kAXEnabledAttribute, kAXValueAttribute,
        kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute,
    ]
    private static let itemNames = properties + childNames
    private static let barItemNames = [kAXRoleAttribute, kAXTitleAttribute, kAXEnabledAttribute] + childNames
    private static let containerNames = [kAXRoleAttribute] + childNames

    var copyAttributes: (Element, [String]) -> [AnyObject]? = { element, names in
        var values: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(element.underlyingElement, names as CFArray, [], &values)
        guard error == .success else { return nil }
        return values as? [AnyObject]
    }

    var copyAttribute: (Element, String) -> (AXError, CFTypeRef?) = { element, name in
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element.underlyingElement, name as CFString, &value)
        return (error, value)
    }

    var onIncompleteRead: () -> Void = {}

    private func readAttribute(_ element: Element, _ name: String, title: CFTypeRef? = nil) -> CFTypeRef? {
        let (error, value) = self.copyAttribute(element, name)
        if error == .success {
            return value
        }
        let required = [kAXRoleAttribute, kAXTitleAttribute, kAXEnabledAttribute].contains(name) ||
            Self.childNames.contains(name) || (name == kAXValueAttribute && Self.text(title) == nil)
        if required, AXAttributeReadCompletenessPolicy.isIncomplete(error: error) {
            self.onIncompleteRead()
        }
        return nil
    }

    func menuItems(in children: [Element]) -> [Element] {
        for (index, child) in children.enumerated() {
            let node = self.read(child, as: .container)
            if node.role == AXRoleNames.kAXMenuRole {
                if index + 1 < children.count {
                    self.onIncompleteRead()
                }
                return node.children
            }
        }
        return []
    }

    enum PathStatus {
        case available
        case unavailable
        case ambiguous
    }

    @MainActor
    final class PathVerifier {
        private let reader: MenuNodeReader
        private let deadline: ContinuousClock.Instant?
        private var remaining: Int
        private var nodes: [Kind: [Element: Node]] = [:]

        init(reader: MenuNodeReader, limits: MenuTraversalLimits?) {
            self.reader = reader
            self.deadline = limits.map { .now + .seconds($0.timeBudget) }
            self.remaining = limits?.maxChildren ?? .max
        }

        private func read(_ element: Element, as kind: Kind) throws -> Node? {
            try Task.checkCancellation()
            if let deadline, ContinuousClock.now >= deadline {
                return nil
            }
            if let node = self.nodes[kind]?[element] {
                return node
            }
            guard self.remaining > 0 else { return nil }
            self.remaining -= 1
            let node = self.reader.read(element, as: kind)
            self.nodes[kind, default: [:]][element] = node
            return node
        }

        func status(in menuBar: Element, path: [String]) throws -> PathStatus {
            guard let bar = try self.read(menuBar, as: .container) else { return .unavailable }
            var siblings = bar.children
            var verified = !bar.incomplete
            for (index, component) in path.enumerated() {
                var selected: Element?
                for element in siblings {
                    guard let node = try self.read(element, as: .leaf) else {
                        verified = false
                        continue
                    }
                    verified = verified && !node.incomplete
                    guard node.candidateTitles.first == component else {
                        continue
                    }
                    guard selected == nil else { return .ambiguous }
                    selected = element
                    verified = verified && node.isEnabled
                }
                guard let selected else { return .unavailable }
                if index + 1 < path.count {
                    guard let branch = try self.read(selected, as: .container) else { return .unavailable }
                    verified = verified && !branch.incomplete
                    var submenu: Node?
                    for child in branch.children {
                        guard let node = try self.read(child, as: .container) else {
                            verified = false
                            continue
                        }
                        verified = verified && !node.incomplete
                        guard node.role == AXRoleNames.kAXMenuRole else { continue }
                        guard submenu == nil else { return .ambiguous }
                        submenu = node
                    }
                    siblings = submenu?.children ?? []
                }
            }
            return verified ? .available : .unavailable
        }
    }

    func read(_ element: Element, as kind: Kind) -> Node {
        let names = switch kind {
        case .container: Self.containerNames
        case .barItem: Self.barItemNames
        case .item: Self.itemNames
        case .leaf: Self.properties
        }
        var reader = self
        var incomplete = false
        reader.onIncompleteRead = {
            incomplete = true
            self.onIncompleteRead()
        }
        let values = reader.values(for: element, names: names)
        let role = Self.text(values[kAXRoleAttribute])
        let value = values[kAXValueAttribute]
        return Node(
            role: role,
            title: Self.text(values[kAXTitleAttribute]),
            valueLabel: Self.text(value),
            isEnabled: values[kAXEnabledAttribute] as? Bool ?? true,
            isChecked: value as? Bool ?? false,
            commandCharacter: Self.text(values[kAXMenuItemCmdCharAttribute]),
            commandModifiers: values[kAXMenuItemCmdModifiersAttribute] as? Int,
            children: kind == .leaf ? [] : reader.children(of: element, role: role, values: values),
            incomplete: incomplete)
    }

    private func values(for element: Element, names: [String]) -> [String: CFTypeRef] {
        var result: [String: CFTypeRef] = [:]
        guard let batch = self.copyAttributes(element, names), batch.count == names.count else {
            for name in names {
                result[name] = self.readAttribute(element, name, title: result[kAXTitleAttribute])
            }
            return result
        }
        for (name, value) in zip(names, batch) {
            if let error = AXAttributeReadCompletenessPolicy.embeddedError(in: value) {
                if AXAttributeReadCompletenessPolicy.isIncomplete(error: error) {
                    result[name] = self.readAttribute(element, name, title: result[kAXTitleAttribute])
                }
            } else if !(value is NSNull) {
                result[name] = value
            }
        }
        return result
    }

    private static func text(_ value: CFTypeRef?) -> String? {
        (value as? String) ?? (value as? NSAttributedString)?.string
    }

    private func children(of element: Element, role: String?, values: [String: CFTypeRef]) -> [Element] {
        var children: [Element] = []
        var seen: Set<Element> = []
        func append(_ value: CFTypeRef?) {
            guard let candidates = value as? [AnyObject],
                  candidates.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() })
            else { return }
            for candidate in candidates {
                guard children.count < 50000 else {
                    self.onIncompleteRead()
                    return
                }
                let child = Element(unsafeDowncast(candidate, to: AXUIElement.self))
                if seen.insert(child).inserted {
                    children.append(child)
                }
            }
        }
        for name in Self.childNames {
            append(values[name])
        }
        if role == AXRoleNames.kAXApplicationRole {
            append(self.readAttribute(element, kAXWindowsAttribute))
            if let focused = self.readAttribute(element, kAXFocusedUIElementAttribute) {
                append([focused] as CFArray)
            }
        }
        return children
    }
}
