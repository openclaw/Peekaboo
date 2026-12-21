import ApplicationServices
@preconcurrency import AXorcist
import Foundation
import Testing
@testable @_spi(Testing) import PeekabooAutomationKit

@MainActor
final class WebFocusFixture {
    static let bounds = CGRect(x: 1, y: 2, width: 300, height: 200)
    static let receipt = ElementDetectionService.ActionableWindowReceipt(
        identity: WindowMutationIdentity(
            windowID: 42,
            ownerProcessIdentifier: 4242,
            ownerProcessStartIdentity: 99,
            capturedBounds: bounds),
        bounds: bounds)

    var presses: [Element] = []
    var collections = 0
    var discoveries = 0
    var onCollection: () -> Void = {}
    var onDiscovery: () -> Void = {}
    var onValidation: () -> Bool = { true }
    var windowID: CGWindowID? = 42
    var pressResult: AXError = .success
    var candidateWindowID: CGWindowID? = 42

    static func node(_ role: String, pid: pid_t = 4242, children: [Element] = []) -> Element {
        Element(
            AXUIElementCreateApplication(pid),
            attributes: ["AXRole": .string(role), "AXRoleDescription": .string(role)],
            children: children,
            actions: [])
    }

    func collect(
        children: [Element] = [node("AXWebArea")],
        siblings: [Element] = [],
        receipt: ElementDetectionService.ActionableWindowReceipt? = receipt,
        deadline: ContinuousClock.Instant = ContinuousClock.now.advanced(by: .seconds(5))) async
    {
        let window = Self.node("AXWindow", children: children)
        let request = ElementCollectionRequest(
            window: window,
            appElement: Self.node("AXApplication", children: [window] + siblings),
            appIsActive: false,
            receipt: receipt,
            includeMenuBarElements: false,
            budget: nil)
        let collector = AXTreeCollector(descriptorReader: { _ in
            self.collections += 1
            self.onCollection()
            return .absent
        })
        let fallback = WebFocusFallback(
            children: { element, strict in
                self.discoveries += 1
                self.onDiscovery()
                return element.children(strict: strict)
            },
            owningWindowID: { $0.role() == "AXWindow" ? self.windowID : self.candidateWindowID },
            validateReceipt: { identity, bounds in
                identity == Self.receipt.identity && bounds == Self.bounds && self.onValidation()
            },
            press: { element in
                self.presses.append(element)
                return self.pressResult
            })
        var map: [String: DetectedElement] = [:]
        _ = await ElementDetectionService.collectElements(
            request,
            deadline: deadline,
            axTreeCollector: collector,
            webFocusFallback: fallback,
            elementIdMap: &map)
    }
}

@MainActor
struct WebFocusFallbackTests {
    @Test
    func `sibling only web area is never searched or pressed`() async {
        let fixture = WebFocusFixture()
        let sibling = WebFocusFixture.node("AXWindow", children: [WebFocusFixture.node("AXWebArea")])
        await fixture.collect(children: [], siblings: [sibling])
        #expect(fixture.discoveries == 1)
        #expect(fixture.presses.isEmpty)
    }

    @Test(arguments: [CGWindowID(43), nil])
    func `foreign or unknown window is refused`(windowID: CGWindowID?) async {
        let fixture = WebFocusFixture()
        fixture.candidateWindowID = windowID
        await fixture.collect()
        #expect(fixture.presses.isEmpty)
    }

    @Test
    func `foreign process is refused even with matching window ID`() async {
        let fixture = WebFocusFixture()
        await fixture.collect(children: [WebFocusFixture.node("AXWebArea", pid: 4243)])
        #expect(fixture.presses.isEmpty)
    }

    @Test
    func `changed root is refused even when candidate matches`() async {
        let fixture = WebFocusFixture()
        fixture.windowID = 43
        await fixture.collect()
        #expect(fixture.presses.isEmpty)
    }

    @Test
    func `ambiguous web areas are refused`() async {
        let fixture = WebFocusFixture()
        await fixture.collect(children: [
            WebFocusFixture.node("AXWebArea", pid: 4243),
            WebFocusFixture.node("AXWebArea"),
        ])
        #expect(fixture.presses.isEmpty)
    }

    @Test
    func `app only resolution requires the original process generation`() {
        let receipt = WebFocusFixture.receipt
        for generation: UInt64? in [nil, 98, 99] {
            let resolved = ElementDetectionService.webFocusReceipt(
                windowID: 42,
                processIdentifier: 4242,
                expectedGeneration: generation,
                bounds: receipt.bounds,
                identity: nil,
                receiptProvider: { $0 == 42 ? receipt.identity : nil })
            #expect(resolved == (generation == 99 ? receipt : nil))
        }
    }

    @Test
    func `mismatched exact receipt is never replaced`() {
        let receipt = WebFocusFixture.receipt
        let resolved = ElementDetectionService.webFocusReceipt(
            windowID: 43,
            processIdentifier: 4242,
            expectedGeneration: 99,
            bounds: receipt.bounds,
            identity: receipt.identity,
            receiptProvider: { _ in
                Issue.record("Must preserve the capture receipt")
                return nil
            })
        #expect(resolved == nil)
    }

    @Test
    func `failed press is never repeated`() async {
        let fixture = WebFocusFixture()
        fixture.pressResult = .cannotComplete
        await fixture.collect()
        #expect(fixture.presses.count == 1)
        #expect(fixture.collections == 1)
    }

    @Test
    func `missing receipt cannot authorize focus`() async {
        let fixture = WebFocusFixture()
        await fixture.collect(receipt: nil)
        #expect(fixture.presses.isEmpty)
    }

    @Test
    func `receipt drift during discovery prevents dispatch`() async {
        let fixture = WebFocusFixture()
        fixture.onDiscovery = { [unowned fixture] in fixture.onValidation = { false } }
        await fixture.collect()
        #expect(fixture.discoveries == 1)
        #expect(fixture.presses.isEmpty)
    }

    @Test
    func `nested web area gets one press and one retry on persistently sparse tree`() async {
        let fixture = WebFocusFixture()
        let group = WebFocusFixture.node("AXGroup", children: [WebFocusFixture.node("AXWebArea")])
        await fixture.collect(children: [group])
        #expect(fixture.presses.map { $0.role() } == ["AXWebArea"])
        #expect(fixture.collections == 2)
    }
}
