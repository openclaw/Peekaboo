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

    /// Nil runs PeekabooAgentService. Tests suspend the model call here.
    @ObservationIgnored
    private let taskRunner: (@MainActor (String) async throws -> AgentExecutionResult)?

    private(set) var currentSessionId: String?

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

    @ObservationIgnored
    private var lastFailedTask: String?

    /// Session the last failed task ran in. A queued prompt's failure can surface in another chat's view.
    @ObservationIgnored
    private var lastFailedSessionId: String?

    var lastTask: String? {
        self.lastFailedTask
    }

    var lastTaskSessionId: String? {
        self.lastFailedSessionId
    }

    // MARK: - Initialization

    init(
        settings: PeekabooSettings,
        sessionStore: SessionStore,
        services: PeekabooServices = PeekabooServices(),
        taskRunner: (@MainActor (String) async throws -> AgentExecutionResult)? = nil)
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
        try self.useSession(prompt.sessionId)
        if let earlyMessageID = prompt.earlyMessageID {
            self.unstartedUserMessageIDs.removeAll { $0 == earlyMessageID }
        }
        self.prepareForTask(description: taskDescription, isFollowUp: isFollowUp)
        defer { self.cleanupAfterTask() }

        do {
            try Task.checkCancellation()
            let configuredAgent = try self.configuredAgent(agentService)
            let session = self.ensureSession()
            if !prompt.userMessageLogged {
                self.logUserMessage(prompt.content, in: session)
            }
            let existingMessageIDs = Set(
                self.sessionStore.sessions
                    .first(where: { $0.id == session.id })?.messages.map(\.id) ?? [])
            let result = try await self.runCurrentTask(
                content: prompt.content,
                description: taskDescription,
                agent: configuredAgent)
            try Task.checkCancellation()
            await self.persistResult(result, for: session, existingMessageIDs: existingMessageIDs)
        } catch {
            try self.handleTaskError(error, taskDescription: taskDescription)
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
        content: ModelMessage.ContentPart,
        description: String,
        agent: PeekabooAgentService?) async throws -> AgentExecutionResult
    {
        if let taskRunner = self.taskRunner {
            return try await taskRunner(description)
        }
        guard let agent else {
            throw AgentError.serviceUnavailable
        }
        let delegate = self.makeEventDelegate()
        return try await self.runAgentTask(
            content: content,
            description: description,
            agent: agent,
            eventDelegate: delegate)
    }

    func resumeSession(_ sessionId: String, withTask task: String) async throws {
        try await self.executeTaskWithContent(.text(task), sessionId: sessionId)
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
    private func useSession(_ sessionId: String?) throws {
        guard let sessionId else { return }
        guard let session = self.sessionStore.sessions.first(where: { $0.id == sessionId }) else {
            throw AgentError.executionFailed("The queued session no longer exists")
        }
        self.sessionStore.selectSession(session)
        self.currentSessionId = session.id
    }

    @MainActor
    private func prepareForTask(description: String, isFollowUp: Bool) {
        self.isProcessing = true
        self.currentTask = description
        self.lastError = nil
        if !isFollowUp {
            self.lastFailedTask = nil
            self.lastFailedSessionId = nil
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
    private func ensureSession() -> PeekabooCore.ConversationSession {
        if let current = self.sessionStore.currentSession {
            self.currentSessionId = current.id
            return current
        }

        let session = self.sessionStore.createSession(title: "", modelName: self.settings.selectedModel)
        self.currentSessionId = session.id
        return session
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

    @MainActor
    private func makeEventDelegate() -> AgentEventDelegateWrapper {
        AgentEventDelegateWrapper { [weak self] event in
            guard let self else { return }
            Task { @MainActor in
                self.handleAgentEvent(event)
            }
        }
    }

    @MainActor
    private func runAgentTask(
        content: ModelMessage.ContentPart,
        description: String,
        agent: PeekabooAgentService,
        eventDelegate: AgentEventDelegateWrapper) async throws -> AgentExecutionResult
    {
        switch content {
        case let .text(text):
            try await agent.executeTask(
                text,
                sessionId: self.currentSessionId,
                model: nil,
                eventDelegate: eventDelegate)
        case .image, .toolCall, .toolResult, .reasoning:
            try await agent.executeTask(
                description,
                sessionId: self.currentSessionId,
                model: nil,
                eventDelegate: eventDelegate)
        }
    }

    @MainActor
    private func persistResult(
        _ result: AgentExecutionResult,
        for session: PeekabooCore.ConversationSession,
        existingMessageIDs: Set<UUID>) async
    {
        self.currentSessionId = result.sessionId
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
    private func handleTaskError(_ error: any Error, taskDescription: String) throws {
        if error is CancellationError {
            self.lastError = "Task was cancelled"
            if let session = self.sessionStore.currentSession {
                let cancelMessage = PeekabooCore.ConversationMessage(
                    role: .system,
                    content: "\(AgentDisplayTokens.Status.warning) Task was cancelled by user")
                self.appendTurnMessage(cancelMessage, to: session)
            }
            return
        }

        self.lastError = error.localizedDescription
        // A later follow-up failure must not replace the prompt the banner retries.
        if self.lastFailedTask == nil {
            self.lastFailedTask = taskDescription
            self.lastFailedSessionId = self.sessionStore.currentSession?.id
        }
        if let session = self.sessionStore.currentSession {
            let errorMessage = PeekabooCore.ConversationMessage(
                role: .system,
                content: "\(AgentDisplayTokens.Status.failure) Error: \(error.localizedDescription)")
            self.appendTurnMessage(errorMessage, to: session)
        }
    }

    func handleAgentEvent(_ event: PeekabooCore.AgentEvent) {
        switch event {
        case let .error(message):
            self.handleAgentErrorEvent(message)
        case let .assistantMessage(delta):
            self.handleAssistantDelta(delta)
        case let .thinkingMessage(content):
            self.handleThinkingMessage(content)
        case let .toolCallStarted(name, arguments):
            self.handleToolCallStarted(name: name, arguments: arguments)
        case let .toolCallCompleted(name, result):
            self.handleToolCallCompleted(name: name, result: result)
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

    private func handleAssistantDelta(_ delta: String) {
        self.isThinking = false
        self.currentTool = nil
        self.currentToolArgs = nil

        guard let currentSession = self.sessionStore.currentSession,
              let sessionIndex = self.sessionStore.sessions.firstIndex(where: { $0.id == currentSession.id })
        else { return }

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
        self.appendTurnMessage(assistantMessage, to: currentSession)
    }

    private func handleThinkingMessage(_ content: String) {
        guard !content.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty else { return }
        self.isThinking = true
        self.currentThinkingContent = content
        self.currentTool = nil
        self.currentToolArgs = nil

        if let currentSession = self.sessionStore.currentSession {
            let thinkingMessage = PeekabooCore.ConversationMessage(
                role: .system,
                content: "\(AgentDisplayTokens.Status.planning) \(content)")
            self.appendTurnMessage(thinkingMessage, to: currentSession)
        }
    }

    private func handleToolCallStarted(name: String, arguments: String) {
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

        if let currentSession = self.sessionStore.currentSession {
            let toolMessage = ConversationMessage(
                role: .system,
                content: formattedMessage,
                toolCalls: [ConversationToolCall(name: name, arguments: arguments, result: "Running...")])
            self.appendTurnMessage(toolMessage, to: currentSession)
        }

        let execution = ToolExecution(
            toolName: name,
            arguments: currentToolArgs ?? arguments,
            timestamp: Date(),
            status: .running)
        self.toolExecutionHistory.append(execution)
    }

    private func handleToolCallCompleted(name: String, result: String) {
        self.updateSessionToolMessage(name: name, result: result)
        self.completeToolExecution(name: name, result: result)
        self.currentTool = nil
        self.currentToolArgs = nil
        self.isThinking = true
    }

    private func updateSessionToolMessage(name: String, result: String) {
        guard let currentSession = sessionStore.currentSession,
              let sessionIndex = sessionStore.sessions.firstIndex(where: { $0.id == currentSession.id }) else { return }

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

    private func completeToolExecution(name: String, result: String) {
        guard let index = toolExecutionHistory.lastIndex(where: { $0.toolName == name && $0.status == .running }) else {
            return
        }

        let startTime = self.toolExecutionHistory[index].timestamp
        let duration = Date().timeIntervalSince(startTime)
        self.toolExecutionHistory[index].status = Self.toolExecutionStatus(for: result)
        self.toolExecutionHistory[index].result = result
        self.toolExecutionHistory[index].duration = duration

        guard let currentSession = sessionStore.currentSession,
              let sessionIndex = sessionStore.sessions.firstIndex(where: { $0.id == currentSession.id }),
              let toolMessageIndex = sessionStore.sessions[sessionIndex].messages.lastIndex(where: { message in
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

// MARK: - Agent Event Delegate Wrapper

private final class AgentEventDelegateWrapper: PeekabooCore.AgentEventDelegate {
    private let handler: (PeekabooCore.AgentEvent) -> Void

    init(handler: @escaping (PeekabooCore.AgentEvent) -> Void) {
        self.handler = handler
    }

    func agentDidEmitEvent(_ event: PeekabooCore.AgentEvent) {
        self.handler(event)
    }
}
