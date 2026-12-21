import Foundation
import PeekabooCore
import SwiftUI
import Tachikoma

struct ToolExecution: Identifiable {
    let toolName: String
    let arguments: String?
    let timestamp: Date
    var status: ToolExecutionStatus
    var result: String?
    var duration: TimeInterval?

    var id: String {
        "tool-\(self.toolName)-\(self.timestamp.timeIntervalSince1970)"
    }
}

enum ToolExecutionStatus {
    case running
    case completed
    case failed
    case cancelled
}

@Observable
@MainActor
final class PeekabooAgent {
    // MARK: - Properties

    private let services: PeekabooServices
    private let sessionStore: SessionStore
    private let settings: PeekabooSettings

    @ObservationIgnored
    private var processingTask: Task<Void, any Error>?

    /// Follow-ups accepted while a task is running. The live runner drains them in order.
    @ObservationIgnored
    private var queuedFollowUps: [PendingPrompt] = []

    /// Prompts accepted after Stop, while the cancelled runner is still unwinding.
    @ObservationIgnored
    private var promptsAcceptedWhileStopping: [PendingPrompt] = []

    /// User rows written before their turn starts. The live turn inserts ahead of these.
    @ObservationIgnored
    private var unstartedUserMessageIDs: [UUID] = []

    /// Rows whose turn was dropped. They stop being an insertion point after this runner closes.
    @ObservationIgnored
    private var discardedUserMessageIDs: [UUID] = []

    /// True after Stop until that runner finishes. New prompts must not join its queue.
    @ObservationIgnored
    private var runnerIsStopping = false

    typealias TaskRunner = @MainActor (String, String, any AgentEventDelegate) async throws -> AgentExecutionResult

    /// Nil runs PeekabooAgentService. Tests suspend the model call here.
    @ObservationIgnored
    private let taskRunner: TaskRunner?

    private var activeTurn: AgentTurn?

    var currentSessionId: String? {
        self.activeTurn?.sessionId
    }

    private(set) var isProcessing = false

    private(set) var lastError: String?

    private(set) var currentTask: String = ""

    private(set) var currentTool: String?

    private(set) var currentToolArgs: String?

    private(set) var isThinking = false

    private(set) var currentThinkingContent: String?

    private(set) var toolExecutionHistory: [ToolExecution] = []

    @ObservationIgnored
    private var taskStartTime: Date?

    @ObservationIgnored
    private var lastTokenUsage: Usage?

    var currentSession: ConversationSession? {
        self.sessionStore.currentSession
    }

    struct FailedTask {
        let task: String
        let sessionId: String?
    }

    @ObservationIgnored
    private(set) var lastFailure: FailedTask?

    // MARK: - Initialization

    init(
        settings: PeekabooSettings,
        sessionStore: SessionStore,
        services: PeekabooServices = PeekabooServices(),
        taskRunner: TaskRunner? = nil)
    {
        self.services = services
        self.settings = settings
        self.sessionStore = sessionStore
        self.taskRunner = taskRunner
    }

    // MARK: - Public Methods

    func executeTask(_ task: String) async throws {
        if self.taskRunner == nil {
            guard self.services.agent != nil else {
                throw AgentError.serviceUnavailable
            }
        }

        try await self.executeTaskWithContent(.text(task))
    }

    /// Continue one session. The queued prompt carries `session.id`, and the
    /// runner selects that session when the prompt starts.
    func executeTask(_ task: String, in session: ConversationSession) async throws {
        try await self.executeTaskWithContent(.text(task), sessionId: session.id)
    }

    private func executeTaskWithContent(
        _ content: ModelMessage.ContentPart,
        sessionId: String? = nil) async throws
    {
        if self.taskRunner == nil {
            guard self.services.agent != nil else {
                throw AgentError.serviceUnavailable
            }
        }

        var prompt = self.pendingPrompt(for: content, sessionId: sessionId)
        if self.processingTask != nil {
            if let session = self.sessionStore.sessions.first(where: { $0.id == prompt.sessionId }) {
                let messageID = self.logUserMessage(prompt.content, in: session)
                prompt.userMessageLogged = true
                prompt.earlyMessageID = messageID
                self.unstartedUserMessageIDs.append(messageID)
            }
            if self.runnerIsStopping {
                self.promptsAcceptedWhileStopping.append(prompt)
            } else {
                self.queuedFollowUps.append(prompt)
            }
            return
        }

        let task = Task<Void, any Error> {
            try await self.runQueuedTasks(first: prompt)
        }
        self.processingTask = task
        try await task.value
    }

