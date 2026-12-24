import AppKit
import AXorcist
import Foundation
import PeekabooFoundation

struct NamedMenuPathSearch {
    let itemName: String
    let normalizedItemName: String?
    let maxDepth: Int
    let truncated: Bool
    var remaining: Int
    var matches: [[String]] = []
    var paths: [String] {
        self.matches.map { $0.joined(separator: " > ") }
    }

    var suggestions: [String] = []
    var hasAmbiguousPath = false

    var exhausted: Bool {
        self.remaining == 0 || (self.truncated && self.matches.isEmpty)
    }

    mutating func collect(in menus: [Menu]) {
        let counts = Dictionary(grouping: menus, by: \.title)
        for menu in menus {
            guard self.remaining > 0 else { break }
            self.collect(
                in: menu.items,
                parent: [menu.title],
                unique: counts[menu.title]?.count == 1,
                enabled: menu.isEnabled)
        }
    }

    private mutating func collect(in items: [MenuItem], parent: [String], unique: Bool, enabled: Bool) {
        guard self.remaining > 0, parent.count < self.maxDepth else { return }
        let counts = Dictionary(grouping: items.filter { !$0.isSeparator }, by: \.title)
        for item in items {
            guard self.remaining > 0 else { return }
            self.remaining -= 1
            guard !item.isSeparator else { continue }
            let path = parent + [item.title]
            let uniquePath = unique && counts[item.title]?.count == 1
            let enabledPath = enabled && item.isEnabled
            if self.matchesTitle(item.title) {
                self.matches.append(path)
                if !uniquePath {
                    self.hasAmbiguousPath = true
                } else if enabledPath, path.allSatisfy(Self.isPathComponent) {
                    self.suggestions.append(path.joined(separator: " > "))
                }
            }
            if !item.submenu.isEmpty {
                self.collect(in: item.submenu, parent: path, unique: uniquePath, enabled: enabledPath)
            }
        }
    }

    @MainActor
    mutating func verifyPaths(
        in menuBar: Element,
        reader: MenuNodeReader = .init(),
        limits: MenuTraversalLimits = .from(policy: .balanced)) throws
    {
        let needsSelection = self.matches.count == 1 && !self.hasAmbiguousPath && !self.exhausted
        let verifier = MenuNodeReader.PathVerifier(reader: reader, limits: needsSelection ? nil : limits)
        var remaining = Set(self.suggestions)
        for path in self.matches {
            let text = path.joined(separator: " > ")
            guard needsSelection || remaining.remove(text) != nil else { continue }
            let status = try verifier.status(in: menuBar, path: path)
            if status == .ambiguous {
                self.hasAmbiguousPath = true
            }
            if status != .available {
                self.suggestions.removeAll { $0 == text }
            }
        }
    }

    private func matchesTitle(_ title: String) -> Bool {
        guard let normalizedItemName else { return title == self.itemName }
        return titlesMatch(candidate: title, target: self.itemName, normalizedTarget: normalizedItemName)
    }

    private static func isPathComponent(_ title: String) -> Bool {
        !title.isEmpty && !title.contains(">") && !title.contains(where: \.isNewline) && title == title
            .trimmingCharacters(in: .whitespaces)
    }
}

@MainActor
extension MenuService {
    public func clickMenuItem(app: String, itemPath: String) async throws {
        _ = try await self.clickMenuItemActionResult(app: app, itemPath: itemPath)
    }

    public func clickMenuItemActionResult(
        app: String,
        itemPath: String) async throws -> UIAutomationActionResult<Void>
    {
        let appInfo = try await applicationService.findApplication(identifier: app)
        guard let processIdentity = appInfo.processIdentity else {
            throw PeekabooError.commandFailed(
                "Could not capture a stable process-generation identity for \(appInfo.name)")
        }
        return try await self.clickMenuItemActionResult(request: MenuItemActionRequest(
            appIdentifier: "PID:\(processIdentity.processIdentifier)",
            itemPath: itemPath,
            expectedIdentity: processIdentity))
    }

    public func clickMenuItemActionResult(
        request: MenuItemActionRequest) async throws -> UIAutomationActionResult<Void>
    {
        let appInfo = try await applicationService.findApplication(identifier: request.appIdentifier)
        try Self.validateResolvedApplication(
            appInfo,
            expectedIdentity: request.expectedIdentity,
            operation: "menu item click")
        return try await self.withPinnedMenuFailureAttribution(processIdentity: request.expectedIdentity) {
            try await self.operationLaneCoordinator.run(scope: .process(request.expectedIdentity), access: .write) {
                let delivery = Self.menuActionDelivery(mode: request.deliveryMode)
                return try await self.performMenuItemClick(
                    appInfo: appInfo,
                    processIdentity: request.expectedIdentity,
                    itemPath: request.itemPath,
                    delivery: delivery)
            }
        }
    }

