import ApplicationServices
import AXorcist
import Foundation
import Testing
@_spi(Testing) @testable import PeekabooAutomationKit

@MainActor
struct MenuNodeReaderTests {
    private let app = ServiceApplicationInfo(processIdentifier: -1, bundleIdentifier: "test.menu", name: "Fixture")

    @Test
    func `one batch per node preserves the complete scalar menu tree`() throws {
        let fixture = MenuFixture()
        let service = MenuService()
        var budget = MenuTraversalBudget(limits: service.traversalLimits)
        let menus = service.collectMenus(from: fixture.root, appInfo: self.app, budget: &budget, reader: fixture.reader)
        #expect(fixture.batches.count == 13)
        #expect(fixture.singles == 0)
        #expect(menus.map(\.title) == ["File", "Edit"])
        #expect(menus.map(\.isEnabled) == [true, false])
        let file = try #require(menus.first)
        try #require(file.items.map(\.title) == ["Open", "---", "Recent", "Open"])
        let open = file.items[0]
        #expect(open.isChecked)
        #expect(open.keyboardShortcut?.displayString == "⌘⇧⌥⌃O")
        #expect(open.keyboardShortcut?.key == "o")
        #expect(file.items[1].isSeparator)
        #expect(file.items[1].path == "File > ---")
        let document = try #require(file.items[2].submenu.first)
        #expect(document.path == "File > Recent > Document")
        #expect(document.ownerName == self.app.name)
        #expect(document.bundleIdentifier == self.app.bundleIdentifier)
        #expect(!document.isEnabled)
        #expect(document.keyboardShortcut == nil)
        let resolution = MenuService.namedMenuPaths(
            itemName: "Open", in: MenuStructure(application: self.app, menus: menus), maxDepth: 8, maxChildren: 500)
        #expect(resolution.paths.count == 2)

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let expected = try encoder.encode(menus)
        for shortBatch in [false, true] {
            let scalar = MenuFixture()
            var reader = scalar.reader
            reader.copyAttributes = { _, _ in shortBatch ? [NSNull()] : nil }
            var scalarBudget = MenuTraversalBudget(limits: service.traversalLimits)
            let result = service.collectMenus(
                from: scalar.root, appInfo: self.app, budget: &scalarBudget, reader: reader)
            #expect(try encoder.encode(result) == expected)
            #expect(scalar.singles == 252)
            #expect(scalarBudget.visitedChildren == budget.visitedChildren)
        }
    }

    @Test
    func `partial listing checks the selected branch including value-only duplicate labels`() throws {
        let fixture = MenuFixture()
        var budget = MenuTraversalBudget(limits: .init(maxDepth: 8, maxChildren: 3, timeBudget: 3))
        let menus = MenuService().collectMenus(
            from: fixture.root, appInfo: self.app, budget: &budget, reader: fixture.reader)
        #expect(menus.first?.items.map(\.title) == ["Open"])
        #expect(budget.wasTruncated)
        var resolution = MenuService.namedMenuPaths(
            itemName: "Open",
            in: MenuStructure(application: self.app, menus: menus),
            maxDepth: 8,
            maxChildren: 500,
            truncated: true)
        #expect(resolution.suggestions == ["File > Open"])
        try resolution.verifyPaths(
            in: fixture.root,
            reader: fixture.reader,
            limits: .init(maxDepth: 8, maxChildren: 3, timeBudget: 3))
        #expect(resolution.hasAmbiguousPath)
        #expect(resolution.suggestions.isEmpty)
        let verifier = MenuNodeReader.PathVerifier(reader: fixture.reader, limits: .from(policy: .balanced))
        #expect(try verifier.status(in: fixture.root, path: ["File", "Recent"]) == .available)
        #expect(fixture.batches.suffix(7).allSatisfy { !$0.contains("AXChildren") })
        let reads = fixture.batches.count
        #expect(try verifier.status(in: fixture.root, path: ["File", "Open"]) == .ambiguous)
        #expect(fixture.batches.count == reads)
        #expect(try verifier.status(in: fixture.root, path: ["File", "Recent", "Document"]) == .unavailable)
    }