    private func pendingPrompt(for content: ModelMessage.ContentPart, sessionId: String?) -> PendingPrompt {
        PendingPrompt(
            content: content,
            sessionId: sessionId ?? self.sessionStore.currentSession?.id ?? self.currentSessionId)
    }

    private func runQueuedTasks(first prompt: PendingPrompt) async throws {
        var next: PendingPrompt? = prompt
        var failure: (any Error)?
        var isFollowUp = false
        defer { self.finishRunner() }
        while let current = next {
            if self.runnerIsStopping || Task.isCancelled {
                self.noteDiscarded(self.queuedFollowUps)
                self.queuedFollowUps.removeAll()
                throw CancellationError()
            }
            do {
                try await self.executeTaskInternal(
                    prompt: current,
                    agentService: self.services.agent,
                    isFollowUp: isFollowUp)
            } catch is CancellationError {
                self.noteDiscarded(self.queuedFollowUps)
                self.queuedFollowUps.removeAll()
                throw CancellationError()
            } catch {
                if failure == nil {
                    failure = error
                }
                if self.runnerIsStopping {
                    self.noteDiscarded(self.queuedFollowUps)
                    self.queuedFollowUps.removeAll()
                    throw CancellationError()
                }
            }
            isFollowUp = true
            next = self.popFollowUp()
        }
        if let failure {
            throw failure
        }
    }

    private func popFollowUp() -> PendingPrompt? {
        guard !self.queuedFollowUps.isEmpty else { return nil }
        return self.queuedFollowUps.removeFirst()
    }

    /// Closes the current runner. Prompts accepted after Stop start a new one.
    private func finishRunner() {
        let acceptedWhileStopping = self.promptsAcceptedWhileStopping
        let dropped = self.queuedFollowUps
        self.promptsAcceptedWhileStopping.removeAll()
        self.queuedFollowUps.removeAll()
        self.noteDiscarded(dropped)
        self.forgetDiscardedUserMessages()
        self.runnerIsStopping = false
        self.isProcessing = false
        self.currentTask = ""
        self.processingTask = nil
        guard let first = acceptedWhileStopping.first else { return }

        self.queuedFollowUps = Array(acceptedWhileStopping.dropFirst())
        let task = Task<Void, any Error> {
            do {
                try await self.runQueuedTasks(first: first)
            } catch {
                // Each prompt already recorded its own failure or cancellation.
            }
        }
        self.processingTask = task
        self.isProcessing = true
    }

    @MainActor
    private func executeTaskInternal(
        prompt: PendingPrompt,
        agentService: (any AgentServiceProtocol)?,
        isFollowUp: Bool) async throws
    {
        let taskDescription = self.taskDescription(for: prompt.content)
        let session = try self.sessionForPrompt(prompt.sessionId)
        let turn = AgentTurn(agent: self, sessionId: session.id)
        self.activeTurn = turn
        if let earlyMessageID = prompt.earlyMessageID {
            self.unstartedUserMessageIDs.removeAll { $0 == earlyMessageID }
        }
        self.prepareForTask(description: taskDescription, isFollowUp: isFollowUp)
        defer { self.cleanupAfterTask() }

        do {
            try Task.checkCancellation()
            let configuredAgent = try self.configuredAgent(agentService)
            if !prompt.userMessageLogged {
                self.logUserMessage(prompt.content, in: session)
            }
            let existingMessageIDs = Set(
                self.sessionStore.sessions
                    .first(where: { $0.id == session.id })?.messages.map(\.id) ?? [])
            let result = try await self.runCurrentTask(taskDescription, agent: configuredAgent, turn: turn)
            try Task.checkCancellation()
            await self.persistResult(result, for: session, existingMessageIDs: existingMessageIDs)
        } catch {
            self.handleTaskError(error, taskDescription: taskDescription, session: session)
            throw error
        }
    }

    @MainActor
    private func configuredAgent(
        _ agentService: (any AgentServiceProtocol)?) throws -> PeekabooAgentService?
    {
        guard self.taskRunner == nil else { return nil }
        guard let agentService else {
            throw AgentError.serviceUnavailable
        }
        return try self.peekabooAgent(from: agentService)
    }

