import Foundation
import MCP
import PeekabooAutomationKit
import TachikomaMCP
import Testing
@testable import PeekabooAgentRuntime

struct ObservationArgumentTests {
    @Test(arguments: [nil, false, true] as [Bool?])
    func `freshness and limits`(fresh: Bool?) throws {
        var values: [String: Value] = ["max_depth": .int(4), "max_elements": .int(37), "max_children": .int(6)]
        values["fresh"] = fresh.map(Value.bool)
        let arguments = ToolArguments(value: .object(values))
        let see = try SeeRequest(arguments: arguments)
        let inspect = try InspectUIRequest(arguments: arguments)
        let expected = AXTraversalBudget(maxDepth: 4, maxElementCount: 37, maxChildrenPerNode: 6)
        #expect(see.fresh == (fresh ?? false))
        #expect(inspect.fresh == (fresh ?? false))
        #expect(see.traversalBudget == expected)
        #expect(inspect.traversalBudget == expected)
    }

    @Test(arguments: ["max_depth", "max_elements", "max_children"])
    func `invalid limits`(key: String) {
        let zero = ToolArguments(value: .object([key: .int(0)]))
        let message = "Invalid input: \(key) must be a positive integer"
        #expect { try SeeRequest(arguments: zero) } throws: { $0.localizedDescription == message }
        #expect { try InspectUIRequest(arguments: zero) } throws: { $0.localizedDescription == message }

        let fractional = ToolArguments(value: .object([key: .double(1.5)]))
        let error = MCPToolArgumentValueError(key: key, expectation: .integer)
        #expect(throws: error) { try SeeRequest(arguments: fractional) }
        #expect(throws: error) { try InspectUIRequest(arguments: fractional) }
    }

    @Test
    func `freshness precedes ROI and traversal limits`() {
        let invalid = ToolArguments(value: .object([
            "fresh": .string("false"),
            "roi": .string("bad"),
            "max_depth": .int(0),
        ]))
        let message = "Invalid input: fresh must be a boolean"
        #expect { try SeeRequest(arguments: invalid) } throws: { $0.localizedDescription == message }
        #expect { try InspectUIRequest(arguments: invalid) } throws: { $0.localizedDescription == message }

        let invalidROI = ToolArguments(value: .object(["roi": .string("bad"), "max_depth": .int(0)]))
        #expect { try SeeRequest(arguments: invalidROI) } throws: {
            $0.localizedDescription == "Invalid input: roi requires an exact window_id"
        }
    }
}
