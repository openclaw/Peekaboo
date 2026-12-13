import ApplicationServices
import AXorcist
import Foundation
import PeekabooFoundation
import Testing
@testable import PeekabooAutomationKit

@MainActor
@Suite(.serialized)
struct DialogNativePanelTests {
    private let window = Element(AXUIElementCreateApplication(951_001))
    private let group = Element(AXUIElementCreateApplication(951_002))
    private let browser = Element(AXUIElementCreateApplication(951_003))
    private let row = Element(AXUIElementCreateApplication(951_004))
    private let cancel = Element(AXUIElementCreateApplication(951_005))
    private let primary = Element(AXUIElementCreateApplication(951_006))
    private let sheet = Element(AXUIElementCreateApplication(951_007))
    private let list = Element(AXUIElementCreateApplication(951_008))
    private let column = Element(AXUIElementCreateApplication(951_009))
    private let owner = ApplicationProcessIdentity(processIdentifier: 951_001, processStartIdentity: 123)

    @Test
    func `panel disappearance gets a longer observation within the caller deadline`() throws {
        let now = ContinuousClock.now
        let budget = try DialogOperationDeadline.bounded(timeoutSeconds: 1, operationName: "panel fixture")
        #expect(DialogService.disappearanceDeadline(nativePanel: true, now: now, budget: nil) == now + .seconds(2))
        #expect(DialogService.disappearanceDeadline(nativePanel: true, now: now, budget: budget) == budget.deadline)
        #expect(DialogService
            .disappearanceDeadline(nativePanel: false, now: now, budget: nil) == now + .milliseconds(750))
    }

    @Test(arguments: ["open-panel", "save-panel"])
    func `panel discovery skips column entries but checks subsequent controls again on revalidation`(
        identifier: String) async throws
    {
        var readers = DialogDiscoveryReaders()
        let budget = try DialogOperationDeadline.bounded(timeoutSeconds: 5, operationName: "panel fixture")
        var visits: [Element] = []
        var primaryReads = 0
        readers.hierarchyNode = { element, _, deadline in
            #expect(deadline.deadline == budget.deadline)
            visits.append(element)
            switch element {
            case self.window: return self.node("AXWindow", identifier, [self.group])
            case self.group: return self.node("AXSplitGroup", "", [self.browser, self.cancel, self.primary])
            case self.browser: return self.node("AXBrowser", "", [self.column])
            case self.column: return self.node("AXScrollArea", "", [self.list])
            case self.list: return self.node("AXList", "", [self.row])
            case self.row: throw PeekabooError.timeout(operation: "file enumeration", duration: 5)
            default: return self.node("AXButton")
            }
        }
        readers.columnNode = { element, _, deadline in
            #expect(deadline.deadline == budget.deadline)
            #expect(element == self.list)
            visits.append(element)
            return self.node("AXList")
        }
        readers.panelElements = { element, name, _, deadline in
            #expect(deadline.deadline == budget.deadline)
            if element == self.browser, name == "AXColumns" {
                return [self.column]
            }
            if element == self.column, name == "AXContents" {
                return [self.list]
            }
            Issue.record("Unexpected panel lookup")
            return []
        }
        readers.panelIdentifier = { element, _, deadline in
            #expect(deadline.deadline == budget.deadline)
            if element == self.browser {
                return "ColumnView"
            }
            if element == self.cancel {
                return "CancelButton"
            }
            primaryReads += 1
            return primaryReads == 1 ? "OKButton" : "OtherButton"
        }
        let service = DialogService(syntheticInputDriver: SyntheticInputDriver(), discoveryReaders: readers)
        let first = try await service.freshDialogElements(
            in: self.window, owner: self.owner, budget: budget, inspectPanels: true)
        #expect(visits == [self.window, self.group, self.browser, self.column, self.list, self.cancel, self.primary])
        #expect(first.structural == [self.window])
        #expect(first.panels[self.window]?.buttons == [self.cancel, self.primary])
        let hierarchy = try #require(first.panels[self.window]?.hierarchy)
        #expect(hierarchy[DialogAXReadIdentity(element: self.list.underlyingElement)] == [])
        #expect(hierarchy[DialogAXReadIdentity(element: self.browser.underlyingElement)]?.count == 1)
        let changed = try await service.freshDialogElements(
            in: self.window, owner: self.owner, budget: budget, inspectPanels: true)
        #expect(changed.structural.isEmpty)
        #expect(changed.legacy == [self.window])
    }

    @Test(arguments: ["", "prefixNSOpenPanel", "OPEN-PANEL"])
    func `ordinary windows titled Open retain full traversal and cannot become panel actions`(
        identifier: String) async throws
    {
        var readers = DialogDiscoveryReaders()
        readers.hierarchyNode = { element, _, _ in
            switch element {
            case self.window: self.node("AXWindow", identifier, [self.browser])
            case self.browser: self.node("AXBrowser", "", [self.sheet])
            default: self.node("AXSheet")
            }
        }
        let service = DialogService(syntheticInputDriver: SyntheticInputDriver(), discoveryReaders: readers)
        let result = try await service.freshDialogElements(in: self.window, owner: self.owner, inspectPanels: true)
        #expect(result.panels.isEmpty)
        #expect(result.structural == [self.sheet])
    }

    @Test
    func `column browser sheets and sibling sheets remain ambiguous`() async throws {
        var readers = DialogDiscoveryReaders()
        readers.hierarchyNode = { element, _, _ in
            switch element {
            case self.window: return self.node("AXSheet", "save-panel", [self.browser])
            case self.browser: return self.node("AXBrowser", "", [self.group, self.column])
            case self.column: return self.node("AXScrollArea", "", [self.list, self.cancel])
            case self.list: return self.node("AXList", "", [self.sheet, self.row])
            case self.cancel: return self.node("AXList", "", [self.primary])
            case self.row: throw PeekabooError.timeout(operation: "file enumeration", duration: 5)
            default: return self.node("AXSheet")
            }
        }
        readers.columnNode = { element, _, _ in
            #expect(element == self.list)
            return self.node("AXList", "", [self.sheet])
        }
        readers.panelIdentifier = { _, _, _ in "ColumnView" }
        readers.panelElements = { _, name, _, _ in
            name == "AXColumns" ? [self.column] : [self.list]
        }
        let service = DialogService(syntheticInputDriver: SyntheticInputDriver(), discoveryReaders: readers)
        let result = try await service.freshDialogElements(in: self.window, owner: self.owner, inspectPanels: true)
        #expect(result.structural == [self.group, self.sheet, self.primary])
    }

    @Test(arguments: ["AXList", "AXGroup"])
    func `only a declared file list avoids fetching rows and always retains sheets`(role: String) throws {
        let budget = try DialogOperationDeadline.bounded(timeoutSeconds: 1, operationName: "column fixture")
        var reads: [String] = []
        let node = try DialogHierarchyReader.readNode(budget: budget, columnContent: true) { name in
            reads.append(name)
            switch name {
            case "AXRole": return (role as CFString, .success)
            case "AXSheets": return ([self.sheet.underlyingElement] as CFArray, .success)
            case "AXChildren": return ([self.row.underlyingElement] as CFArray, .success)
            default: return (nil, .attributeUnsupported)
            }
        }
        #expect(reads.contains("AXChildren") == (role != "AXList"))
        #expect(node.children.count == (role == "AXList" ? 1 : 2))
        #expect(node.children.first?.element == self.sheet.underlyingElement)
    }

    @Test
    func `only a raw focused sheet alias collapses into its parent receipt`() {
        let focused = (self.sheet, self.sheet)
        let parent = (self.window, self.sheet)
        let distinct = (self.group, self.group)
        let result = DialogService.removingSheetAliases(
            [focused, parent, distinct], window: { $0.0 }, panel: { $0.1 })
        #expect(result.map(\.0) == [self.window, self.group])
        let exact = DialogService.removingSheetAliases([focused], window: { $0.0 }, panel: { $0.1 })
        #expect(exact.map(\.0) == [self.sheet])
    }

    private func node(_ role: String, _ identifier: String = "", _ children: [Element] = []) -> DialogHierarchyNode {
        DialogHierarchyNode(
            evidence: DialogElementEvidence(
                role: role,
                subrole: role == "AXWindow" ? "AXStandardWindow" : "",
                roleDescription: "",
                identifier: identifier,
                title: "Open"),
            children: children)
    }
}
