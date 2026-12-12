import ApplicationServices
import struct AXorcist.Element
import Foundation
import PeekabooFoundation
import Testing
@testable import PeekabooAutomationKit

@MainActor
struct DialogServiceGoToFolderSheetTests {
    @Test
    func `sheet attaching on the third panel read resolves its retained field`() async throws {
        let field = GoToFolderSheetFixture.element(role: "AXTextField", identifier: "PathTextField")
        let sheet = GoToFolderSheetFixture.element(role: "AXSheet", identifier: "GoToWindow", children: [field])
        let fixture = try GoToFolderSheetFixture()
        fixture.children = { [panel = fixture.panel] element, read in
            element == panel ? (read >= 3 ? [sheet] : []) : element.children() ?? []
        }

        let resolved = try await fixture.service().resolveFileNavigationSheet(
            fixture.execution, settleTimeout: .milliseconds(300), pollInterval: .milliseconds(5))

        #expect(resolved.dialog == sheet)
        #expect(resolved.field == field)
        #expect(fixture.panelReads >= 3)
        #expect(fixture.deadlines.allSatisfy { $0 == fixture.deadlines.first })
    }

    @Test
    func `missing sheet waits before refusing`() async throws {
        let fixture = try GoToFolderSheetFixture()
        do {
            _ = try await fixture.service().resolveFileNavigationSheet(
                fixture.execution, settleTimeout: .milliseconds(300), pollInterval: .milliseconds(5))
            Issue.record("Expected missing sheet refusal")
        } catch let failure as DesktopActionFailure {
            #expect(failure.message == "Go to Folder did not expose one sheet within the retained file panel.")
        }
        #expect(fixture.panelReads > 1)
    }

    @Test
    func `multiple sheets refuse without polling`() async throws {
        let fixture = try GoToFolderSheetFixture(children: [
            GoToFolderSheetFixture.element(role: "AXSheet"),
            GoToFolderSheetFixture.element(role: "AXSheet"),
        ])
        do {
            _ = try await fixture.service().resolveFileNavigationSheet(
                fixture.execution, settleTimeout: .milliseconds(300), pollInterval: .milliseconds(5))
            Issue.record("Expected ambiguous sheet refusal")
        } catch let failure as DesktopActionFailure {
            #expect(failure.message == "Go to Folder did not expose one sheet within the retained file panel.")
        }
        #expect(fixture.panelReads == 1)
    }

    @Test
    func `sheet with a delayed text field resolves after polling`() async throws {
        let field = GoToFolderSheetFixture.element(role: "AXTextField", identifier: "PathTextField")
        let sheet = GoToFolderSheetFixture.element(role: "AXSheet", identifier: "GoToWindow")
        let fixture = try GoToFolderSheetFixture(children: [sheet])
        fixture.children = { element, read in
            element == sheet ? (read >= 4 ? [field] : []) : element.children() ?? []
        }

        let resolved = try await fixture.service().resolveFileNavigationSheet(
            fixture.execution, settleTimeout: .milliseconds(300), pollInterval: .milliseconds(5))

        #expect(resolved.dialog == sheet)
        #expect(resolved.field == field)
        #expect(fixture.panelReads > 1)
    }

    @Test
    func `missing text field waits before refusing with its original message`() async throws {
        let fixture = try GoToFolderSheetFixture(children: [
            GoToFolderSheetFixture.element(role: "AXSheet", identifier: "GoToWindow"),
        ])
        do {
            _ = try await fixture.service().resolveFileNavigationSheet(
                fixture.execution, settleTimeout: .milliseconds(300), pollInterval: .milliseconds(5))
            Issue.record("Expected missing field refusal")
        } catch let failure as DesktopActionFailure {
            #expect(failure.message == "Go to Folder did not expose one enabled text field.")
        }
        #expect(fixture.panelReads > 1)
    }

    @Test
    func `multiple enabled text fields refuse without polling`() async throws {
        let sheet = GoToFolderSheetFixture.element(role: "AXSheet", identifier: "GoToWindow", children: [
            GoToFolderSheetFixture.element(role: "AXTextField", identifier: "PathTextField"),
            GoToFolderSheetFixture.element(role: "AXTextField"),
        ])
        let fixture = try GoToFolderSheetFixture(children: [sheet])
        do {
            _ = try await fixture.service().resolveFileNavigationSheet(
                fixture.execution, settleTimeout: .milliseconds(300), pollInterval: .milliseconds(5))
            Issue.record("Expected ambiguous field refusal")
        } catch let failure as DesktopActionFailure {
            #expect(failure.message == "Go to Folder did not expose one enabled text field.")
        }
        #expect(fixture.panelReads == 1)
    }

    @Test
    func `operation deadline expires unchanged while waiting for a sheet`() async throws {
        let fixture = try GoToFolderSheetFixture()
        let budget = try DialogOperationDeadline.bounded(timeoutSeconds: 0.03, operationName: "sheet test")
        do {
            _ = try await DialogOperationDeadline.$current.withValue(budget) {
                try await fixture.service().resolveFileNavigationSheet(
                    fixture.execution, settleTimeout: .milliseconds(300), pollInterval: .milliseconds(5))
            }
            Issue.record("Expected operation timeout")
        } catch let PeekabooError.timeout(message) {
            guard case let .timeout(expectedMessage) = budget.timeoutError else {
                Issue.record("Expected timeout budget error")
                return
            }
            #expect(message == expectedMessage)
        }
        #expect(fixture.deadlines.allSatisfy { $0 == budget.deadline })
    }