    @Test
    func `a readable duplicate label survives a failed role read while separators never match`() throws {
        let fixture = MenuFixture()
        var reader = fixture.reader
        let copy = reader.copyAttributes
        let duplicate = Element(AXUIElementCreateApplication(-10))
        var error = AXError.cannotComplete
        let failed = try #require(AXValueCreate(.axError, &error))
        reader.copyAttributes = { element, names in
            guard var values = copy(element, names) else { return nil }
            if element == duplicate, let index = names.firstIndex(of: "AXRole") {
                values[index] = failed
            }
            return values
        }
        reader.copyAttribute = { _, _ in (.cannotComplete, nil) }
        let verifier = MenuNodeReader.PathVerifier(reader: reader, limits: nil)
        #expect(try verifier.status(in: fixture.root, path: ["File", "Open"]) == .ambiguous)
        let separator = Element(AXUIElementCreateApplication(-6))
        #expect(reader.read(separator, as: .leaf).candidateTitles.isEmpty)
    }

    @Test
    func `an inconclusive branch check cannot veto a previously valid exact click`() throws {
        let fixture = MenuFixture()
        let item = MenuItem(title: "Print", path: "File > Print")
        let structure = MenuStructure(application: self.app, menus: [Menu(title: "File", items: [item])])
        var resolution = MenuService.namedMenuPaths(
            itemName: "Print",
            in: structure,
            maxDepth: 8,
            maxChildren: 500,
            truncated: true)
        try resolution.verifyPaths(in: fixture.root, reader: fixture.reader)
        #expect(resolution.suggestions.isEmpty)
        #expect(try MenuService.resolvedNamedMenuPath(
            itemName: "Print",
            applicationName: "Fixture",
            resolution: resolution) == ["File", "Print"])
    }

    @Test
    func `an unlisted menu with children makes fallback unsafe`() {
        let fixture = MenuFixture()
        var reader = fixture.reader
        let copy = reader.copyAttributes
        reader.copyAttributes = { element, names in
            copy(element, names)?.map { ($0 as? String) == "File" ? NSNull() : $0 }
        }
        var incomplete = false
        reader.onIncompleteRead = { incomplete = true }
        var budget = MenuTraversalBudget(limits: .init(maxDepth: 8, maxChildren: 500, timeBudget: 3))
        let menus = MenuService().collectMenus(
            from: fixture.root, appInfo: self.app, budget: &budget, reader: reader)
        #expect(menus.map(\.title) == ["Edit"])
        #expect(incomplete)
    }

    @Test
    func `partial scan shares a verification budget across suggestions`() throws {
        let fixture = MenuFixture()
        let verifier = MenuNodeReader.PathVerifier(
            reader: fixture.reader,
            limits: .init(maxDepth: 8, maxChildren: 3, timeBudget: 3))
        for title in ["Open", "Recent"] {
            #expect(try verifier.status(in: fixture.root, path: ["File", title]) == .unavailable)
        }
        #expect(fixture.batches.count == 3)
    }

    @Test
    func `known duplicate paths need no extra Accessibility reads`() throws {
        let fixture = MenuFixture()
        let item = MenuItem(title: "Open", path: "File > Open")
        let structure = MenuStructure(application: self.app, menus: [Menu(title: "File", items: [item, item])])
        var resolution = MenuService.namedMenuPaths(
            itemName: "Open",
            in: structure,
            maxDepth: 8,
            maxChildren: 500,
            truncated: true)
        try resolution.verifyPaths(in: fixture.root, reader: fixture.reader)
        #expect(resolution.suggestions.isEmpty)
        #expect(fixture.batches.isEmpty)
    }

    @Test
    func `multiple submenu containers prevent a copied path from being suggested`() throws {
        let fixture = MenuFixture(duplicateContainer: true)
        var incomplete = false
        var reader = fixture.reader
        reader.onIncompleteRead = { incomplete = true }
        let children = [-4, -8].map { Element(AXUIElementCreateApplication($0)) }
        #expect(!reader.menuItems(in: children).isEmpty)
        #expect(fixture.batches.count == 1)
        #expect(incomplete)
        let verifier = MenuNodeReader.PathVerifier(reader: fixture.reader, limits: .from(policy: .balanced))
        #expect(try verifier.status(in: fixture.root, path: ["File", "Recent"]) == .ambiguous)
    }

    @Test
    func `depth and visit limits stop reads before the next branch`() throws {
        let fixture = MenuFixture()
        var budget = MenuTraversalBudget(limits: .init(maxDepth: 2, maxChildren: 5, timeBudget: 3))
        var reader = fixture.reader
        var incomplete = false
        reader.onIncompleteRead = { incomplete = true }
        let menus = MenuService().collectMenus(
            from: fixture.root, appInfo: self.app, budget: &budget, reader: reader)
        #expect(incomplete)
        #expect(budget.visitedChildren == 5)
        #expect(budget.wasTruncated)
        #expect(menus.count == 1)
        let file = try #require(menus.first)
        #expect(file.items.map(\.title) == ["Open", "---", "Recent"])
        #expect(file.items.last?.submenu.isEmpty == true)
        #expect(fixture.batches.count == 6)
        #expect(fixture.batches.suffix(3).allSatisfy { !$0.contains("AXChildren") })
    }

    @Test
    func `failed reads of children and labels make a scan incomplete`() {
        let element = Element(AXUIElementCreateApplication(-1))
        var incomplete = false
        var reader = MenuNodeReader(copyAttributes: { _, _ in nil }, copyAttribute: { _, name in
            name == "AXChildren" ? (.cannotComplete, nil) : (.attributeUnsupported, nil)
        })
        reader.onIncompleteRead = { incomplete = true }
        _ = reader.read(element, as: .container)
        #expect(incomplete)
        incomplete = false
        reader.copyAttribute = { _, name in
            name == "AXContents" ? (.failure, nil) : (.attributeUnsupported, nil)
        }
        _ = reader.read(element, as: .container)
        #expect(incomplete)
        incomplete = false
        reader.copyAttribute = { _, _ in (.attributeUnsupported, nil) }
        _ = reader.read(element, as: .item)
        #expect(!incomplete)
        reader.copyAttribute = { _, name in
            name == "AXTitle" ? (.failure, nil) : (.attributeUnsupported, nil)
        }
        _ = reader.read(element, as: .leaf)
        #expect(incomplete)
        incomplete = false
        reader.copyAttribute = { _, name in
            name == "AXValue" ? (.failure, nil) : (.attributeUnsupported, nil)
        }
        _ = reader.read(element, as: .item)
        #expect(incomplete)
    }

    @Test
    func `a failed enabled read makes a path inconclusive without hiding its title`() {
        var reader = MenuNodeReader(copyAttributes: { _, _ in nil }, copyAttribute: { _, name in
            switch name {
            case "AXTitle": (.success, "Open" as NSString)
            case "AXEnabled": (.cannotComplete, nil)
            default: (.attributeUnsupported, nil)
            }
        })
        var incomplete = false
        reader.onIncompleteRead = { incomplete = true }
        let node = reader.read(Element(AXUIElementCreateApplication(-1)), as: .leaf)
        #expect(incomplete)
        #expect(node.incomplete)
        #expect(node.candidateTitles == ["Open"])
    }

    @Test
    func `sparse and failed fields leave later slots intact`() throws {
        var error = AXError.cannotComplete
        let failed = try #require(AXValueCreate(.axError, &error))
        var retries: [String] = []
        let reader = MenuNodeReader(copyAttributes: { _, names in
            names.map { name -> AnyObject in
                switch name {
                case "AXTitle", "AXEnabled": failed
                case "AXValue": NSAttributedString(string: "Save")
                case "AXMenuItemCmdChar": "s" as NSString
                case "AXMenuItemCmdModifiers": NSNumber(value: 0)
                default: NSNull()
                }
            }
        }, copyAttribute: { _, name in
            retries.append(name)
            return name == "AXEnabled" ? (.success, NSNumber(value: false)) : (.cannotComplete, nil)
        })
        let node = reader.read(Element(AXUIElementCreateApplication(-1)), as: .item)
        #expect(node.title == nil)
        #expect(node.valueLabel == "Save")
        #expect(node.incomplete)
        #expect(node.candidateTitles == ["Save"])
        #expect(!node.isEnabled)
        #expect(retries == ["AXTitle", "AXEnabled"])
        #expect(node.commandCharacter == "s")
        #expect(node.commandModifiers == 0)
        #expect(node.children.isEmpty)
    }
}