    public func clickMenuItemByName(app: String, itemName: String) async throws {
        _ = try await self.clickMenuItemByNameActionResult(app: app, itemName: itemName)
    }

    public func clickMenuItemByNameActionResult(
        app: String,
        itemName: String) async throws -> UIAutomationActionResult<Void>
    {
        let appInfo = try await applicationService.findApplication(identifier: app)
        guard let processIdentity = appInfo.processIdentity else {
            throw PeekabooError.commandFailed(
                "Could not capture a stable process-generation identity for \(appInfo.name)")
        }
        return try await self.clickMenuItemByNameActionResult(request: MenuItemByNameActionRequest(
            appIdentifier: "PID:\(processIdentity.processIdentifier)",
            itemName: itemName,
            expectedIdentity: processIdentity))
    }

    public func clickMenuItemByNameActionResult(
        request: MenuItemByNameActionRequest) async throws -> UIAutomationActionResult<Void>
    {
        let appInfo = try await applicationService.findApplication(identifier: request.appIdentifier)
        try Self.validateResolvedApplication(
            appInfo,
            expectedIdentity: request.expectedIdentity,
            operation: "named menu item click")
        return try await self.withPinnedMenuFailureAttribution(processIdentity: request.expectedIdentity) {
            try await self.operationLaneCoordinator.run(scope: .process(request.expectedIdentity), access: .write) {
                let observation = try self.readMenus(for: appInfo)
                var resolution = Self.namedMenuPaths(
                    itemName: request.itemName,
                    in: observation.structure,
                    maxDepth: self.traversalLimits.maxDepth,
                    maxChildren: self.traversalLimits.maxChildren,
                    truncated: observation.truncated)
                if observation.truncated, let menuBar = observation.menuBar {
                    try resolution.verifyPaths(in: menuBar, limits: self.traversalLimits)
                }
                let itemPath = try Self.resolvedNamedMenuPath(
                    itemName: request.itemName,
                    applicationName: appInfo.name,
                    resolution: resolution)
                let delivery = Self.menuActionDelivery(mode: request.deliveryMode)
                return try await self.performMenuItemClick(
                    appInfo: appInfo,
                    processIdentity: request.expectedIdentity,
                    itemPath: itemPath.joined(separator: " > "),
                    delivery: delivery,
                    namedComponents: itemPath)
            }
        }
    }

    static func resolvedNamedMenuPath(
        itemName: String,
        applicationName: String,
        resolution: NamedMenuPathSearch) throws -> [String]
    {
        if resolution.truncated, resolution.matches.isEmpty {
            throw DesktopActionFailure.preDispatchRefusal(
                reason: .invalidRequest,
                message: "Could not check all menu titles for '\(itemName)' in application '\(applicationName)'.",
                hint: "Check the menu and use an exact title or explicit path.")
        }
        guard resolution.matches.count <= 1, !resolution.hasAmbiguousPath else {
            let paths = resolution.suggestions.joined(separator: "\n")
            let hint = paths.isEmpty
                ? "Choose the item manually. No available path uniquely identifies it."
                : "Use a full path with --path or the MCP path parameter.\n\(paths)"
            throw DesktopActionFailure.preDispatchRefusal(
                reason: .invalidRequest,
                message: "Menu item '\(itemName)' is ambiguous in application '\(applicationName)'.",
                hint: hint)
        }
        guard let itemPath = resolution.matches.first else {
            var context = ErrorContext()
            context.add("application", applicationName)
            context.add("item", itemName)
            if resolution.exhausted {
                context.add("limit", "menu traversal budget reached")
            }
            throw NotFoundError(
                code: .menuNotFound,
                userMessage: "Menu item '\(itemName)' not found in application '\(applicationName)'",
                context: context.build())
        }
        guard !resolution.exhausted else {
            throw DesktopActionFailure.preDispatchRefusal(
                reason: .invalidRequest,
                message: "Menu item '\(itemName)' was found in application '\(applicationName)', but its " +
                    "uniqueness could not be verified within the traversal budget.",
                hint: "Use one explicit menu path instead of a name-only selector.")
        }
        return itemPath
    }

