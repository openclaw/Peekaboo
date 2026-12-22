import Commander

extension MCPCommand.Serve: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            options: [
                .commandOption(
                    "transport",
                    help: "Transport type: stdio (default) or http (MCP 2026-07-28 Streamable HTTP)"
                ),
                .commandOption(
                    "port",
                    help: "TCP port for --transport http (ignored for stdio)"
                ),
                .commandOption(
                    "host",
                    help: "Loopback address for HTTP (127.0.0.1 by default, or ::1)"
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
