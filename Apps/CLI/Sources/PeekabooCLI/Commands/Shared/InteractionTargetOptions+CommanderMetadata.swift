import Commander

extension InteractionTargetOptions {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            options: [
                .commandOption(
                    "app",
                    help: "Target application name, bundle ID, or 'PID:12345' (alternative to --pid)"
                ),
                .commandOption(
                    "pid",
                    help: "Target application by process ID (alternative to --app)"
                ),
                .commandOption(
                    "windowId",
                    help: "Target by window id; cannot be combined with another window selector"
                ),
                .commandOption(
                    "windowTitle",
                    help: "Target by title; requires --app/--pid and excludes other window selectors"
                ),
                .commandOption(
                    "windowIndex",
                    help: "Target by index; requires --app/--pid and excludes other window selectors"
                ),
            ]
        )
    }

    static func withFocus(
        includeForeground: Bool = true,
        includeBackgroundDelivery: Bool = false
    ) -> [CommandSignature] {
        [
            self.commanderSignature(),
            FocusCommandOptions.commanderSignature(
                includeForeground: includeForeground,
                includeBackgroundDelivery: includeBackgroundDelivery
            ),
        ]
    }
}