    func withPinnedMenuFailureAttribution<Result>(
        processIdentity: ApplicationProcessIdentity,
        operation: () async throws -> Result) async throws -> Result
    {
        do {
            return try await operation()
        } catch let failure as DesktopActionFailure {
            throw failure.attributed(to: processIdentity.actionTargetReceipt)
        }
    }

    static func validateResolvedApplication(
        _ application: ServiceApplicationInfo,
        expectedIdentity: ApplicationProcessIdentity,
        operation: String) throws
    {
        guard application.processIdentity == expectedIdentity else {
            throw DesktopActionFailure.preDispatchRefusal(
                reason: .targetUnavailable,
                message: "Application PID \(expectedIdentity.processIdentifier) changed generation " +
                    "before \(operation).",
                hint: "Refresh the application menu before retrying.")
        }
    }

    private func performMenuItemClick(
        appInfo: ServiceApplicationInfo,
        processIdentity: ApplicationProcessIdentity,
        itemPath: String,
        delivery: DesktopActionOutcome.Delivery,
        namedComponents: [String]? = nil) async throws -> UIAutomationActionResult<Void>
    {
        let pathComponents = namedComponents ?? itemPath
            .split(separator: ">")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .map { String($0) }

        guard !pathComponents.isEmpty else {
            throw PeekabooError.invalidInput("Menu path is empty")
        }

        guard pathComponents.count <= traversalLimits.maxDepth else {
            throw PeekabooError.invalidInput(
                "Menu path depth \(pathComponents.count) exceeds limit \(traversalLimits.maxDepth)")
        }

        guard let runningApp = NSRunningApplication(processIdentifier: appInfo.processIdentifier) else {
            throw NotFoundError.application(appInfo.name)
        }
        let appElement = AXApp(runningApp).element

        guard let menuBar = appElement.menuBar() else {
            var context = ErrorContext()
            context.add("application", appInfo.name)
            throw NotFoundError(
                code: .menuNotFound,
                userMessage: "Menu bar not found for application '\(appInfo.name)'",
                context: context.build())
        }

        var traversalContext = MenuTraversalContext(
            menuPath: [],
            fullPath: itemPath,
            appInfo: appInfo,
            processIdentity: processIdentity,
            delivery: delivery,
            budget: MenuTraversalBudget(limits: traversalLimits))

        do {
            _ = try await self.walkMenuPath(
                startingElement: menuBar,
                components: pathComponents,
                context: &traversalContext)
            try Task.checkCancellation()
        } catch let failure as DesktopActionFailure {
            throw failure
        } catch is CancellationError {
            try Self.rethrowMenuCancellation(
                submittedUnitCount: traversalContext.submittedUnitCount,
                itemPath: itemPath,
                delivery: delivery)
        } catch {
            guard traversalContext.submittedUnitCount > 0 else { throw error }
            throw DesktopActionFailure.partial(
                delivery: delivery,
                unitCount: Self.menuDispatchUnitCount(traversalContext.submittedUnitCount),
                message: "Menu traversal stopped after part of '\(itemPath)' was dispatched.",
                hint: "Observe or dismiss the open application menu before retrying.",
                causeDescription: error.localizedDescription)
        }
        let units = Self.menuDispatchUnitCount(traversalContext.submittedUnitCount)
        let outcome: DesktopActionOutcome = traversalContext.itemMarkChanged
            ? .confirmedChange(delivery: delivery, unitCount: units)
            : .dispatchedUnverified(delivery: delivery, evidence: .deliveryAccepted, unitCount: units)
        return try UIAutomationActionResult(
            payload: (),
            outcome: outcome,
            targetIdentity: DesktopTargetIdentity(processIdentity: processIdentity))
    }

    static func namedMenuPaths(
        itemName: String,
        in structure: MenuStructure,
        maxDepth: Int,
        maxChildren: Int,
        truncated: Bool = false) -> NamedMenuPathSearch
    {
        func search(normalized: String?) -> NamedMenuPathSearch {
            var search = NamedMenuPathSearch(
                itemName: itemName,
                normalizedItemName: normalized,
                maxDepth: maxDepth,
                truncated: truncated,
                remaining: maxChildren)
            search.collect(in: structure.menus)
            return search
        }

        let exact = search(normalized: nil)
        guard exact.matches.isEmpty, !exact.exhausted, let normalized = normalizedMenuTitle(itemName) else {
            return exact
        }
        return search(normalized: normalized)
    }
}
