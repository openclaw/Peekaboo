import Commander

extension MCPCommand.Serve: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            options: [
                .commandOption(
                    "transport",
                    help: "Transport type: stdio (default) or http (MCP 2026-07-28 Streamable HTTP)",
                    long: "transport"
                ),
                .commandOption(
                    "port",
                    help: "TCP port for --transport http (ignored for stdio)",
                    long: "port"
                ),
                .commandOption(
                    "host",
                    help: "Bind address for --transport http; default 127.0.0.1 (loopback only)",
                    long: "host"
                ),
                .commandOption(
                    "allowHosts",
                    help: "Host authorities accepted when binding a wildcard address (repeatable; " +
                        "or PEEKABOO_MCP_HTTP_ALLOWED_HOSTS)",
                    long: "allow-host",
                    parsing: .upToNextOption
                ),
                .commandOption(
                    "browserHandoff",
                    help: "Consume one signed browser handoff receipt into this server's scoped child",
                    long: "browser-handoff"
                ),
            ],
            flags: [
                .commandFlag(
                    "allowForeground",
                    help: "Authorize foreground/global UI and browser user activation for this MCP server",
                    long: "allow-foreground"
                ),
                .commandFlag(
                    "allowTemporaryClipboard",
                    help: "Allow bounded temporary clipboard paste to exact snapshots; UI remains background-only",
                    long: "allow-temporary-clipboard"
                ),
            ]
        )
    }
}
