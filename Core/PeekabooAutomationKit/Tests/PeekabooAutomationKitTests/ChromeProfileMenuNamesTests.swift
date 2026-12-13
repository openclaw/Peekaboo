import Testing
@testable import PeekabooAutomationKit

struct ChromeProfileMenuNamesTests {
    private struct Item {
        let identifier: String?
        var title: String?
    }

    private static let profileID = "switchToProfileFromMenu:"

    private final class FakeMenus {
        let menus: [[Item]]
        var requests: [(menu: Int, limit: Int?)] = []
        init(_ menus: [[Item]]) {
            self.menus = menus
        }

        func names() -> Set<String> {
            ChromeProfileMenuNames.names(
                in: self.menus.indices,
                items: { index, limit in
                    self.requests.append((index, limit))
                    let items = self.menus[index]
                    return limit.map { Array(items.prefix($0)) } ?? items
                },
                identifier: \.identifier,
                title: \.title)
        }
    }

    private static func profile(_ title: String) -> Item {
        Item(identifier: self.profileID, title: title)
    }

    private static let profilesMenu: [Item] = [
        Self.profile("Bojan"),
        Self.profile("Ines (Ines Valmont)"),
        Self.profile("Work \u{2013} Client"),
        Item(identifier: nil, title: ""),
        Item(identifier: "editProfile:", title: "Edit…"),
        Item(identifier: "newProfile:", title: "Add Profile…"),
    ]

    private static let historyMenu: [Item] = (0..<50).map { Item(identifier: nil, title: "Page \($0)") }

    @Test
    func `every profile item title is reported and other items are ignored`() {
        let menus = FakeMenus([Self.historyMenu, Self.profilesMenu])
        #expect(menus.names() == [
            "Bojan", "Ines (Ines Valmont)", "Work \u{2013} Client",
        ])
    }

    @Test
    func `only the profiles menu is read in full`() {
        let menus = FakeMenus([Self.historyMenu, Self.historyMenu, Self.profilesMenu])
        _ = menus.names()
        #expect(menus.requests.map(\.menu) == [0, 1, 2, 2])
        #expect(menus.requests.map(\.limit) == [4, 4, 4, nil])
    }

    @Test
    func `a single profile reports no names`() {
        let menus = FakeMenus([[Self.profile("Bojan"), Item(identifier: "newProfile:", title: "Add Profile…")]])
        #expect(menus.names().isEmpty)
    }

    @Test
    func `items without the switch identifier are not profiles`() {
        let menus = FakeMenus([[
            Item(identifier: "editProfile:", title: "Bojan"),
            Item(identifier: nil, title: "Work"),
            Item(identifier: "newProfile:", title: "Add Profile…"),
        ]])
        #expect(menus.names().isEmpty)
    }

    @Test
    func `blank titles are skipped`() {
        let menus = FakeMenus([[Self.profile("  "), Self.profile("Personal"), Item(identifier: Self.profileID)]])
        #expect(menus.names() == ["Personal"])
    }

    @Test
    func `no menus or no profiles menu report no names`() {
        #expect(FakeMenus([]).names().isEmpty)
        #expect(FakeMenus([Self.historyMenu]).names().isEmpty)
    }

    @Test
    func `an invalid process reports no names`() {
        #expect(ChromeProfileMenuNames.current(processIdentifier: 0).isEmpty)
        #expect(ChromeProfileMenuNames.current(processIdentifier: -1).isEmpty)
    }
}
