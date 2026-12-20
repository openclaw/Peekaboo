import Foundation
import PeekabooAutomation
import PeekabooFoundation
import Testing
@testable import PeekabooCLI

@Suite("TypeCommand Chromium background fallback")
struct TypeCommandChromiumFallbackTests {
    private func makeTarget() throws -> UIAutomationTarget {
        let identity = WindowMutationIdentity(
            windowID: 42,
            ownerProcessIdentifier: 1234,
            ownerProcessStartIdentity: 99)
        let exactWindow = try UIAutomationTarget.ExactWindow(
            identity: identity,
            bounds: CGRect(x: 0, y: 0, width: 100, height: 100))
        return .exactWindow(exactWindow)
    }

    private func missingFocusError() -> PeekabooError {
        .invalidInput(field: "target", reason: FocusedElementReceiptError.noFocusedElement.localizedDescription)
    }

    @Test
    func `Chromium window without a focused element falls back to process-level keys in background-only mode`() throws {
        setenv(BackgroundOnlyPolicy.environmentKey, "1", 1)
        defer { unsetenv(BackgroundOnlyPolicy.environmentKey) }

        let fallback = KeyboardDeliverySupport.processKeyboardFallback(for: try self.makeTarget(), after: self.missingFocusError())
        guard case let .process(process) = fallback else {
            Issue.record("Expected a process-level keyboard target")
            return
        }
        #expect(process.processIdentifier == 1234)
        #expect(process.identity == ApplicationProcessIdentity(processIdentifier: 1234, processStartIdentity: 99))
    }

    @Test
    func `Fallback stays off outside background-only mode`() throws {
        unsetenv(BackgroundOnlyPolicy.environmentKey)
        #expect(KeyboardDeliverySupport.processKeyboardFallback(for: try self.makeTarget(), after: self.missingFocusError()) == nil)
    }

    @Test
    func `Fallback ignores unrelated refusals`() throws {
        setenv(BackgroundOnlyPolicy.environmentKey, "1", 1)
        defer { unsetenv(BackgroundOnlyPolicy.environmentKey) }
        let otherError = PeekabooError.invalidInput(field: "target", reason: "some other refusal")
        #expect(KeyboardDeliverySupport.processKeyboardFallback(for: try self.makeTarget(), after: otherError) == nil)
    }
}
