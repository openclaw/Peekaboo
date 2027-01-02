import Commander

extension SeeCommand: CommanderSignatureProviding {
    static func commanderSignature() -> CommandSignature {
        CommandSignature(
            options: [
                .commandOption(
                    "app",
                    help: "Application name or bundle ID; mutually exclusive with --pid (also: menubar, frontmost)"
                ),
                .commandOption(
                    "pid",
                    help: "Target application by process ID; mutually exclusive with --app"
                ),
                .commandOption(
                    "windowTitle",
                    help: "Window title selector; requires --app or --pid"
                ),
                .commandOption(
                    "windowIndex",
                    help: "Window index selector; requires --app or --pid"
                ),
                .commandOption(
                    "windowId",
                    help: "CoreGraphics window ID; may be used without --app/--pid "
                        + "(from `peekaboo window list --json`)"
                ),
                .commandOption(
                    "mode",
                    help: "Capture mode (screen, window, frontmost, multi, area)"
                ),
                .commandOption(
                    "region",
                    help: "Region for area captures as x,y,width,height"
                ),
                .commandOption(
                    "roi",
                    help: "Exact-window crop as x,y,width,height in window-local logical points"
                ),
                .commandOption(
                    "format",
                    help: "Image format (png or jpg)"
                ),
                .make(
                    label: "path",
                    names: [
                        .long("path"),
                        .aliasLong("save"),
                        .aliasLong("output"),
                        .short("o"),
                    ],
                    help: "Output screenshot path; pixel-only captures default to the configured save directory "
                        + "(aliases: --save, --output, -o)",
                    parsing: .singleValue
                ),
                .commandOption(
                    "captureEngine",
                    help: "Capture engine on the selected host: auto|classic|cg|modern|sckit; " +
                        "--no-remote --capture-engine modern requests caller-local ownership and refuses on contention"
                ),
                .commandOption(
                    "screenIndex",
                    help: "Specific screen index to capture (0-based)"
                ),
                .commandOption(
                    "analyze",
                    help: "Analyze captured content with AI"
                ),
                .commandOption(
                    "timeout",
                    help: "Overall timeout; bare values are milliseconds (default: 20s, or 60s with --analyze)"
                ),
                .commandOption(
                    "depth",
                    help: "Maximum AX traversal depth (env: PEEKABOO_AX_MAX_DEPTH)"
                ),
                .commandOption(
                    "maxElements",
                    help: "Maximum AX elements to collect (env: PEEKABOO_AX_MAX_ELEMENTS)"
                ),
                .commandOption(
                    "maxChildren",
                    help: "Maximum AX children per node (env: PEEKABOO_AX_MAX_CHILDREN)"
                ),
            ],
            flags: [
                .commandFlag(
                    "annotate",
                    help: "Generate annotated screenshot with interaction markers"
                ),
                .commandFlag(
                    "retina",
                    help: "Capture at native Retina resolution instead of 1x logical"
                ),
                .commandFlag(
                    "noElements",
                    help: "Skip element detection; exact --window-id captures still publish a coordinate receipt"
                ),
                .commandFlag(
                    "ocr",
                    help: "Add host-local Vision OCR text to the accessibility element map"
                ),
                .commandFlag(
                    "fresh",
                    help: "Require a fresh, uncached Accessibility tree for this observation"
                ),
                .commandFlag(
                    "tree",
                    help: "Print the accessibility text tree"
                ),
                .commandFlag(
                    "noScreenshot",
                    help: "Skip image capture; requires --tree"
                ),
                .commandFlag(
                    "menubar",
                    help: "Capture menu bar popovers via window list + OCR"
                ),
                .commandFlag(
                    "webFocus",
                    help: "Allow an AXPress web-content focus retry for sparse Chromium/Tauri trees"
                ),
                .commandFlag(
                    "noWebFocus",
                    help: "Deprecated no-op; web-content focus retries are disabled by default"
                ),
                .commandFlag(
                    "allowDisplayFallback",
                    help: "For a non-shareable --window-id, capture the display region at the window bounds " +
                        "as an area capture (overlapping windows may be visible)"
                ),
            ]
        )
    }
}