    @MainActor
    private func runCurrentTask(
        _ description: String,
        agent: PeekabooAgentService?,
        turn: AgentTurn) async throws -> AgentExecutionResult
    {
        if let taskRunner = self.taskRunner {
            return try await taskRunner(description, turn.sessionId, turn)
        }
        guard let agent else {
            throw AgentError.serviceUnavailable
        }
        return try await agent.executeTask(description, sessionId: turn.sessionId, model: nil, eventDelegate: turn)
    }

    func retryMessage(_ messageId: UUID, in sessionId: String, activatesSession: Bool) async throws {
        guard let session = self.sessionStore.sessions.first(where: { $0.id == sessionId }),
              let errorIndex = session.messages.firstIndex(where: { $0.id == messageId }),
              let prompt = session.messages[..<errorIndex].last(where: { $0.role == .user })
        else { return }

        if activatesSession {
            self.sessionStore.selectSession(session)
        }
        try await self.executeTask(prompt.content, in: session)
    }

    func retryTask(_ failure: FailedTask) async throws {
        guard let sessionId = failure.sessionId else {
            try await self.executeTask(failure.task)
            return
        }
        guard let session = self.sessionStore.sessions.first(where: { $0.id == sessionId }) else { return }
        try await self.executeTask(failure.task, in: session)
    }

    func resumeSession(_ sessionId: String, withTask task: String) async throws {
        try await self.executeTaskWithContent(.text(task), sessionId: sessionId)
    }

    func showsStop(in sessionId: String) -> Bool {
        guard self.isProcessing else { return false }
        if let currentSessionId, self.sessionStore.sessions.contains(where: { $0.id == currentSessionId }) {
            return sessionId == currentSessionId
        }
        return sessionId == self.currentSession?.id
    }

    func cancelCurrentTask() {
        guard self.processingTask != nil else { return }
        self.runnerIsStopping = true
        self.noteDiscarded(self.queuedFollowUps)
        self.noteDiscarded(self.promptsAcceptedWhileStopping)
        self.queuedFollowUps.removeAll()
        self.promptsAcceptedWhileStopping.removeAll()
        self.processingTask?.cancel()
        // Don't add a message here - it will be added when the cancellation is actually handled
    }
}

private struct PendingPrompt {
    var content: ModelMessage.ContentPart
    var sessionId: String?
    var userMessageLogged = false
    var earlyMessageID: UUID?
}

// MARK: - Private Methods

@MainActor
extension PeekabooAgent {
    @MainActor
    private func taskDescription(for content: ModelMessage.ContentPart) -> String {
        switch content {
        case let .text(text):
            text
        case .image:
            "[Image message]"
        case let .toolCall(toolCall):
            "[Tool call: \(toolCall.name)]"
        case let .toolResult(toolResult):
            "[Tool result: \(toolResult.toolCallId)]"
        case .reasoning:
            "[Reasoning]"
        }
    }

    @MainActor
    private func sessionForPrompt(_ sessionId: String?) throws -> ConversationSession {
        guard let sessionId else {
            return self.sessionStore.currentSession ??
                self.sessionStore.createSession(title: "", modelName: self.settings.selectedModel)
        }
        guard let session = self.sessionStore.sessions.first(where: { $0.id == sessionId }) else {
            throw AgentError.executionFailed("The queued session no longer exists")
        }
        self.sessionStore.selectSession(session)
        return session
    }

    @MainActor
    private func prepareForTask(description: String, isFollowUp: Bool) {
        self.isProcessing = true
        self.currentTask = description
        self.lastError = nil
        if !isFollowUp {
            self.lastFailure = nil
        }
        self.isThinking = true
        self.currentTool = nil
        self.currentToolArgs = nil
        self.toolExecutionHistory = []
        self.taskStartTime = Date()
        self.lastTokenUsage = nil
    }

    /// Per-step display reset. The runner keeps Stop available across queued follow-ups.
    @MainActor
    private func cleanupAfterTask() {
        self.activeTurn = nil
        self.currentThinkingContent = nil
        self.currentTool = nil
        self.currentToolArgs = nil
        self.isThinking = false
    }

