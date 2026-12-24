import PeekabooFoundation
import Testing
@testable import PeekabooAutomationKit

@MainActor
struct MenuSelectionAmbiguityTests {
    @Test
    func `named selector reports duplicate paths across menu branches`() {
        let structure = self.structure(menus: [
            Menu(title: "File", items: [self.item("Close", path: "File > Close")]),
            Menu(title: "Window", items: [self.item("Close", path: "Window > Close")]),
        ])

        let resolution = MenuService.namedMenuPaths(
            itemName: "Close",
            in: structure,
            maxDepth: 8,
            maxChildren: 100)

        #expect(resolution.paths == ["File > Close", "Window > Close"])
        #expect(!resolution.exhausted)
    }

    @Test
    func `named selector keeps one unique nested path`() {
        let structure = self.structure(menus: [
            Menu(title: "File", items: [
                MenuItem(
                    title: "Recent",
                    submenu: [self.item("Fixture", path: "File > Recent > Fixture")],
                    path: "File > Recent"),
            ]),
        ])

        let resolution = MenuService.namedMenuPaths(
            itemName: "Fixture",
            in: structure,
            maxDepth: 8,
            maxChildren: 100)

        #expect(resolution.paths == ["File > Recent > Fixture"])
    }

    @Test
    func `named selector refuses a boundary match when budget can hide duplicate`() {
        let structure = self.structure(menus: [
            Menu(title: "File", items: [
                self.item("Close", path: "File > Close"),
                self.item("Other", path: "File > Other"),
                self.item("Close", path: "File > Close"),
            ]),
        ])

        let resolution = MenuService.namedMenuPaths(
            itemName: "Close",
            in: structure,
            maxDepth: 8,
            maxChildren: 2)

        #expect(resolution.paths == ["File > Close"])
        #expect(resolution.exhausted)
        do {
            _ = try MenuService.resolvedNamedMenuPath(
                itemName: "Close",
                applicationName: "Fixture",
                resolution: resolution)
            Issue.record("Expected budget-exhausted name resolution to refuse before dispatch")
        } catch let failure as DesktopActionFailure {
            #expect(failure.outcome.state == .refused)
            #expect(failure.outcome.refusalReason == .invalidRequest)
            #expect(failure.outcome.dispatchState == .none)
            #expect(failure.outcome.retrySafety == .safe)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func `named selector matches an ellipsis title`() {
        let structure = self.structure(menus: [
            Menu(title: "File", items: [self.item("Save…", path: "File > Save…")]),
        ])

        let resolution = MenuService.namedMenuPaths(
            itemName: "Save",
            in: structure,
            maxDepth: 8,
            maxChildren: 100)

        #expect(resolution.paths == ["File > Save…"])
        #expect(!resolution.exhausted)
    }

    @Test
    func `named selector matches a three-dot title`() {
        let structure = self.structure(menus: [
            Menu(title: "File", items: [self.item("Save...", path: "File > Save...")]),
        ])

        let resolution = MenuService.namedMenuPaths(
            itemName: "Save",
            in: structure,
            maxDepth: 8,
            maxChildren: 100)

        #expect(resolution.paths == ["File > Save..."])
    }

    @Test
    func `named selector does not treat Save As as Save`() {
        let structure = self.structure(menus: [
            Menu(title: "File", items: [
                self.item("Save…", path: "File > Save…"),
                MenuItem(title: "---", isSeparator: true, path: "File > ---"),
                self.item("Save As…", path: "File > Save As…"),
            ]),
        ])

        let resolution = MenuService.namedMenuPaths(
            itemName: "Save",
            in: structure,
            maxDepth: 8,
            maxChildren: 100)

        #expect(resolution.paths == ["File > Save…"])
        #expect(!resolution.exhausted)
    }

    @Test
    func `later exact name wins over normalized siblings and other branches`() throws {
        let structure = self.structure(menus: [
            Menu(title: "Tools", items: [self.item("Save…", path: "Tools > Save…")]),
            Menu(title: "File", items: [
                self.item("Save...", path: "File > Save..."),
                self.item("Save", path: "File > Save"),
            ]),
        ])
        let resolution = MenuService.namedMenuPaths(
            itemName: "Save", in: structure, maxDepth: 8, maxChildren: 100)

        #expect(try MenuService.resolvedNamedMenuPath(
            itemName: "Save", applicationName: "Fixture", resolution: resolution) == ["File", "Save"])
        #expect(MenuService.menuItemMatchIndexes(
            named: "Save", candidateTitles: [["Save..."], ["Save"]]) == [1])
    }

    @Test
    func `normalized collisions report every usable path before dispatch`() {
        let titles = ["Open…", "Open...", "&Open"]
        let structure = self.structure(menus: [
            Menu(title: "File", items: titles.map { self.item($0, path: "File > \($0)") }),
        ])
        let resolution = MenuService.namedMenuPaths(
            itemName: "open", in: structure, maxDepth: 8, maxChildren: 100)

        #expect(resolution.paths == titles.map { "File > \($0)" })
        do {
            _ = try MenuService.resolvedNamedMenuPath(
                itemName: "open", applicationName: "Fixture", resolution: resolution)
            Issue.record("Expected ambiguity before dispatch")
        } catch let failure as DesktopActionFailure {
            #expect(failure.outcome.state == .refused)
            #expect(failure.outcome.dispatchState == .none)
            #expect(failure.outcome.retrySafety == .safe)
            for (index, title) in titles.enumerated() {
                #expect(failure.hint?.contains("File > \(title)") == true)
                #expect(MenuService.menuItemMatchIndexes(
                    named: title, candidateTitles: titles.map { [$0] }) == [index])
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func `named lookup preserves literal titles that cannot be copied as paths`() throws {
        let structure = self.structure(menus: [
            Menu(title: "A > B", items: [self.item(" Open… ", path: "A > B >  Open… ")]),
        ])
        let result = MenuService.namedMenuPaths(itemName: "Open", in: structure, maxDepth: 8, maxChildren: 100)
        #expect(result.suggestions.isEmpty)
        #expect(try MenuService.resolvedNamedMenuPath(
            itemName: "Open", applicationName: "Fixture", resolution: result) == ["A > B", " Open… "])
    }

    @Test
    func `a separator cannot make a real item with a dash title ambiguous`() throws {
        let structure = self.structure(menus: [
            Menu(title: "File", items: [
                MenuItem(title: "---", isSeparator: true, path: "File > ---"),
                self.item("---", path: "File > ---"),
            ]),
        ])
        let result = MenuService.namedMenuPaths(itemName: "---", in: structure, maxDepth: 8, maxChildren: 100)
        #expect(try MenuService.resolvedNamedMenuPath(
            itemName: "---", applicationName: "Fixture", resolution: result) == ["File", "---"])
    }

    @Test
    func `duplicate or disabled paths are never suggested`() {
        let duplicate = self.item("Open…", path: "File > Open…")
        let structure = self.structure(menus: [
            Menu(title: "File", items: [duplicate, duplicate]),
            Menu(title: "Tools", items: [MenuItem(title: "Open...", isEnabled: false, path: "Tools > Open...")]),
            Menu(title: "Window", items: [self.item("Open...", path: "Window > Open...")]),
        ])
        let resolution = MenuService.namedMenuPaths(
            itemName: "Open", in: structure, maxDepth: 8, maxChildren: 100)
        #expect(resolution.paths.count == 4)
        #expect(resolution.suggestions == ["Window > Open..."])
    }

    @Test
    func `explicit paths prefer the displayed title and retain value aliases`() {
        let titles = [["First", "Open…"], ["Open…"], ["Other", "Print…"]]
        #expect(MenuService.menuItemMatchIndexes(named: "Open…", candidateTitles: titles) == [1])
        #expect(MenuService.menuItemMatchIndexes(named: "Print", candidateTitles: titles) == [2])
        #expect(MenuService.menuItemMatchIndexes(named: "Open", candidateTitles: [["Open"], ["Open"]]) == [0, 1])
    }

    @Test
    func `normalized fallback needs a complete scan but an existing exact match still works`() throws {
        let structure = self.structure(menus: [
            Menu(title: "File", items: [self.item("Open…", path: "File > Open…")]),
        ])
        let fallback = MenuService.namedMenuPaths(
            itemName: "Open", in: structure, maxDepth: 8, maxChildren: 100, truncated: true)
        #expect(fallback.matches.isEmpty)
        #expect(fallback.suggestions.isEmpty)
        #expect(throws: DesktopActionFailure.self) {
            try MenuService.resolvedNamedMenuPath(itemName: "Open", applicationName: "Fixture", resolution: fallback)
        }
        let exact = MenuService.namedMenuPaths(
            itemName: "Open…", in: structure, maxDepth: 8, maxChildren: 100, truncated: true)
        #expect(try MenuService.resolvedNamedMenuPath(
            itemName: "Open…", applicationName: "Fixture", resolution: exact) == ["File", "Open…"])
    }

    @Test
    func `a unique child of indistinguishable parents refuses before opening the menu`() {
        let structure = self.structure(menus: [
            Menu(title: "File", items: [
                MenuItem(
                    title: "Export",
                    submenu: [self.item("PDF…", path: "File > Export > PDF…")],
                    path: "File > Export"),
                self.item("Export", path: "File > Export"),
            ]),
        ])
        let result = MenuService.namedMenuPaths(itemName: "PDF", in: structure, maxDepth: 8, maxChildren: 100)
        #expect(result.suggestions.isEmpty)
        #expect(throws: DesktopActionFailure.self) {
            try MenuService.resolvedNamedMenuPath(itemName: "PDF", applicationName: "Fixture", resolution: result)
        }
    }

    @Test
    func `explicit path level reports duplicate normalized sibling matches`() {
        let matches = MenuService.menuItemMatchIndexes(
            named: "Open…",
            candidateTitles: [["Open"], ["Open..."], ["Close"]])

        #expect(matches == [0, 1])
    }

    private func structure(menus: [Menu]) -> MenuStructure {
        MenuStructure(
            application: ServiceApplicationInfo(
                processIdentifier: 42,
                processStartIdentity: 99,
                bundleIdentifier: "dev.peekaboo.fixture",
                name: "Fixture"),
            menus: menus)
    }

    private func item(_ title: String, path: String) -> MenuItem {
        MenuItem(title: title, path: path)
    }
}
