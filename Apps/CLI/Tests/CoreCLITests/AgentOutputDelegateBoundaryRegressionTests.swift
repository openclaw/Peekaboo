import Foundation
import PeekabooCore
import Testing
@testable import PeekabooCLI

@Suite(.serialized)
@MainActor
struct AgentOutputDelegateBoundaryRegressionTests {
    @Test
    func `New arguments respect the three-change limit and duplicate updates are silent`() async throws {
        let delegate = AgentOutputDelegate(outputMode: .minimal, jsonOutput: false, task: "test")
        delegate.lastToolArguments["click"] = [:]
        let arguments = #"{"one":1,"two":2,"three":3,"four":4}"#
        let output = try await captureStandardOutputText {
            delegate.agentDidEmitEvent(.toolCallUpdated(name: "click", arguments: arguments))
            delegate.agentDidEmitEvent(.toolCallUpdated(name: "click", arguments: arguments))
        }
        #expect(output.filter { $0 == "+" }.count == 3)
        #expect(output.filter { $0 == "↻" }.count == 1)
    }

    @Test(arguments: [
        #"{"success":false,"error":"Agent execution was cancelled","cancelled":true}"#,
        #"{"error":"Legacy communication failure"}"#,
    ])
    func `Failed communication completion is never rendered as success`(_ result: String) async throws {
        let delegate = AgentOutputDelegate(outputMode: .verbose, jsonOutput: false, task: "test")

        let output = try await captureStandardOutputText {
            delegate.agentDidEmitEvent(.toolCallCompleted(name: "need_info", result: result))
        }

        #expect(output.contains("Error:"))
        #expect(!output.contains("Need Info completed"))
    }

    @Test
    func `Null error communication completion remains successful`() async throws {
        let delegate = AgentOutputDelegate(outputMode: .verbose, jsonOutput: false, task: "test")

        let output = try await captureStandardOutputText {
            delegate.agentDidEmitEvent(.toolCallCompleted(name: "need_info", result: #"{"error":null}"#))
        }

        #expect(output.contains("Need Info completed"))
        #expect(!output.contains("Error:"))
    }
}
