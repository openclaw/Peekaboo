import Foundation
import PeekabooFoundation

struct ExactLiteralTypingEffectConfirmationTiming: Sendable {
    static let live = Self(
        timeout: .milliseconds(250),
        interval: .milliseconds(20),
        maximumSampleCount: 32,
        now: { ContinuousClock.now },
        sleep: { try await ContinuousClock().sleep(for: $0) })

    let timeout: Duration
    let interval: Duration
    let maximumSampleCount: Int
    let now: @MainActor @Sendable () -> ContinuousClock.Instant
    let sleep: @MainActor @Sendable (Duration) async throws -> Void

    init(
        timeout: Duration,
        interval: Duration,
        maximumSampleCount: Int = 32,
        now: @escaping @MainActor @Sendable () -> ContinuousClock.Instant,
        sleep: @escaping @MainActor @Sendable (Duration) async throws -> Void)
    {
        precondition(timeout > .zero)
        precondition(interval > .zero)
        precondition(maximumSampleCount > 0)
        self.timeout = timeout
        self.interval = interval
        self.maximumSampleCount = maximumSampleCount
        self.now = now
        self.sleep = sleep
    }
}

/// Text values stay inside the operation lane and are never added to public results or logs.
struct ExactLiteralTypingEffectConfirmation {
    let focusedElement: FocusedElementIdentity
    let processStartIdentity: UInt64
    private let windowBounds: CGRect
    private let literal: String
    private let clearsField: Bool

    static func plan(
        actions: [TypeAction],
        target: UIAutomationTarget.ExactWindow) -> Self?
    {
        guard let focusedElement = target.focusedElement,
              focusedElement.role != "AXSecureTextField",
              TypeAction.supportsLiteralValueReadback(actions)
        else { return nil }

        var literal = ""
        for action in actions {
            if case let .text(text) = action {
                literal += text
            }
        }
        return Self(
            focusedElement: focusedElement,
            processStartIdentity: target.identity.ownerProcessStartIdentity,
            windowBounds: target.bounds,
            literal: literal,
            clearsField: actions.first?.isClear == true)
    }

    func readableValue(
        from observation: Result<ExactWindowFocusSnapshot, FocusedElementReceiptError>,
        retainedElement: RetainedFocusElement? = nil) -> String?
    {
        guard case let .success(snapshot) = observation,
              DetachedExactWindowFocusReader.allowsValueRead(snapshot),
              let role = snapshot.role,
              let windowID = snapshot.windowID,
              !snapshot.frame.isEmpty,
              self.windowBounds.contains(CGPoint(x: snapshot.frame.midX, y: snapshot.frame.midY)),
              retainedElement == nil || snapshot.nativeElement == retainedElement
        else { return nil }
        let actual = FocusedElementIdentity(
            processIdentifier: snapshot.processIdentifier,
            windowID: windowID,
            role: role,
            title: snapshot.title,
            identifier: snapshot.identifier,
            frame: snapshot.frame)
        guard FocusedElementReceiptResolver.matches(
            actual,
            expected: self.focusedElement,
            phase: retainedElement == nil ? .initial : .continuation)
        else { return nil }
        return snapshot.value
    }

    func confirmedOutcome(
        from outcome: DesktopActionOutcome,
        previousValue: String,
        selection: TextSelectionRange? = nil,
        observedValue: String) -> DesktopActionOutcome
    {
        guard let delivery = outcome.delivery,
              outcome.state == .dispatchedUnverified,
              Self.supportsExactBackgroundDelivery(delivery),
              let expected = self.expectedChange(from: previousValue, selection: selection),
              observedValue.utf8.elementsEqual(expected.utf8)
        else { return outcome }
        return .confirmedChange(
            route: outcome.route,
            delivery: delivery,
            unitCount: outcome.dispatchState.unitCount)
    }

    func expectedChange(from value: String, selection: TextSelectionRange?) -> String? {
        let expected: String
        if self.clearsField {
            expected = self.literal
        } else {
            guard let selection,
                  let edit = try? BackgroundInputDriver.FocusedTextSelection(
                      in: value,
                      selection: selection.nativeRange)
            else { return nil }
            expected = edit.replacing(with: self.literal).text
        }
        return value.utf8.elementsEqual(expected.utf8) ? nil : expected
    }

    private static func supportsExactBackgroundDelivery(_ delivery: DesktopActionOutcome.Delivery) -> Bool {
        guard delivery.mode == .background else { return false }
        switch delivery.mechanism {
        case .windowTargetedEvents, .accessibilityValue, .composite:
            return true
        default:
            return false
        }
    }
}
