import PeekabooProtocols
import Testing
@testable import PeekabooAutomationKit

@MainActor
struct LoggingServiceProtocolTests {
    @Test
    func `default levels preserve structured context`() {
        let service = MockLoggingService()
        let logger = service.logger(category: "capture").withCorrelationId("snapshot")
        logger.trace("start", metadata: ["attempt": 1])
        logger.debug("inspect", metadata: ["attempt": 2])
        logger.info("ready", metadata: ["attempt": 3])
        logger.warning("retry", metadata: ["attempt": 4])
        logger.error("failed", metadata: ["attempt": 5])
        logger.critical("stop", metadata: ["attempt": 6], correlationId: "override")

        let entries = service.loggedEntries
        #expect(entries.map(\.level) == [.trace, .debug, .info, .warning, .error, .critical])
        #expect(entries.map(\.message) == ["start", "inspect", "ready", "retry", "failed", "stop"])
        #expect(entries.allSatisfy { $0.category == "capture" })
        #expect(entries.compactMap { $0.metadata["attempt"] as? Int } == Array(1...6))
        #expect(entries.dropLast().allSatisfy { $0.correlationId == "snapshot" })
        #expect(entries.last?.correlationId == "override")
    }
}