    @MainActor
    private func peekabooAgent(from service: any AgentServiceProtocol) throws -> PeekabooAgentService {
        guard let agent = service as? PeekabooAgentService else {
            throw AgentError.invalidConfiguration("Agent service not properly initialized")
        }
        return agent
    }

    @MainActor
    @discardableResult
    private func logUserMessage(
        _ content: ModelMessage.ContentPart,
        in session: PeekabooCore.ConversationSession) -> UUID
    {
        let messageContent: String = self.taskDescription(for: content)
        let userMessage = PeekabooCore.ConversationMessage(role: .user, content: messageContent)
        self.sessionStore.addMessage(userMessage, to: session)

        if session.title == "New Session" || session.title.isEmpty {
            self.sessionStore.generateTitleForSession(session)
        }
        return userMessage.id
    }

    private func noteDiscarded(_ prompts: [PendingPrompt]) {
        self.discardedUserMessageIDs.append(contentsOf: prompts.compactMap(\.earlyMessageID))
    }

    private func forgetDiscardedUserMessages() {
        let discarded = Set(self.discardedUserMessageIDs)
        guard !discarded.isEmpty else { return }
        self.unstartedUserMessageIDs.removeAll { discarded.contains($0) }
        self.discardedUserMessageIDs.removeAll()
    }

    private func appendTurnMessage(
        _ message: PeekabooCore.ConversationMessage,
        to session: PeekabooCore.ConversationSession)
    {
        guard let sessionIndex = self.sessionStore.sessions.firstIndex(where: { $0.id == session.id }) else { return }
        let messages = self.sessionStore.sessions[sessionIndex].messages
        guard let boundary = messages.firstIndex(where: { self.unstartedUserMessageIDs.contains($0.id) }) else {
            self.sessionStore.addMessage(message, to: session)
            return
        }
        self.sessionStore.sessions[sessionIndex].messages.insert(message, at: boundary)
        Task { @MainActor in
            self.sessionStore.saveSessions()
        }
    }

    private final class AgentTurn: AgentEventDelegate {
        private weak var agent: PeekabooAgent?
        let sessionId: String

        init(agent: PeekabooAgent, sessionId: String) {
            self.agent = agent
            self.sessionId = sessionId
        }

        func agentDidEmitEvent(_ event: PeekabooCore.AgentEvent) {
            guard let agent, agent.activeTurn === self,
                  let index = agent.sessionStore.sessions.firstIndex(where: { $0.id == self.sessionId })
            else { return }
            agent.handleAgentEvent(event, sessionIndex: index)
        }
    }

    @MainActor
    private func persistResult(
        _ result: AgentExecutionResult,
        for session: PeekabooCore.ConversationSession,
        existingMessageIDs: Set<UUID>) async
    {
        self.updateModelNameIfNeeded(for: session)
        self.appendAssistantMessageIfNeeded(
            result: result,
            session: session,
            existingMessageIDs: existingMessageIDs)
        self.appendSummaryIfNeeded(to: session)

        if !result.content.isEmpty {
            self.sessionStore.updateSummary(result.content, for: session)
        }
    }

    @MainActor
    private func updateModelNameIfNeeded(for session: PeekabooCore.ConversationSession) {
        guard session.modelName.isEmpty,
              let index = self.sessionStore.sessions.firstIndex(where: { $0.id == session.id }) else { return }
        self.sessionStore.sessions[index].modelName = self.settings.selectedModel
        Task { @MainActor in
            self.sessionStore.saveSessions()
        }
    }

    @MainActor
    private func appendAssistantMessageIfNeeded(
        result: AgentExecutionResult,
        session: PeekabooCore.ConversationSession,
        existingMessageIDs: Set<UUID>)
    {
        guard !result.content.isEmpty else { return }
        // A later follow-up is already in the list, so this turn's bubble is inserted before it.
        // A tail count would miss that bubble and append result.content again.
        let messages = self.sessionStore.sessions.first(where: { $0.id == session.id })?.messages ?? []
        let streamedReply = messages.contains { message in
            message.role == .assistant &&
                !message.content.isEmpty &&
                !existingMessageIDs.contains(message.id)
        }
        guard !streamedReply else { return }

        let assistantMessage = ConversationMessage(
            role: .assistant,
            content: result.content,
            toolCalls: [])
        self.appendTurnMessage(assistantMessage, to: session)
    }

