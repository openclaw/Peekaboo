import ApplicationServices
import Foundation

/// Chrome decorates titles only with multiple profiles. Its Profiles menu supplies the names
/// for the observed process without relying on localized labels or reading Local State from
/// Chrome's macOS-protected data folder.
public enum ChromeProfileMenuNames {
    private static let messagingTimeout: Float = 0.5

    public static func current(processIdentifier: pid_t) -> Set<String> {
        guard processIdentifier > 0,
              let bar: AXUIElement = attribute(AXUIElementCreateApplication(processIdentifier), kAXMenuBarAttribute)
        else { return [] }

        let menus = Self.children(bar).lazy.compactMap { Self.children($0, limit: 1).first }
        return Self.names(
            in: menus,
            items: Self.children,
            identifier: { Self.attribute($0, kAXIdentifierAttribute) },
            title: { Self.attribute($0, kAXTitleAttribute) })
    }

    static func names<Menu, Item>(
        in menus: some Sequence<Menu>,
        items: (Menu, Int?) -> [Item],
        identifier: (Item) -> String?,
        title: (Item) -> String?) -> Set<String>
    {
        func isProfile(_ item: Item) -> Bool {
            identifier(item) == "switchToProfileFromMenu:"
        }

        for menu in menus {
            guard items(menu, 4).contains(where: isProfile) else { continue }
            let profiles = items(menu, nil).filter(isProfile)
            guard profiles.count > 1 else { return [] }
            return Set(profiles.compactMap { item in
                guard let name = title(item), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { return nil }
                return name
            })
        }
        return []
    }

    private static func attribute<Value>(_ element: AXUIElement, _ name: String) -> Value? {
        guard AXUIElementSetMessagingTimeout(element, self.messagingTimeout) == .success else { return nil }
        let (value, error) = MenuExtraAXReader.copyAttribute(element, name)
        return try? MenuExtraAXReader.attributeValue(value, error: error)
    }

    private static func children(_ element: AXUIElement, limit: Int? = nil) -> [AXUIElement] {
        guard let limit else { return self.attribute(element, kAXChildrenAttribute) ?? [] }
        guard AXUIElementSetMessagingTimeout(element, Self.messagingTimeout) == .success else { return [] }
        var values: CFArray?
        let error = AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, limit, &values)
        return (try? MenuExtraAXReader.attributeValue(values, error: error)) ?? []
    }
}
