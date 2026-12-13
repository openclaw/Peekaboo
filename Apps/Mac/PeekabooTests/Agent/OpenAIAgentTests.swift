import Foundation
import PeekabooCore
import Testing
@testable import Peekaboo

@Suite(.tags(.ai, .unit), .disabled("Uses full PeekabooServices which may hang"))
@MainActor
struct PeekabooAgentServiceTests {
    let agentService: PeekabooAgentService
    let settings: PeekabooSettings
    let sessionStore: SessionStore
    let agent: PeekabooAgent

    init() throws {
        try self.init {
            let services = PeekabooServices()
            return try (services, PeekabooAgentService(services: services))
        }
    }

    init(makeServices: () throws -> (PeekabooServices, PeekabooAgentService)) throws {
        let (services, agentService) = try makeServices()
        self.agentService = agentService
        self.settings = makeTestSettings()
        self.settings.connectServices(services)
        self.sessionStore = SessionStore()
        self.agent = PeekabooAgent(
            settings: self.settings,
            sessionStore: self.sessionStore,
            services: services)
    }

    @Test
    static func `Agent service initializes correctly`() throws {
        _ = try Self()
    }

    @Test
    func `Agent creates a valid set of tools`() {
        let tools = self.agentService.createAgentTools()
        #expect(!tools.isEmpty)

        #expect(tools.contains { $0.name == "see" })
        #expect(tools.contains { $0.name == "click" })
        #expect(tools.contains { $0.name == "type" })
    }

    @Test
    func `Task execution requires a valid API key`() async {
        self.settings.openAIAPIKey = ""

        await #expect(throws: AgentError.serviceUnavailable) {
            try await agent.executeTask("What time is it?")
        }
    }

    @Test
    func `Dry run mode returns successfully without execution`() async throws {
        self.settings.openAIAPIKey = "sk-test-key"

        _ = try await self.agent.executeTask("Test task")

        let sessions = self.sessionStore.sessions
        #expect(sessions.count == 1)
        #expect(sessions.first?.messages.count == 1)
        #expect(sessions.first?.messages.first?.role == .user)
    }
}

@Test
@MainActor
func `agent service setup propagates failure`() {
    enum SetupError: Error { case expected }
    #expect(throws: SetupError.expected) {
        _ = try PeekabooAgentServiceTests { throw SetupError.expected }
    }
}
