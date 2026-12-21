import Testing

struct CLITestEnvironmentTests {
    @Test(arguments: [
        ("RUN_AUTOMATION_READ", true, false),
        ("RUN_AUTOMATION_ACTIONS", false, true),
        ("RUN_AUTOMATION_TESTS", true, true),
        ("RUN_LOCAL_TESTS", true, true),
        ("PEEKABOO_RUN_INPUT_AUTOMATION_TESTS", false, false),
        ("PEEKABOO_INCLUDE_AUTOMATION_TESTS", false, false),
    ])
    func `automation selectors respect the compiler configuration`(key: String, read: Bool, actions: Bool) {
        let selection = CLITestEnvironment(environment: [key: "TrUe"])
        #if PEEKABOO_SKIP_AUTOMATION
        #expect(!selection.allowsRead)
        #expect(!selection.allowsActions)
        #else
        #expect(selection.allowsRead == read)
        #expect(selection.allowsActions == actions)
        #endif
        #expect(!selection.allowsDisplayCapture)
    }

    @Test(arguments: ["false", "1", "TRUE", "TrUe", "true"])
    func `full display capture requires actions and exact ambient consent`(consent: String) {
        let ambient = "PEEKABOO_INCLUDE_AMBIENT_STATE_TESTS"
        let readOnly = CLITestEnvironment(environment: ["RUN_AUTOMATION_READ": "true", ambient: consent])
        #expect(!readOnly.allowsDisplayCapture)

        let local = CLITestEnvironment(environment: ["RUN_LOCAL_TESTS": "true", ambient: consent])
        #if PEEKABOO_SKIP_AUTOMATION
        #expect(!local.allowsDisplayCapture)
        #else
        #expect(local.allowsDisplayCapture == (consent == "true"))
        #endif
    }
}
