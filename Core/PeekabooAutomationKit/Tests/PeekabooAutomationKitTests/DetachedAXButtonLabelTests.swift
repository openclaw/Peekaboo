import ApplicationServices
import Foundation
import PeekabooFoundation
import Testing
@testable import PeekabooAutomationKit

struct DetachedAXButtonLabelTests {
    private typealias Worker = DetachedAXObservationWorker

    @Test
    func `generic button takes first nonempty nested text without visiting twice`() {
        let result = self.walk([
            Node("AXButton", label: " Button ", identifier: "permission-button", children: [1, 2, 5]),
            Node("AXStaticText", value: " \n"),
            Node("AXGroup", title: "Container", children: [3, 4]),
            Node("AXStaticText", value: " Allow\n"),
            Node("AXStaticText", value: "Later"),
            Node("AXStaticText", value: "Last"),
        ])
        #expect(result.elements.map(\.id) == ["elem_0", "elem_1", "elem_2", "elem_3", "elem_4", "elem_5"])
        #expect(result.elements.map(\.label) == ["Allow", nil, "Container", "Allow", "Later", "Last"])
        #expect(result.elements.first?.attributes["identifier"] == "permission-button")
        #expect(result.elements.first?.isActionable == true)
        #expect(result.truncationInfo == nil)
    }

    @Test
    func `Only real text names a button across a malformed wrapper and mixed state stays unknown`() throws {
        let result = self.walk([
            Node("AXButton", identifier: "permission-button", children: [1, 2, 4]),
            Node("AXStaticText", value: 2),
            Node("AXStaticText", value: "Invalid", hasPosition: false, children: [3]),
            Node("AXStaticText", value: "Allow"),
            Node("AXCheckBox", value: -1),
        ])

        #expect(result.elements.map(\.id) == ["elem_0", "elem_1", "elem_2", "elem_3"])
        #expect(result.elements.first?.label == "Allow")
        #expect(result.elements.map(\.value) == [nil, "2", "Allow", "-1"])
        let toggle = try #require(result.elements.last)
        #expect(toggle.type == .checkbox)
        #expect(toggle.isSelected == nil)
        #expect(result.truncationInfo?.incompleteAccessibilityRead == true)
    }

    @Test
    func `own text wins and sibling buttons cannot borrow each other's labels`() {
        let result = self.walk([
            Node("AXWindow", children: [1, 3, 4]),
            Node("AXButton", label: "Submit", children: [2]),
            Node("AXStaticText", value: "Other"),
            Node("AXButton", identifier: "try-again-button"),
            Node("AXButton", children: [5]),
            Node("AXStaticText", title: "Allow", value: "Value"),
        ])
        #expect(result.elements.map(\.label) == [nil, "Submit", "Other", "try again", "Allow", "Allow"])
    }

    @Test
    func `only text within three levels qualifies even when deeper text comes first`() {
        let result = self.walk([
            Node("AXButton", children: [1]),
            Node("AXGroup", children: [2]),
            Node("AXGroup", children: [3, 5]),
            Node("AXGroup", children: [4]),
            Node("AXStaticText", value: "Too deep"),
            Node("AXStaticText", value: "Allow"),
        ])
        #expect(result.elements.first?.label == "Allow")
        #expect(result.elements.count == 6)
    }

    @Test
    func `nested buttons use independent depth limits and ignore repeated nodes`() {
        let result = self.walk([
            Node("AXButton", children: [1, 4]),
            Node("AXButton", label: "button", children: [2, 5]),
            Node("AXGroup", children: [3]),
            Node("AXGroup", children: [4]),
            Node("AXStaticText", value: "Inner"),
            Node("AXStaticText", value: "Outer"),
        ])
        #expect(result.elements.map(\.label) == ["Outer", "Inner", nil, nil, "Inner", "Outer"])
    }

    @Test
    func `truncation never reads ahead and keeps text already visited`() {
        let nodes = [
            Node("AXButton", identifier: "try-again-button", children: [1, 2]),
            Node("AXStaticText", value: "Retry"),
            Node("AXStaticText", value: "Later"),
        ]
        let shallow = self.walk(nodes, budget: AXTraversalBudget(maxDepth: 1), expectedReads: [0])
        #expect(shallow.elements.first?.label == "try again")
        #expect(shallow.truncationInfo?.maxDepthReached == true)
        let limited = self.walk(nodes, budget: AXTraversalBudget(maxElementCount: 2), expectedReads: [0, 1])
        #expect(limited.elements.map(\.label) == ["Retry", "Retry"])
        #expect(limited.truncationInfo?.maxElementCountReached == true)
        let clipped = self.walk(nodes, budget: AXTraversalBudget(maxChildrenPerNode: 0), expectedReads: [0])
        #expect(clipped.elements.first?.label == "try again")
        #expect(clipped.truncationInfo?.maxChildrenPerNodeReached == true)
    }

    private func walk(
        _ nodes: [Node],
        budget: AXTraversalBudget = AXTraversalBudget(),
        expectedReads: [Int]? = nil) -> Worker.TraversalState
    {
        let references = nodes.indices.map { AXUIElementCreateApplication(910_100 + pid_t($0)) }
        var descriptorReads: [Int] = []
        var childReads: [Int] = []
        var state = Worker.TraversalState()
        state.readDescriptor = { element, _, _ in
            guard let index = references.firstIndex(where: { CFEqual($0, element) }) else { return .incomplete }
            descriptorReads.append(index)
            return nodes[index].descriptor
        }
        state.readChildren = { element, _ in
            guard let index = references.firstIndex(where: { CFEqual($0, element) }) else {
                return Worker.ChildrenReadResult(elements: [], isIncomplete: true)
            }
            childReads.append(index)
            return Worker.ChildrenReadResult(
                elements: nodes[index].children.map { references[$0] },
                isIncomplete: false)
        }
        state.readActions = { _, _ in [] }
        state.readValueSettable = { _, _, _, _, _ in nil }
        let request = Worker.TraversalRequest(
            depth: 0, deadline: ContinuousClock.now.advanced(by: .seconds(5)), budget: budget, source: nil)
        Worker.process(references[0], request: request, state: &state)
        #expect(descriptorReads == (expectedReads ?? Array(nodes.indices)))
        #expect(childReads == descriptorReads)
        return state
    }

    private struct Node {
        let descriptor: Worker.DescriptorReadResult
        let children: [Int]

        init(
            _ role: String,
            label: String? = nil,
            title: String? = nil,
            value: Any? = nil,
            hasPosition: Bool = true,
            identifier: String? = nil,
            children: [Int] = [])
        {
            self.children = children
            var point = CGPoint(x: 10, y: 20)
            var size = CGSize(width: 100, height: 30)
            var attributes: [String: Any] = [kAXRoleAttribute: role, kAXEnabledAttribute: true]
            if hasPosition {
                attributes[kAXPositionAttribute] = AXValueCreate(.cgPoint, &point)
            }
            attributes[kAXSizeAttribute] = AXValueCreate(.cgSize, &size)
            attributes[kAXTitleAttribute] = title
            attributes["AXLabel"] = label
            attributes[kAXValueAttribute] = value
            attributes[kAXIdentifierAttribute] = identifier
            self.descriptor = Worker.decodeDescriptor(attributes)
        }
    }
}
