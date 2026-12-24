import AppKit
import AXorcist
import CoreGraphics
import Foundation
import PeekabooFoundation

@MainActor
extension MenuService {
    public func listMenus(for appIdentifier: String) async throws -> MenuStructure {
        if let cached = menuCache[appIdentifier], cached.expiresAt > Date() {
            return cached.structure
        }

        let appInfo = try await applicationService.findApplication(identifier: appIdentifier)
        let structure = try self.readMenus(for: appInfo).structure
        menuCache[appIdentifier] = (expiresAt: Date().addingTimeInterval(cacheTTL), structure: structure)
        return structure
    }

    func readMenus(for appInfo: ServiceApplicationInfo) throws
        -> (structure: MenuStructure, truncated: Bool, menuBar: Element?)
    {
        #if DEBUG
        if let observedMenusForTesting {
            return (MenuStructure(application: appInfo, menus: observedMenusForTesting), false, nil)
        }
        #endif
        guard let runningApp = NSRunningApplication(processIdentifier: appInfo.processIdentifier) else {
            throw NotFoundError.application(appInfo.name)
        }
        let appElement = AXApp(runningApp).element

        let menuBar = try self.menuBar(for: appElement, appInfo: appInfo)
        var budget = MenuTraversalBudget(limits: traversalLimits)
        var incomplete = false
        var reader = MenuNodeReader()
        reader.onIncompleteRead = { incomplete = true }
        let menus = self.collectMenus(from: menuBar, appInfo: appInfo, budget: &budget, reader: reader)
        return (MenuStructure(application: appInfo, menus: menus), budget.wasTruncated || incomplete, menuBar)
    }

    public func listFrontmostMenus() async throws -> MenuStructure {
        let frontmostApp = try await applicationService.getFrontmostApplication()
        return try await self.listMenus(for: frontmostApp.bundleIdentifier ?? frontmostApp.name)
    }

    private func menuBar(for appElement: Element, appInfo: ServiceApplicationInfo) throws -> Element {
        guard let menuBar = appElement.menuBarWithTimeout(timeout: 2.0) else {
            var context = ErrorContext()
            context.add("application", appInfo.name)
            throw NotFoundError(
                code: .menuNotFound,
                userMessage: "Menu bar not found for application '\(appInfo.name)'",
                context: context.build())
        }
        return menuBar
    }

    func collectMenus(
        from menuBar: Element,
        appInfo: ServiceApplicationInfo,
        budget: inout MenuTraversalBudget,
        reader: MenuNodeReader = .init()) -> [Menu]
    {
        var menus: [Menu] = []
        for element in reader.read(menuBar, as: .container).children {
            guard budget.allowVisit(depth: 1, logger: self.logger, context: "<menu>") else { break }
            let menu = reader.read(element, as: .barItem)
            guard let title = menu.title else {
                if !menu.children.isEmpty {
                    reader.onIncompleteRead()
                }
                continue
            }
            guard budget.allowVisit(depth: 1, logger: self.logger, context: title) else { break }

            let items = self.extractMenuItems(
                from: reader.menuItems(in: menu.children),
                depth: 2,
                parentPath: title,
                application: appInfo,
                budget: &budget,
                reader: reader)
            menus.append(Menu(
                title: title,
                bundleIdentifier: appInfo.bundleIdentifier,
                ownerName: appInfo.name,
                items: items,
                isEnabled: menu.isEnabled))
        }
        return menus
    }

    private func extractMenuItems(
        from elements: [Element],
        depth: Int,
        parentPath: String,
        application: ServiceApplicationInfo,
        budget: inout MenuTraversalBudget,
        reader: MenuNodeReader) -> [MenuItem]
    {
        var items: [MenuItem] = []
        for element in elements {
            guard budget.allowVisit(depth: depth, logger: self.logger, context: parentPath) else { break }
            let atLimit = depth >= budget.limits.maxDepth
            if atLimit {
                reader.onIncompleteRead()
            }
            let node = reader.read(element, as: atLimit ? .leaf : .item)
            if node.role == "AXSeparatorMenuItem" {
                items.append(MenuItem(
                    title: "---",
                    bundleIdentifier: application.bundleIdentifier,
                    ownerName: application.name,
                    isSeparator: true,
                    path: "\(parentPath) > ---"))
                continue
            }
            guard let title = node.candidateTitles.first, !title.isEmpty else {
                if !node.children.isEmpty {
                    reader.onIncompleteRead()
                }
                continue
            }

            let path = "\(parentPath) > \(title)"
            let submenu = self.extractMenuItems(
                from: reader.menuItems(in: node.children),
                depth: depth + 1,
                parentPath: path,
                application: application,
                budget: &budget,
                reader: reader)
            items.append(MenuItem(
                title: title,
                bundleIdentifier: application.bundleIdentifier,
                ownerName: application.name,
                keyboardShortcut: self.extractKeyboardShortcut(from: node),
                isEnabled: node.isEnabled,
                isChecked: node.isChecked,
                submenu: submenu,
                path: path))
        }
        return items
    }

    private func extractKeyboardShortcut(from node: MenuNodeReader.Node) -> KeyboardShortcut? {
        guard let cmdChar = node.commandCharacter, let modifiers = node.commandModifiers else { return nil }
        return self.formatKeyboardShortcut(cmdChar: cmdChar, modifiers: modifiers)
    }

    private func formatKeyboardShortcut(cmdChar: String, modifiers: Int) -> KeyboardShortcut {
        var modifierSet: Set<String> = []
        var displayParts: [String] = []

        if modifiers & (1 << 3) == 0 {
            modifierSet.insert("cmd")
            displayParts.append("⌘")
        }
        if modifiers & (1 << 0) != 0 {
            modifierSet.insert("shift")
            displayParts.append("⇧")
        }
        if modifiers & (1 << 1) != 0 {
            modifierSet.insert("option")
            displayParts.append("⌥")
        }
        if modifiers & (1 << 2) != 0 {
            modifierSet.insert("ctrl")
            displayParts.append("⌃")
        }

        displayParts.append(cmdChar.uppercased())

        return KeyboardShortcut(
            modifiers: modifierSet,
            key: cmdChar,
            displayString: displayParts.joined())
    }
}