    @MainActor
    private func appendSummaryIfNeeded(to session: PeekabooCore.ConversationSession) {
        guard let startTime = self.taskStartTime else { return }

        let totalDuration = Date().timeIntervalSince(startTime)
        let durationText = formatDuration(totalDuration)
        let toolCount = self.toolExecutionHistory.count
        var summaryContent = "Task completed in \(durationText)"
        if toolCount > 0 {
            summaryContent += " with \(toolCount) tool call\(toolCount == 1 ? "" : "s")"
        }

        if let usage = self.lastTokenUsage {
            summaryContent += " • \(AgentDisplayTokens.Status.info) \(usage.totalTokens) tokens"
            if usage.inputTokens > 0, usage.outputTokens > 0 {
                summaryContent += " (\(usage.inputTokens) in, \(usage.outputTokens) out)"
            }
        }

        let summaryMessage = PeekabooCore.ConversationMessage(
            role: .system,
            content: summaryContent)
        self.appendTurnMessage(summaryMessage, to: session)
    }

    @MainActor
    private func handleTaskError(_ error: any Error, taskDescription: String, session: ConversationSession) {
        let content: String
        if error is CancellationError {
            self.lastError = "Task was cancelled"
            content = "\(AgentDisplayTokens.Status.warning) Task was cancelled by user"
        } else {
            self.lastError = error.localizedDescription
            if self.lastFailure == nil {
                self.lastFailure = FailedTask(task: taskDescription, sessionId: session.id)
            }
            content = "\(AgentDisplayTokens.Status.failure) Error: \(error.localizedDescription)"
        }
        self.appendTurnMessage(ConversationMessage(role: .system, content: content), to: session)
    }

    private func handleAgentEvent(_ event: PeekabooCore.AgentEvent, sessionIndex: Int) {
        switch event {
        case let .error(message):
            self.handleAgentErrorEvent(message)
        case let .assistantMessage(delta):
            self.handleAssistantDelta(delta, sessionIndex: sessionIndex)
        case let .thinkingMessage(content):
            self.handleThinkingMessage(content, session: self.sessionStore.sessions[sessionIndex])
        case let .toolCallStarted(name, arguments):
            self.handleToolCallStarted(
                name: name,
                arguments: arguments,
                session: self.sessionStore.sessions[sessionIndex])
        case let .toolCallCompleted(name, result):
            self.handleToolCallCompleted(name: name, result: result, sessionIndex: sessionIndex)
        case let .completed(_, usage):
            self.lastTokenUsage = usage
        default:
            break
        }
    }

    private func handleAgentErrorEvent(_ message: String) {
        self.lastError = message

        if let currentTool,
           let index = toolExecutionHistory.lastIndex(where: { $0.toolName == currentTool && $0.status == .running })
        {
            self.toolExecutionHistory[index].status = .failed
            self.toolExecutionHistory[index].result = message
        }
    }

    private func handleAssistantDelta(_ delta: String, sessionIndex: Int) {
        self.isThinking = false
        self.currentTool = nil
        self.currentToolArgs = nil

        let messages = self.sessionStore.sessions[sessionIndex].messages
        let boundary = messages.firstIndex(where: { self.unstartedUserMessageIDs.contains($0.id) }) ?? messages.count
        if boundary > 0 {
            let lastMessage = messages[boundary - 1]
            if lastMessage.role == .assistant,
               lastMessage.timestamp.timeIntervalSinceNow > -5.0
            {
                let updatedMessage = ConversationMessage(
                    id: lastMessage.id,
                    role: .assistant,
                    content: lastMessage.content + delta,
                    timestamp: lastMessage.timestamp,
                    toolCalls: lastMessage.toolCalls)
                self.sessionStore.sessions[sessionIndex].messages[boundary - 1] = updatedMessage
                return
            }
        }
        guard !delta.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty else { return }
        let assistantMessage = PeekabooCore.ConversationMessage(
            role: .assistant,
            content: delta)
        self.appendTurnMessage(assistantMessage, to: self.sessionStore.sessions[sessionIndex])
    }

    private func handleThinkingMessage(_ content: String, session: ConversationSession) {
        guard !content.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty else { return }
        self.isThinking = true
        self.currentThinkingContent = content
        self.currentTool = nil
        self.currentToolArgs = nil

        let thinkingMessage = PeekabooCore.ConversationMessage(
            role: .system,
            content: "\(AgentDisplayTokens.Status.planning) \(content)")
        self.appendTurnMessage(thinkingMessage, to: session)
    }

