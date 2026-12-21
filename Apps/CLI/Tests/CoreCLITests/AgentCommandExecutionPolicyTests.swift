import Commander
import Foundation
import PeekabooAgentRuntimeTestSupport
import PeekabooCore
import Testing
@testable import PeekabooAgentRuntime
@testable import PeekabooCLI

@Suite(AuthorityTestIsolation())
@MainActor
struct AgentCommandExecutionPolicyTests {
    @Test(arguments: [false, true])
    func `all Agent invocation forms bind temporary clipboard independently of foreground`(foreground: Bool) throws {
        let flags = ["--allow-temporary-clipboard"] + (foreground ? ["--allow-foreground"] : [])
        let shorthand = try AgentCommand.parse(["Paste a synthetic fragment"] + flags)
        let run = try AgentRunSubcommand.parse(["Paste a synthetic fragment"] + flags)
        let chat = try AgentChatSubcommand.parse(flags)
        let resume = try AgentResumeSubcommand.parse(flags)
        var commands = [shorthand]
        for options in [run.options, chat.options, resume.options] {
            var command = AgentCommand()
            options.apply(to: &command)
            commands.append(command)
        }
        for command in commands {
            #expect(command.allowTemporaryClipboard)
            #expect(command.toolExecutionAuthority.temporaryClipboardPasteGranted)
            #expect(command.toolExecutionAuthority.basePolicy == (foreground ? .foregroundAllowed : .backgroundOnly))
        }
    }

