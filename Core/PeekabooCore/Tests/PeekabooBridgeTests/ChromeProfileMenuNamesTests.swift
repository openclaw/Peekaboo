import Testing
@testable import PeekabooBridge

struct ChromeProfileMenuNamesTests {
    private typealias Item = ChromeProfileMenuNames.MenuItem
    private static let profileID = ChromeProfileMenuNames.switchProfileIdentifier

    /// A reader over fixed menus that records every request it serves.
    private final class FakeMenus {
        let menus: [[Item]]
        var requests: [(menu: Int, limit: Int?)] = []
        init(_ menus: [[Item]]) { self.menus = menus }

        var reader: ChromeProfileMenuNames.MenuReader {
            ChromeProfileMenuNames.MenuReader(
                menuCount: { self.menus.count },
                items: { index, limit in
                    self.requests.append((index, limit))
                    let items = self.menus[index]
                    return limit.map { Array(items.prefix($0)) } ?? items
                })
        }
    }

    private static func profile(_ title: String) -> Item { Item(identifier: Self.profileID, title: title) }

    /// Chrome 158 (en-GB, macOS 27.2) lists its profiles this way, followed by Edit and Add items.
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
        #expect(ChromeProfileMenuNames.names(reader: menus.reader) == [
            "Bojan", "Ines (Ines Valmont)", "Work \u{2013} Client",
        ])
    }

    /// Large menus are probed only by their leading items; only the Profiles menu is read in full.
    @Test
    func `only the profiles menu is read in full`() {
        let menus = FakeMenus([Self.historyMenu, Self.historyMenu, Self.profilesMenu])
        _ = ChromeProfileMenuNames.names(reader: menus.reader)
        let probe = ChromeProfileMenuNames.leadingItemProbeCount
        #expect(menus.requests.map(\.menu) == [0, 1, 2, 2])
        #expect(menus.requests.map(\.limit) == [probe, probe, probe, nil])
    }

    /// Chromium adds no profile decoration with a single profile.
    @Test
    func `a single profile reports no names`() {
        let menus = FakeMenus([[Self.profile("Bojan"), Item(identifier: "newProfile:", title: "Add Profile…")]])
        #expect(ChromeProfileMenuNames.names(reader: menus.reader).isEmpty)
    }

    /// The identifier, not the localized text, marks a profile item.
    @Test
    func `items without the switch identifier are not profiles`() {
        let menus = FakeMenus([[
            Item(identifier: "editProfile:", title: "Bojan"),
            Item(identifier: nil, title: "Work"),
            Item(identifier: "newProfile:", title: "Add Profile…"),
        ]])
        #expect(ChromeProfileMenuNames.names(reader: menus.reader).isEmpty)
    }

    /// Two profiles with blank titles still mean a decorated title, but give nothing to match.
    @Test
    func `blank titles are skipped`() {
        let menus = FakeMenus([[Self.profile("  "), Self.profile("Personal"), Item(identifier: Self.profileID)]])
        #expect(ChromeProfileMenuNames.names(reader: menus.reader) == ["Personal"])
    }

    @Test
    func `no menus or no profiles menu report no names`() {
        #expect(ChromeProfileMenuNames.names(reader: FakeMenus([]).reader).isEmpty)
        #expect(ChromeProfileMenuNames.names(reader: FakeMenus([Self.historyMenu]).reader).isEmpty)
    }

    @Test
    func `an invalid process reports no names`() {
        #expect(ChromeProfileMenuNames.current(processIdentifier: 0).isEmpty)
        #expect(ChromeProfileMenuNames.current(processIdentifier: -1).isEmpty)
    }
}
