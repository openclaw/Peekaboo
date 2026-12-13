import Commander

extension MCPCommand.Serve: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            options: [
                .commandOption(
                    "transport",
                    help: "Transport type (stdio; HTTP/SSE are reserved but not implemented)"
                ),
                .commandOption(
                    "port",
                    help: "Reserved port for future HTTP/SSE transport support"
                ),
                .commandOption(
                    "browserHandoff",
                    help: "Consume one signed browser handoff receipt into this server's scoped child"
                ),
            ],
            flags: [
                .commandFlag(
                    "allowForeground",
                    help: "Authorize foreground/global UI and browser user activation for this MCP server"
                ),
                .commandFlag(
                    "allowTemporaryClipboard",
                    help: "Allow bounded temporary clipboard paste to exact snapshots; UI remains background-only"
                ),
            ]
        )
    }
}