    @Test
    @MainActor
    func `CLI cannot add a temporary clipboard maximum on resume`() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-cli-clipboard-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = try AgentSessionManager(sessionDirectory: directory)
        let service = try AuthorityTestSupport.agent(services: AuthorityTestSupport.services(), sessionManager: manager)
        let session = Self.session(id: "background", policy: .backgroundOnly)
        try manager.saveSession(session)
        var command = AgentCommand()
        command.resumeSession = session.id
        command.allowTemporaryClipboard = true
        await #expect(throws: ExitCode.self) { try await command.requireRequestedSession(service) }
    }

    @Test
    func `Agent defaults to background-only and requires explicit foreground opt-in`() throws {
        let defaultCommand = try AgentCommand.parse(["Inspect TextEdit"])
        #expect(defaultCommand.allowForeground == false)
        #expect(defaultCommand.toolExecutionAuthority == .backgroundOnly)

        let foregroundCommand = try AgentCommand.parse(["Inspect TextEdit", "--allow-foreground"])
        #expect(foregroundCommand.allowForeground == true)
        #expect(foregroundCommand.toolExecutionAuthority.basePolicy == .foregroundAllowed)
    }

    @Test
    func `foreground opt-in remains independent from shell authority`() throws {
        let command = try AgentCommand.parse(["Use the foreground", "--allow-foreground"])
        let shellResponse = command.toolExecutionAuthority.rejection(
            toolName: "shell",
            arguments: .init(raw: ["command": "/usr/bin/osascript -e ignored"])
        )

        #expect(shellResponse?.isError == true)
    }

    @Test
    @MainActor
    func `CLI resume cannot broaden a background-only session`() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-cli-policy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = try AgentSessionManager(sessionDirectory: directory)
        let service = try AuthorityTestSupport.agent(services: AuthorityTestSupport.services(), sessionManager: manager)
        let session = Self.session(id: "background", policy: .backgroundOnly)
        try manager.saveSession(session)

        var command = AgentCommand()
        command.resumeSession = session.id
        command.allowForeground = true

        await #expect(throws: ExitCode.self) {
            try await command.requireRequestedSession(service)
        }
    }

    @Test
    @MainActor
    func `CLI resume defaults a stored foreground session back to background`() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-cli-policy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = try AgentSessionManager(sessionDirectory: directory)
        let service = try AuthorityTestSupport.agent(services: AuthorityTestSupport.services(), sessionManager: manager)
        let session = Self.session(id: "foreground", policy: .foregroundAllowed)
        try manager.saveSession(session)

        var command = AgentCommand()
        command.resumeSession = session.id
        command.allowForeground = false
        let resolved = try await command.requireRequestedSession(service)
        #expect(resolved?.id == session.id)
        #expect(command.toolExecutionAuthority == .backgroundOnly)
    }

    @Test
    func `human session output keeps the full copyable ID task status and policy`() {
        let command = AgentCommand()
        let session = AgentSessionInfo(
            id: "12345678-1234-1234-1234-123456789abc",
            task: "Inspect\nTextEdit\u{1B}[31m",
            created: Date(),
            lastModified: Date(),
            messageCount: 4,
            status: SessionStatus.active.rawValue,
            toolExecutionPolicy: MCPToolExecutionPolicy.foregroundAllowed.rawValue,
            temporaryClipboardPasteMaximum: nil
        )

        let output = command.sessionDisplayLines(index: 0, session: session).joined(separator: "\n")

        #expect(output.contains("12345678-1234-1234-1234-123456789abc"))
        #expect(output.contains("Inspect TextEdit[31m"))
        #expect(!output.contains("\u{1B}[31m"))
        #expect(output.contains("active (saved/resumable; not a live-process signal)"))
        #expect(output.contains("Stored policy maximum: foreground_allowed"))
        #expect(output.contains("Next resume default: background_only"))

        let json = command.sessionJSONObject(session)
        #expect(json["id"] as? String == session.id)
        #expect(json["task"] as? String == session.task)
        #expect(json["status"] as? String == SessionStatus.active.rawValue)
        #expect(json["toolExecutionPolicy"] as? String == MCPToolExecutionPolicy.foregroundAllowed.rawValue)

        let completed = AgentSessionInfo(
            id: session.id,
            task: session.task,
            created: session.created,
            lastModified: session.lastModified,
            messageCount: session.messageCount,
            status: SessionStatus.completed.rawValue,
            toolExecutionPolicy: session.toolExecutionPolicy,
            temporaryClipboardPasteMaximum: session.temporaryClipboardPasteMaximum
        )
        let completedOutput = command.sessionDisplayLines(index: 0, session: completed).joined(separator: "\n")
        #expect(completedOutput.contains("completed (saved/resumable; last run finished)"))
    }

    @Test
    func `Agent help explains authority exact IDs and active busy retry semantics`() {
        let rootHelp = AgentRootCommand.helpMessage()
        let runHelp = AgentRunSubcommand.helpMessage()
        let resumeHelp = AgentResumeSubcommand.helpMessage()
        let sessionsHelp = AgentSessionsSubcommand.helpMessage()

        #expect(rootHelp.contains("background-only"))
        #expect(runHelp.contains("immutable maximum"))
        #expect(runHelp.contains("never exposes the Shell tool"))
        #expect(resumeHelp.contains("exact full ID"))
        #expect(resumeHelp.contains("wait for it to finish and retry"))
        #expect(resumeHelp.contains("Every resumed process invocation defaults to"))
        #expect(resumeHelp.contains("background-only"))
        #expect(sessionsHelp.contains("not mean a process is currently running"))
        #expect(sessionsHelp.contains("not busy"))
    }

    private final class ScriptedResolver: AgentSessionResolving {
        let service: PeekabooAgentService
        var listCount = 0
        var lookups: [String] = []
        var removeFirstAfterListing = false

        init() throws {
            self.service = try AuthorityTestSupport.agent(services: AuthorityTestSupport.services())
            for id in ["A", "B"] {
                try self.service.sessionManager.saveSession(
                    AgentCommandExecutionPolicyTests.session(id: id, policy: .foregroundAllowed)
                )
            }
        }

        func listSessions() async throws -> [SessionSummary] {
            self.listCount += 1
            let sessions = try await self.service.listSessions().sorted { $0.id < $1.id }
            if self.removeFirstAfterListing, self.listCount == 1 {
                try await self.service.sessionManager.deleteSession(id: "A")
            }
            return self.listCount == 1 ? sessions : Array(sessions.reversed())
        }

        func getSessionInfo(sessionId: String) async throws -> AgentSession? {
            self.lookups.append(sessionId)
            return try await self.service.getSessionInfo(sessionId: sessionId)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func `resume continues the preflighted session even when recency changes`(
        explicit: Bool,
        fallback: Bool
    ) async throws {
        let resolver = try ScriptedResolver()
        let command = try AgentCommand.parse(explicit ? ["--resume-session", "A"] : ["--resume"])
        let session = try await command.requireRequestedSession(resolver)
        let launch = AgentCommand.ChatLaunch(
            agentService: resolver.service,
            session: session,
            requestedModel: nil,
            initialPrompt: nil,
            capabilities: TerminalCapabilities(
                isInputInteractive: fallback,
                isInteractive: fallback,
                supportsColors: false,
                supportsTrueColor: false,
                width: 80,
                height: 24,
                termType: nil,
                isCI: false,
                isPiped: !fallback
            ),
            queueMode: .oneAtATime
        )

        var attemptedTauTUI = false
        var continuedId: String?
        try await command.runChatLoop(launch) { chat in
            attemptedTauTUI = true
            #expect(chat.session?.id == "A")
            throw CocoaError(.fileReadUnknown)
        } runLine: { chat in
            let result = try await chat.agentService.continueSession(
                sessionId: #require(chat.session?.id),
                userMessage: "Continue",
                dryRun: true,
                requestedToolExecutionAuthority: command.toolExecutionAuthority
            )
            continuedId = result.sessionId
        }

        #expect(attemptedTauTUI == fallback)
        #expect(continuedId == "A")
        #expect(resolver.listCount == (explicit ? 0 : 1))
        #expect(resolver.lookups == ["A"])
    }

    @Test(arguments: [false, true])
    func `continuation rejects a deleted session or a lowered maximum`(deleted: Bool) async throws {
        let resolver = try ScriptedResolver()
        let command = try AgentCommand.parse(["Continue", "--resume", "--allow-foreground", "--dry-run"])
        let session = try #require(try await command.requireRequestedSession(resolver))
        if deleted {
            try await resolver.service.sessionManager.deleteSession(id: "A")
        } else {
            try resolver.service.sessionManager.saveSession(Self.session(id: "A", policy: .backgroundOnly))
        }

        await #expect(throws: ExitCode.self) {
            try await command.handleSessionResumption(
                resolver.service,
                sessionId: session.id,
                requestedModel: nil,
                maxSteps: 1,
                queueMode: .oneAtATime
            )
        }
        #expect(resolver.listCount == 1)
    }

    @Test
    func `resume fails if the selected session disappears before validation`() async throws {
        let resolver = try ScriptedResolver()
        resolver.removeFirstAfterListing = true
        let command = try AgentCommand.parse(["--resume"])

        await #expect(throws: ExitCode.self) {
            try await command.requireRequestedSession(resolver)
        }
        #expect(resolver.listCount == 1)
        #expect(resolver.lookups == ["A"])
    }

    private static func session(id: String, policy: MCPToolExecutionPolicy) -> AgentSession {
        let now = Date()
        return AgentSession(
            id: id,
            modelName: "test-model",
            toolExecutionPolicy: policy,
            messages: [.system("system"), .user("task")],
            metadata: SessionMetadata(),
            createdAt: now,
            updatedAt: now
        )
    }
}