@MainActor
private final class MenuFixture {
    let root = Element(AXUIElementCreateApplication(-1))
    var batches: [[String]] = []
    var singles = 0
    private var attributes: [Element: [String: AnyObject]] = [:]

    init(duplicateContainer: Bool = false) {
        let file = AXUIElementCreateApplication(-2)
        let edit = AXUIElementCreateApplication(-3)
        let menu = AXUIElementCreateApplication(-4)
        let open = AXUIElementCreateApplication(-5)
        let separator = AXUIElementCreateApplication(-6)
        let recent = AXUIElementCreateApplication(-7)
        let submenu = AXUIElementCreateApplication(-8)
        let document = AXUIElementCreateApplication(-9)
        let duplicate = AXUIElementCreateApplication(-10)
        let number = AXUIElementCreateApplication(-11)
        let boolean = AXUIElementCreateApplication(-12)
        let empty = AXUIElementCreateApplication(-13)
        self.attributes = [
            self.root: ["AXChildren": [file] as NSArray, "AXVisibleChildren": [file, edit] as NSArray],
            Element(file): [
                "AXTitle": "File" as NSString,
                "AXContents": (duplicateContainer ? [menu, submenu] : [menu]) as NSArray,
            ],
            Element(edit): ["AXTitle": "Edit" as NSString, "AXEnabled": NSNumber(value: false)],
            Element(menu): [
                "AXRole": "AXMenu" as NSString,
                "AXChildren": [open, separator] as NSArray,
                "AXVisibleChildren": [separator, recent] as NSArray,
                "AXTabs": [open, duplicate, number, boolean, empty] as NSArray,
            ],
            Element(open): [
                "AXTitle": NSAttributedString(string: "Open"), "AXValue": NSNumber(value: true),
                "AXMenuItemCmdChar": "o" as NSString, "AXMenuItemCmdModifiers": NSNumber(value: 7),
            ],
            Element(separator): ["AXRole": "AXSeparatorMenuItem" as NSString, "AXTitle": "Ignored" as NSString],
            Element(recent): [
                "AXTitle": "Recent" as NSString, "AXValue": "Ignored" as NSString,
                "AXChildrenInNavigationOrder": [submenu] as NSArray,
            ],
            Element(submenu): ["AXRole": "AXMenu" as NSString, "AXChildren": [document] as NSArray],
            Element(document): [
                "AXValue": NSAttributedString(string: "Document"), "AXEnabled": NSNumber(value: false),
                "AXMenuItemCmdChar": "d" as NSString,
            ],
            Element(duplicate): ["AXValue": "Open" as NSString],
            Element(number): ["AXValue": NSNumber(value: 7)],
            Element(boolean): ["AXValue": NSNumber(value: true)],
            Element(empty): ["AXTitle": "" as NSString, "AXValue": "Ignored" as NSString],
        ]
    }

    var reader: MenuNodeReader {
        var error = AXError.attributeUnsupported
        let missing = AXValueCreate(.axError, &error)!
        return MenuNodeReader(copyAttributes: { element, names in
            self.batches.append(names)
            return names.map { self.attributes[element]?[$0] ?? missing }
        }, copyAttribute: { element, name in
            self.singles += 1
            return (.success, self.attributes[element]?[name])
        })
    }
}
