import Testing
@testable import PeekabooFoundation

struct BackgroundOnlyPolicyTests {
    @Test
    func `disabled when the environment variable is missing or not truthy`() {
        #expect(!BackgroundOnlyPolicy.isEnabled(in: [:]))
        #expect(!BackgroundOnlyPolicy.isEnabled(in: ["PEEKABOO_BACKGROUND_ONLY": "0"]))
        #expect(!BackgroundOnlyPolicy.isEnabled(in: ["PEEKABOO_BACKGROUND_ONLY": "no"]))
    }

    @Test
    func `enabled for truthy values regardless of case and whitespace`() {
        for value in ["1", "true", "TRUE", " yes ", "On"] {
            #expect(BackgroundOnlyPolicy.isEnabled(in: ["PEEKABOO_BACKGROUND_ONLY": value]))
        }
    }
}
