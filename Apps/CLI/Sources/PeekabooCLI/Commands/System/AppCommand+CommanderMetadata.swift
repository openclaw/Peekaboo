import Commander

extension AppCommand.LaunchSubcommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            arguments: [
                .make(
                    label: "app",
                    help: "Application name or path",
                    isOptional: true
                ),
            ],
            options: [
                .commandOption(
                    "bundleId",
                    help: "Launch by bundle identifier instead of name"
                ),
                .commandOption(
                    "open",
                    help: "Document or URL to open immediately after launch",
                    parsing: .upToNextOption
                ),
            ],
            flags: [
                .commandFlag(
                    "waitUntilReady",
                    help: "Wait for the application to be ready",
                    long: "wait-ready"
                ),
                .commandFlag(
                    "newInstance",
                    help: "Launch a distinct process even if the app is already running"
                ),
                .commandFlag(
                    "waitForWindow",
                    help: "Wait for the application to expose an exact WindowServer window"
                ),
                .commandFlag(
                    "foreground",
                    help: "Required for cold launch, open targets, or a new instance"
                ),
                .commandFlag(
                    "noFocus",
                    help: noFocusHelp
                ),
            ]
        )
    }
}

extension AppCommand.QuitSubcommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            arguments: [
                .make(label: "app", help: "Application to quit", isOptional: true),
            ],
            options: [
                .commandOption(
                    "app",
                    help: "Application to quit"
                ),
                .commandOption(
                    "pid",
                    help: "Target application by process ID"
                ),
                .commandOption(
                    "expectedProcessStartIdentity",
                    help: "Require this process-start identity (cleanup safety; requires --pid)"
                ),
                .commandOption(
                    "except",
                    help: "Comma-separated list of apps to exclude when using --all"
                ),
            ],
            flags: [
                .commandFlag(
                    "all",
                    help: "Quit all applications"
                ),
                .commandFlag(
                    "force",
                    help: "Force quit (doesn't save changes)"
                ),
            ]
        )
    }
}

extension AppCommand.HideSubcommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            arguments: [
                .make(
                    label: "app",
                    help: "Application to hide",
                    isOptional: true
                ),
            ],
            options: [
                .commandOption(
                    "app",
                    help: "Application to hide"
                ),
                .commandOption(
                    "pid",
                    help: "Target application by process ID"
                ),
            ]
        )
    }
}

extension AppCommand.UnhideSubcommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            arguments: [
                .make(
                    label: "app",
                    help: "Application to unhide",
                    isOptional: true
                ),
            ],
            options: [
                .commandOption(
                    "app",
                    help: "Application to unhide"
                ),
                .commandOption(
                    "pid",
                    help: "Target application by process ID"
                ),
            ],
            flags: [
                .commandFlag(
                    "activate",
                    help: "Required explicit foreground consent for unhide"
                ),
            ]
        )
    }
}

extension AppCommand.SwitchSubcommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            arguments: [
                .make(label: "app", help: "Application to switch to", isOptional: true),
            ],
            options: [
                .commandOption(
                    "to",
                    help: "Switch to this application"
                ),
            ],
            flags: [
                .commandFlag(
                    "cycle",
                    help: "Cycle to next app (Cmd+Tab)"
                ),
                .commandFlag(
                    "verify",
                    help: "Verify the target app becomes frontmost"
                ),
                .commandFlag(
                    "foreground",
                    help: "Required explicit foreground consent for switching applications"
                ),
            ]
        )
    }
}

extension AppCommand.ListSubcommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            flags: [
                .commandFlag(
                    "includeHidden",
                    help: "Include hidden apps"
                ),
                .commandFlag(
                    "includeBackground",
                    help: "Include background apps"
                ),
            ]
        )
    }
}

extension AppCommand.RelaunchSubcommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            arguments: [
                .make(
                    label: "app",
                    help: "Application name, bundle ID, or 'PID:12345'",
                    isOptional: true
                ),
            ],
            options: [
                .commandOption(
                    "app",
                    help: "Application name, bundle ID, or 'PID:12345'"
                ),
                .commandOption(
                    "pid",
                    help: "Target application by process ID"
                ),
                .commandOption(
                    "wait",
                    help: "Wait between quit and launch (default 2s; bare values are milliseconds)"
                ),
            ],
            flags: [
                .commandFlag(
                    "force",
                    help: "Force quit (doesn't save changes)"
                ),
                .commandFlag(
                    "waitUntilReady",
                    help: "Wait until the app is ready after launch"
                ),
                .commandFlag(
                    "foreground",
                    help: "Required explicit foreground consent for relaunch"
                ),
            ]
        )
    }
}

extension AppCommand.FocusSubcommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            arguments: [
                .make(label: "app", help: "Application to focus", isOptional: true),
            ],
            options: [
                .commandOption("app", help: "Application to focus", long: "app"),
                .commandOption("pid", help: "Target application by process ID", long: "pid"),
            ],
            flags: [
                .commandFlag(
                    "foreground",
                    help: "Required explicit foreground consent for focusing an application"
                ),
            ]
        )
    }
}
