import ApplicationServices
import Foundation

/// Profile names that stable Google Chrome may append to an accessible window title, read from
/// Chrome's own Profiles menu through Accessibility.
///
/// Chromium's `AnnotateAccessibleWindowTitleForProfile` appends a profile name only when more
/// than one profile exists. The appended text is `profiles::GetAvatarNameForProfile`, which for
/// every profile with a custom or Google account name is `ProfileAttributesEntry::GetName()`.
/// The Profiles menu titles each "switch to profile" item with that same `GetName()`
/// (`ProfileListDesktop` and `ProfileMenuController`), and AppKit exposes those items with the
/// language-independent identifier `switchToProfileFromMenu:`, so no localized menu title is
/// needed. The names come from the observed Chrome process, are never stored or logged, and need
/// only the Accessibility permission `see` already requires. Chrome's `Local State` file is not
/// read: macOS protects Chrome's data folder from other apps, so that read fails without Full Disk
/// Access. A missing menu, an unresponsive process or a single profile yields no names, so the en
/// dash profile form is then rejected exactly as before.
///
/// One form is not covered: a signed-in profile with a default local name and no Google account
/// name shows its email in the title but `GetName()` in the menu. Such a title stays rejected.
enum ChromeProfileMenuNames {
    /// AppKit's accessibility identifier for Chrome's "switch to this profile" menu items.
    static let switchProfileIdentifier = "switchToProfileFromMenu:"

    /// Profile items lead their menu; a few leading items are enough to find that menu without
    /// reading large menus such as History or Bookmarks in full.
    static let leadingItemProbeCount = 4

    /// Bounds each Accessibility request so a busy Chrome cannot stall validation.
    static let messagingTimeoutSeconds: Float = 0.5

    struct MenuItem: Equatable {
        var identifier: String?
        var title: String?
    }

    /// Reads one top-level menu's items: the first `limit` when given, otherwise all of them.
    struct MenuReader {
        var menuCount: () -> Int
        var items: (_ menuIndex: Int, _ limit: Int?) -> [MenuItem]
    }

    /// Names for the Chrome process `processIdentifier`, or an empty set when they cannot be read.
    static func current(processIdentifier: pid_t) -> Set<String> {
        guard processIdentifier > 0 else { return [] }
        return Self.names(reader: .live(processIdentifier: processIdentifier))
    }

    /// Every profile name in the Profiles menu. Empty unless the menu lists more than one
    /// profile, because Chromium adds no profile decoration then.
    static func names(reader: MenuReader) -> Set<String> {
        for menuIndex in 0..<reader.menuCount() {
            let leading = reader.items(menuIndex, Self.leadingItemProbeCount)
            guard leading.contains(where: { $0.identifier == Self.switchProfileIdentifier }) else { continue }
            let profiles = reader.items(menuIndex, nil).filter { $0.identifier == Self.switchProfileIdentifier }
            guard profiles.count > 1 else { return [] }
            var names: Set<String> = []
            for item in profiles {
                if let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                    names.insert(title)
                }
            }
            return names
        }
        return []
    }
}

extension ChromeProfileMenuNames.MenuReader {
    static func live(processIdentifier: pid_t) -> Self {
        let application = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(application, ChromeProfileMenuNames.messagingTimeoutSeconds)
        let menus: [AXUIElement] = {
            guard let menuBar = Self.element(application, kAXMenuBarAttribute) else { return [] }
            return Self.children(menuBar, limit: nil)
        }()
        return Self(
            menuCount: { menus.count },
            items: { menuIndex, limit in
                // A top-level menu bar item holds one AXMenu whose children are the menu items.
                guard menus.indices.contains(menuIndex),
                      let menu = Self.children(menus[menuIndex], limit: 1).first
                else { return [] }
                return Self.children(menu, limit: limit).map { item in
                    ChromeProfileMenuNames.MenuItem(
                        identifier: Self.string(item, "AXIdentifier"),
                        title: Self.string(item, kAXTitleAttribute))
                }
            })
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private static func children(_ element: AXUIElement, limit: Int?) -> [AXUIElement] {
        var count: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count) == .success,
              count > 0
        else { return [] }
        var values: CFArray?
        let wanted = limit.map { min($0, count) } ?? count
        guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, wanted, &values) ==
            .success,
            let values
        else { return [] }
        return (values as [AnyObject]).compactMap { value in
            CFGetTypeID(value) == AXUIElementGetTypeID() ? unsafeDowncast(value, to: AXUIElement.self) : nil
        }
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