    @Test
    func `close wait tolerates present and unreadable before absent`() async throws {
        let field = GoToFolderSheetFixture.element(role: "AXTextField", identifier: "PathTextField")
        let sheet = GoToFolderSheetFixture.element(role: "AXSheet", identifier: "GoToWindow", children: [field])
        let fixture = try GoToFolderSheetFixture(children: [sheet])
        let sequence: [DialogService.DialogPresence] = [.present, .unreadable, .absent]
        var reads = 0

        try await fixture.service().waitForFileNavigationSheetToClose(
            .init(dialog: sheet, field: field),
            execution: fixture.execution,
            timeout: .milliseconds(300),
            pollInterval: .milliseconds(5),
            presence: { retained, panel in
                #expect(retained == sheet)
                #expect(panel == fixture.panel)
                let result = sequence[min(reads, sequence.count - 1)]
                reads += 1
                return result
            })

        #expect(reads == 3)
    }

    @Test
    func `close wait refuses a sheet that remains present`() async throws {
        let field = GoToFolderSheetFixture.element(role: "AXTextField", identifier: "PathTextField")
        let sheet = GoToFolderSheetFixture.element(role: "AXSheet", identifier: "GoToWindow", children: [field])
        let fixture = try GoToFolderSheetFixture(children: [sheet])
        var reads = 0
        do {
            try await fixture.service().waitForFileNavigationSheetToClose(
                .init(dialog: sheet, field: field),
                execution: fixture.execution,
                timeout: .milliseconds(300),
                pollInterval: .milliseconds(5),
                presence: { _, _ in
                    reads += 1
                    return .present
                })
            Issue.record("Expected sheet close refusal")
        } catch let failure as DesktopActionFailure {
            #expect(failure.message == "Go to Folder did not close after committing the requested path.")
        }
        #expect(reads > 1)
    }
}

@MainActor
private final class GoToFolderSheetFixture {
    let panel: Element
    let execution: DialogService.FileExecution
    var reads: [Element: Int] = [:]
    var deadlines: [ContinuousClock.Instant] = []
    var children: (Element, Int) -> [Element] = { element, _ in element.children() ?? [] }

    var panelReads: Int {
        self.reads[self.panel, default: 0]
    }

    init(children: [Element] = []) throws {
        self.panel = Self.element(role: "AXSheet", identifier: "save-panel", children: children)
        self.execution = try Self.makeExecution(panel: self.panel)
    }

    func service() -> DialogService {
        var readers = DialogDiscoveryReaders()
        readers.hierarchyNode = { element, owner, budget in
            #expect(owner == self.execution.target.identity.processIdentity)
            self.deadlines.append(budget.deadline)
            self.reads[element, default: 0] += 1
            return DialogHierarchyNode(
                evidence: DialogElementClassifier.evidence(for: element),
                children: self.children(element, self.reads[element, default: 0]))
        }
        return DialogService(syntheticInputDriver: ClickRecordingSyntheticInputDriver(), discoveryReaders: readers)
    }

    private static var nextElementIdentifier: Int32 = -2_000_000

    static func element(role: String, identifier: String = "", children: [Element] = []) -> Element {
        self.nextElementIdentifier -= 1
        return Element(
            AXUIElementCreateApplication(self.nextElementIdentifier),
            attributes: [
                "AXRole": .string(role), "AXSubrole": .string(""), "AXIdentifier": .string(identifier),
                "AXRoleDescription": .string(""), "AXTitle": .string(""), "AXValue": .string(""),
                "AXDescription": .string(""), "AXEnabled": .bool(true),
            ],
            children: children,
            actions: [])
    }

    private static func makeExecution(panel: Element) throws -> DialogService.FileExecution {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = try UIAutomationTarget.ExactWindow(identity: WindowMutationIdentity(
            windowID: 700,
            ownerProcessIdentifier: 42,
            ownerProcessStartIdentity: 9001,
            capturedBounds: bounds), bounds: bounds)
        let window = ServiceWindowInfo(
            windowID: 700, title: "Fixture", bounds: bounds, index: 0, mutationIdentity: target.identity)
        let proof = try WindowSelectorResolutionProof.make(
            selection: .title("Fixture"), candidates: [window], selected: window,
            processIdentity: target.identity.processIdentity)
        let evidence = try ResolvedDialogTargetEvidence(
            target: target,
            application: ServiceApplicationInfo(
                processIdentifier: 42,
                processStartIdentity: 9001,
                bundleIdentifier: "dev.peekaboo.fixture",
                name: "Fixture"),
            window: window,
            windowResolutionProof: proof)
        return try DialogService.FileExecution(
            request: DialogFileExecutionRequest(target: DialogTargetSelector(processIdentifier: 42, windowID: 700)),
            resolution: .init(
                element: panel,
                dialogIdentifier: "save-panel",
                foundVia: "fixture",
                target: target,
                window: Self.element(role: "AXWindow"),
                resolvedTarget: evidence))
    }
}
