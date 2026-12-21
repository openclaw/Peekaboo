import Foundation
import Testing

@Suite(.tags(.safe))
struct ExternalCommandRunnerTests {
    private static let environment = ["PEEKABOO_CLI_PATH": "/usr/bin/perl"]
    private static let payloadSize = 1024 * 1024

    private static func arguments(for stream: String) -> [String] {
        let script = """
        alarm 10;
        print STDOUT ('o' x \(self.payloadSize)), 'OUT' unless $ARGV[0] eq 'stderr';
        print STDERR ('e' x \(self.payloadSize)), 'ERR' unless $ARGV[0] eq 'stdout';
        exit 23;
        """
        return ["-e", script, stream]
    }

    @Test(arguments: ["stdout", "stderr", "both"])
    func `Captures large output`(stream: String) throws {
        let start = ContinuousClock.now
        let result = try ExternalCommandRunner.runPeekabooCLI(
            Self.arguments(for: stream),
            allowedExitCodes: [23],
            environment: Self.environment
        )

        #expect(start.duration(to: .now) < .seconds(10))
        #expect(result.exitStatus == 23)
        Self.expectOutput(result.stdout, marker: "OUT", present: stream != "stderr")
        Self.expectOutput(result.stderr, marker: "ERR", present: stream != "stdout")
    }

    @Test
    func `Rejected exit preserves output and arguments`() throws {
        let arguments = Self.arguments(for: "both")
        do {
            try ExternalCommandRunner.runPeekabooCLI(arguments, environment: Self.environment)
            Issue.record("Expected the nonzero exit to be rejected")
        } catch let error as CommandExecutionError {
            #expect(error.status == 23)
            #expect(error.arguments == ["peekaboo"] + arguments)
            Self.expectOutput(error.stdout, marker: "OUT")
            Self.expectOutput(error.stderr, marker: "ERR")
        }
    }

    private static func expectOutput(_ output: String, marker: String, present: Bool = true) {
        guard present else {
            #expect(output.isEmpty)
            return
        }
        #expect(output.utf8.count == self.payloadSize + marker.utf8.count)
        let suffix = output.suffix(marker.count)
        #expect(suffix == marker)
    }
}