    private func handleToolCallStarted(name: String, arguments: String, session: ConversationSession) {
        self.isThinking = false
        self.currentThinkingContent = nil
        self.currentTool = name
        self.currentToolArgs = arguments

        let formattedMessage = ToolFormatterBridge.shared.formatToolCall(
            name: name,
            arguments: arguments)

        self.currentToolArgs = ToolFormatterBridge.shared.formatArguments(
            name: name,
            arguments: arguments)

        let toolMessage = ConversationMessage(
            role: .system,
            content: formattedMessage,
            toolCalls: [ConversationToolCall(name: name, arguments: arguments, result: "Running...")])
        self.appendTurnMessage(toolMessage, to: session)

        let execution = ToolExecution(
            toolName: name,
            arguments: currentToolArgs ?? arguments,
            timestamp: Date(),
            status: .running)
        self.toolExecutionHistory.append(execution)
    }

    private func handleToolCallCompleted(name: String, result: String, sessionIndex: Int) {
        self.updateSessionToolMessage(name: name, result: result, sessionIndex: sessionIndex)
        self.completeToolExecution(name: name, result: result, sessionIndex: sessionIndex)
        self.currentTool = nil
        self.currentToolArgs = nil
        self.isThinking = true
    }

    private func updateSessionToolMessage(name: String, result: String, sessionIndex: Int) {
        guard let toolMessageIndex = sessionStore.sessions[sessionIndex].messages.lastIndex(where: { message in
            message.role == .system &&
                message.toolCalls.contains { $0.name == name && $0.result == "Running..." }
        }) else {
            return
        }

        if let toolCallIndex = sessionStore.sessions[sessionIndex].messages[toolMessageIndex].toolCalls
            .firstIndex(where: { $0.name == name })
        {
            self.sessionStore.sessions[sessionIndex].messages[toolMessageIndex].toolCalls[toolCallIndex]
                .result = result
            Task { @MainActor in
                self.sessionStore.saveSessions()
            }
        }
    }

    private func completeToolExecution(name: String, result: String, sessionIndex: Int) {
        guard let index = toolExecutionHistory.lastIndex(where: { $0.toolName == name && $0.status == .running }) else {
            return
        }

        let startTime = self.toolExecutionHistory[index].timestamp
        let duration = Date().timeIntervalSince(startTime)
        self.toolExecutionHistory[index].status = Self.toolExecutionStatus(for: result)
        self.toolExecutionHistory[index].result = result
        self.toolExecutionHistory[index].duration = duration

        guard let toolMessageIndex = sessionStore.sessions[sessionIndex].messages.lastIndex(where: { message in
            message.role == .system &&
                message.content.contains("\(AgentDisplayTokens.Status.running) \(name):")
        })
        else {
            return
        }

        let originalMessage = self.sessionStore.sessions[sessionIndex].messages[toolMessageIndex]
        let durationText = String(format: "%.2fs", duration)
        let statusText = "\(AgentDisplayTokens.Status.time) \(durationText)"
        let updatedContent = originalMessage.content + " " + statusText

        let updatedMessage = ConversationMessage(
            role: originalMessage.role,
            content: updatedContent,
            toolCalls: originalMessage.toolCalls)

        self.sessionStore.sessions[sessionIndex].messages[toolMessageIndex] = updatedMessage
    }
}

// MARK: - Tool Display Helpers

extension PeekabooAgent {
    static func toolExecutionStatus(for result: String) -> ToolExecutionStatus {
        switch ToolResultKind.classify(result) {
        case .completed:
            .completed
        case .failed:
            .failed
        case .cancelled:
            .cancelled
        }
    }

    static func iconForTool(_ toolName: String) -> String {
        ToolFormatterBridge.shared.toolIcon(for: toolName)
    }
}

// MARK: - Agent Errors

public enum AgentError: LocalizedError, Equatable {
    case serviceUnavailable
    case invalidConfiguration(String)
    case executionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .serviceUnavailable:
            "Agent service is not available. Please check your OpenAI API key."
        case let .invalidConfiguration(message):
            "Invalid configuration: \(message)"
        case let .executionFailed(message):
            "Execution failed: \(message)"
        }
    }
}
