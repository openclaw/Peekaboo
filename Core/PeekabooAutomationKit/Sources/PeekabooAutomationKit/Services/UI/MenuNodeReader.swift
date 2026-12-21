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

    var copyAttribute: (Element, String) -> CFTypeRef? = { element, name in
        element.rawAttributeValue(named: name)
    }

    func menuItems(in children: [Element]) -> [Element] {
        for child in children {
            let node = self.read(child, as: .container)
            if node.role == AXRoleNames.kAXMenuRole {
                return node.children
            }
        }
        return []
    }

    func read(_ element: Element, as kind: Kind) -> Node {
        let names = switch kind {
        case .container: Self.containerNames
        case .barItem: Self.barItemNames
        case .item: Self.itemNames
        case .leaf: Self.properties
        }
        let values = self.values(for: element, names: names)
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
            children: kind == .leaf ? [] : self.children(of: element, role: role, values: values))
    }

    private func values(for element: Element, names: [String]) -> [String: CFTypeRef] {
        var result: [String: CFTypeRef] = [:]
        guard let batch = self.copyAttributes(element, names), batch.count == names.count else {
            for name in names {
                result[name] = self.copyAttribute(element, name)
            }
            return result
        }
        for (name, value) in zip(names, batch) {
            if let error = AXAttributeReadCompletenessPolicy.embeddedError(in: value) {
                if AXAttributeReadCompletenessPolicy.isIncomplete(error: error) {
                    result[name] = self.copyAttribute(element, name)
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
                guard children.count < 50000 else { return }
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
            append(self.copyAttribute(element, kAXWindowsAttribute))
            if let focused = self.copyAttribute(element, kAXFocusedUIElementAttribute) {
                append([focused] as CFArray)
            }
        }
        return children
    }
}
