import Foundation
import MCP
import os.log
import TachikomaMCP

@MainActor
public final class MCPToolRegistry {
    private let logger = Logger(subsystem: "boo.peekaboo.mcp", category: "registry")
    private var tools: [String: any MCPTool] = [:]

    public init() {}

    public func register(_ tool: any MCPTool) {
        self.tools[tool.name] = tool
        self.logger.debug("Registered tool: \(tool.name)")
    }

    public func register(_ tools: [any MCPTool]) {
        for tool in tools {
            self.register(tool)
        }
    }

    public func tool(named name: String) -> (any MCPTool)? {
        self.tools[name]
    }

    public func allTools() -> [any MCPTool] {
        Array(self.tools.values)
    }

    public func toolInfos() -> [MCP.Tool] {
        self.allTools().map { tool in
            MCP.Tool(
                name: tool.name,
                description: tool.description,
                inputSchema: tool.inputSchema)
        }
    }
}
