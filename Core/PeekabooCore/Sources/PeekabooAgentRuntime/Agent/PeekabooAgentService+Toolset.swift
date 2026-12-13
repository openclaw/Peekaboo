//
//  PeekabooAgentService+Toolset.swift
//  PeekabooCore
//

import Foundation
import PeekabooAutomation
import Tachikoma

@available(macOS 14.0, *)
extension PeekabooAgentService {
    func buildToolset(
        for model: LanguageModel,
        snapshotOwner: MCPToolSnapshotOwner = MCPToolSnapshotOwner(),
        browserClient: (any BrowserMCPClientProviding)? = nil,
        browserCapabilities: BrowserToolCapabilitySession? = nil,
        executionAuthority: MCPToolExecutionAuthority = .backgroundOnly) async -> [AgentTool]
    {
        let filtered = self.filteredAgentTools(
            snapshotOwner: snapshotOwner,
            browserClient: browserClient,
            browserCapabilities: browserCapabilities,
            executionAuthority: executionAuthority)

        self.logToolsetDetails(filtered, model: model)
        return filtered
    }

    /// Filter once before acquiring a remote scope. Only an admitted browser needs a session-scoped client.
    func buildExecutionToolset(
        for model: LanguageModel,
        agentSessionID: String,
        agentExecutionGeneration: UUID? = nil,
        snapshotOwner: MCPToolSnapshotOwner,
        executionAuthority: MCPToolExecutionAuthority,
        filters: ToolFilters? = nil,
        onBrowserAcquisitionStarted: (@MainActor () -> Void)? = nil) async throws -> [AgentTool]
    {
        var filtered = self.filteredAgentTools(
            snapshotOwner: snapshotOwner,
            executionAuthority: executionAuthority,
            filters: filters)
        guard let browserIndex = filtered.firstIndex(where: { $0.name == "browser" }) else {
            self.logToolsetDetails(filtered, model: model)
            return filtered
        }

        onBrowserAcquisitionStarted?()
        let browserClient = try await self.browserClient(
            forAgentSessionID: agentSessionID,
            executionGeneration: agentExecutionGeneration)
        let browserCapabilities = self.remoteBrowserCapabilities[agentSessionID]
        let scopedBrowserTool = Self.$toolConstructionSnapshotOwner.withValue(snapshotOwner) {
            Self.$toolConstructionExecutionAuthority.withValue(executionAuthority) {
                Self.$toolConstructionBrowserClient.withValue(browserClient) {
                    AgentToolConstructionContext.$browserCapabilities.withValue(browserCapabilities) {
                        self.makeAgentTool(from: BrowserTool(context: self.makeToolContext()))
                    }
                }
            }
        }
        filtered[browserIndex] = scopedBrowserTool
        self.logToolsetDetails(filtered, model: model)
        return filtered
    }

    /// The exact tool catalog exposed by a normal public Agent session.
    /// Public Agent entry points are background-only by default and never expose Shell.
    public func publicAgentTools(
        snapshotOwner: MCPToolSnapshotOwner = MCPToolSnapshotOwner()) -> [AgentTool]
    {
        self.filteredAgentTools(
            snapshotOwner: snapshotOwner,
            executionAuthority: .backgroundOnly)
    }

    private func filteredAgentTools(
        snapshotOwner: MCPToolSnapshotOwner,
        browserClient: (any BrowserMCPClientProviding)? = nil,
        browserCapabilities: BrowserToolCapabilitySession? = nil,
        executionAuthority: MCPToolExecutionAuthority,
        filters: ToolFilters? = nil) -> [AgentTool]
    {
        let tools = Self.$toolConstructionSnapshotOwner.withValue(snapshotOwner) {
            Self.$toolConstructionExecutionAuthority.withValue(executionAuthority) {
                Self.$toolConstructionBrowserClient.withValue(browserClient) {
                    AgentToolConstructionContext.$browserCapabilities.withValue(browserCapabilities) {
                        self.createAgentTools()
                    }
                }
            }
        }
        let authorityFiltered = tools.filter { executionAuthority.basePolicy.exposesToolInCatalog(named: $0.name) }

        let filters = filters ?? ToolFiltering.currentFilters()
        return ToolFiltering.applyInputStrategyAvailability(
            ToolFiltering.apply(
                authorityFiltered,
                filters: filters,
                log: { [logger] message in
                    logger.notice("\(message, privacy: .public)")
                }),
            policy: self.runtimeInputPolicy(),
            log: { [logger] message in
                logger.notice("\(message, privacy: .public)")
            })
    }

    private func runtimeInputPolicy() -> UIInputPolicy {
        if let automation = self.services.automation as? UIAutomationService {
            return automation.inputPolicy
        }

        return self.services.configuration.getUIInputPolicy()
    }

    private func logToolsetDetails(_ tools: [AgentTool], model: LanguageModel) {
        guard self.isVerbose else { return }
        self.logger.debug("Using model: \(model)")
        self.logger.debug("Model description: \(model.description)")
        self.logger.debug("Passing \(tools.count) tools to generateText")
        for tool in tools {
            let propertyCount = tool.parameters.properties.count
            let requiredCount = tool.parameters.required.count
            self.logger.debug(
                "Tool '\(tool.name)' has \(propertyCount) properties, \(requiredCount) required")
            if tool.name == "see" {
                self.logger.debug("'see' tool required array: \(tool.parameters.required)")
            }
        }
    }

    /// Create AgentTool instances from native Peekaboo tools
    public func createAgentTools() -> [Tachikoma.AgentTool] {
        [
            self.makeAgentTool(from: SeeTool(context: self.makeToolContext())),
            self.makeAgentTool(from: InspectUITool(context: self.makeToolContext())),
            self.createVerifyStateTool(),
            self.makeAgentTool(from: ImageTool(context: self.makeToolContext())),
            self.makeAgentTool(from: CaptureTool(context: self.makeToolContext())),
            self.makeAgentTool(from: AnalyzeTool()),
            self.makeAgentTool(from: BrowserTool(context: self.makeToolContext())),
            self.makeAgentTool(from: ClickTool(context: self.makeToolContext())),
            self.makeAgentTool(from: TypeTool(context: self.makeToolContext())),
            self.createSetValueTool(),
            self.makeAgentTool(from: SelectTextTool(context: self.makeToolContext())),
            self.makeAgentTool(from: ActionTool(context: self.makeToolContext())),
            self.makeAgentTool(from: ScrollTool(context: self.makeToolContext())),
            self.makeAgentTool(from: PressTool(context: self.makeToolContext())),
            self.makeAgentTool(from: DragTool(context: self.makeToolContext())),
            self.makeAgentTool(from: MoveTool(context: self.makeToolContext())),
            self.makeAgentTool(from: WindowTool(context: self.makeToolContext())),
            self.makeAgentTool(from: MenuTool(context: self.makeToolContext())),
            self.makeAgentTool(from: DialogTool(context: self.makeToolContext())),
            self.makeAgentTool(from: DockTool(context: self.makeToolContext())),
            self.makeAgentTool(from: AppTool(context: self.makeToolContext())),
            self.makeAgentTool(from: SpaceTool(context: self.makeToolContext())),
            self.makeAgentTool(from: PermissionsTool(context: self.makeToolContext())),
            self.makeAgentTool(from: SleepTool()),
            self.makeAgentTool(from: ClipboardTool(context: self.makeToolContext())),
            self.makeAgentTool(from: PasteTool(context: self.makeToolContext())),
            self.createShellTool(),
            self.createDoneTool(),
            self.createNeedInfoTool(),
        ]
    }
}
