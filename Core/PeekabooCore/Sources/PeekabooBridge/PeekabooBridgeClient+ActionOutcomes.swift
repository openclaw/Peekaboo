import Foundation
import PeekabooAutomationKit
import PeekabooFoundation

extension PeekabooBridgeClient {
    public func foregroundModifierClickWithOutcome(
        _ request: ForegroundModifierClickRequest) async throws
        -> UIAutomationActionResult<ForegroundModifierClickResult>
    {
        try await self.actionResult(
            for: .foregroundModifierClick(.init(request: request)),
            expectedResponse: "foreground modifier-click",
            requiresTargetIdentity: true,
            operationReceiptRequirement: .required)
        { response in
            guard case let .foregroundModifierClickResult(result) = response else { return nil }
            return result
        }
    }

    public func typeActionsByFocusingPixelWithOutcome(
        _ request: ExactWindowPixelFocusTypeRequest) async throws -> UIAutomationActionResult<TypeResult>
    {
        try await self.typeActionResult(
            for: .exactWindowPixelFocusType(.init(request: request)),
            requiresTargetIdentity: true,
            operationReceiptRequirement: .required)
    }

    public func clickWithOutcome(
        target: ClickTarget,
        clickType: ClickType,
        snapshotId: String?) async throws -> UIAutomationActionResult<Void>
    {
        try await self.voidActionResult(
            for: .click(.init(target: target, clickType: clickType, snapshotId: snapshotId)),
            expectedResponse: "click")
    }

    public func clickWithOutcome(
        target: ClickTarget,
        clickType: ClickType,
        snapshotId: String?,
        targetProcessIdentifier: pid_t) async throws -> UIAutomationActionResult<Void>
    {
        if let expectedIdentity = Self.currentProcessIdentity(targetProcessIdentifier) {
            return try await self.clickWithOutcome(
                target: target,
                clickType: clickType,
                snapshotId: snapshotId,
                expectedProcessIdentity: expectedIdentity)
        }
        return try await self.voidActionResult(
            for: .targetedClick(.init(
                target: target,
                clickType: clickType,
                snapshotId: snapshotId,
                targetProcessIdentifier: Int32(targetProcessIdentifier))),
            expectedResponse: "targeted click")
    }

    public func clickWithOutcome(
        target: ClickTarget,
        clickType: ClickType,
        snapshotId: String?,
        expectedProcessIdentity: ApplicationProcessIdentity) async throws -> UIAutomationActionResult<Void>
    {
        try await self.clickWithOutcome(
            target: target,
            clickType: clickType,
            snapshotId: snapshotId,
            expectedProcessIdentity: expectedProcessIdentity,
            allowsAccessibilityValueDelivery:
            self.targetedClickAccessibilityValueDeliveryEnabled ? true : nil)
    }

    public func clickWithOutcome(
        target: ClickTarget,
        clickType: ClickType,
        snapshotId: String?,
        expectedProcessIdentity: ApplicationProcessIdentity,
        allowsAccessibilityValueDelivery: Bool) async throws -> UIAutomationActionResult<Void>
    {
        try await self.clickWithOutcome(
            target: target,
            clickType: clickType,
            snapshotId: snapshotId,
            expectedProcessIdentity: expectedProcessIdentity,
            allowsAccessibilityValueDelivery: Optional(allowsAccessibilityValueDelivery))
    }

    private func clickWithOutcome(
        target: ClickTarget,
        clickType: ClickType,
        snapshotId: String?,
        expectedProcessIdentity: ApplicationProcessIdentity,
        allowsAccessibilityValueDelivery: Bool?) async throws -> UIAutomationActionResult<Void>
    {
        try await self.voidActionResult(
            for: .targetedClick(.init(
                target: target,
                clickType: clickType,
                snapshotId: snapshotId,
                targetProcessIdentifier: expectedProcessIdentity.processIdentifier,
                expectedProcessIdentity: expectedProcessIdentity,
                allowsAccessibilityValueDelivery: allowsAccessibilityValueDelivery)),
            expectedResponse: "generation-pinned click")
    }

    public func clickWithOutcome(
        target: ClickTarget,
        clickType: ClickType,
        snapshotId: String?,
        expectedWindowIdentity: WindowMutationIdentity,
        expectedWindowBounds: CGRect) async throws -> UIAutomationActionResult<Void>
    {
        try await self.clickWithOutcome(
            target: target,
            clickType: clickType,
            snapshotId: snapshotId,
            windowEvidence: ExactWindowClickEvidence(identity: expectedWindowIdentity, bounds: expectedWindowBounds),
            allowsAccessibilityValueDelivery:
            self.targetedClickAccessibilityValueDeliveryEnabled ? true : nil)
    }

    public func clickWithOutcome(
        target: ClickTarget,
        clickType: ClickType,
        snapshotId: String?,
        windowEvidence: ExactWindowClickEvidence,
        allowsAccessibilityValueDelivery: Bool) async throws -> UIAutomationActionResult<Void>
    {
        try await self.clickWithOutcome(
            target: target,
            clickType: clickType,
            snapshotId: snapshotId,
            windowEvidence: windowEvidence,
            allowsAccessibilityValueDelivery: Optional(allowsAccessibilityValueDelivery))
    }

    private func clickWithOutcome(
        target: ClickTarget,
        clickType: ClickType,
        snapshotId: String?,
        windowEvidence: ExactWindowClickEvidence,
        allowsAccessibilityValueDelivery: Bool?) async throws -> UIAutomationActionResult<Void>
    {
        try await self.voidActionResult(
            for: .targetedClick(.init(
                target: target,
                clickType: clickType,
                snapshotId: snapshotId,
                targetProcessIdentifier: windowEvidence.identity.ownerProcessIdentifier,
                targetWindowID: windowEvidence.identity.windowID,
                expectedWindowIdentity: windowEvidence.identity,
                expectedWindowBounds: windowEvidence.bounds,
                allowsAccessibilityValueDelivery: allowsAccessibilityValueDelivery)),
            expectedResponse: "exact-window click")
    }

    public func typeWithOutcome(
        text: String,
        target: String?,
        clearExisting: Bool,
        typingDelay: Int,
        snapshotId: String?) async throws -> UIAutomationActionResult<Void>
    {
        try await self.voidActionResult(
            for: .type(.init(
                text: text,
                target: target,
                clearExisting: clearExisting,
                typingDelay: typingDelay,
                snapshotId: snapshotId)),
            expectedResponse: "type")
    }

    public func typeActionsWithOutcome(
        _ actions: [TypeAction],
        cadence: TypingCadence,
        snapshotId: String?) async throws -> UIAutomationActionResult<TypeResult>
    {
        try await self.typeActionResult(for: .typeActions(.init(
            actions: actions,
            cadence: cadence,
            snapshotId: snapshotId)))
    }

    public func typeActionsWithOutcome(
        _ actions: [TypeAction],
        cadence: TypingCadence,
        snapshotId: String?,
        targetProcessIdentifier: pid_t) async throws -> UIAutomationActionResult<TypeResult>
    {
        if let expectedIdentity = Self.currentProcessIdentity(targetProcessIdentifier) {
            return try await self.typeActionsWithOutcome(
                actions,
                cadence: cadence,
                snapshotId: snapshotId,
                expectedProcessIdentity: expectedIdentity)
        }
        return try await self.typeActionResult(for: .targetedTypeActions(.init(
            actions: actions,
            cadence: cadence,
            snapshotId: snapshotId,
            targetProcessIdentifier: Int32(targetProcessIdentifier))))
    }

    public func typeActionsWithOutcome(
        _ actions: [TypeAction],
        cadence: TypingCadence,
        snapshotId: String?,
        expectedProcessIdentity: ApplicationProcessIdentity) async throws -> UIAutomationActionResult<TypeResult>
    {
        try await self.typeActionResult(for: .targetedTypeActions(.init(
            actions: actions,
            cadence: cadence,
            snapshotId: snapshotId,
            targetProcessIdentifier: expectedProcessIdentity.processIdentifier,
            expectedProcessIdentity: expectedProcessIdentity)))
    }

    public func typeActionsWithOutcome(
        _ actions: [TypeAction],
        cadence: TypingCadence,
        snapshotId: String?,
        expectedWindowIdentity: WindowMutationIdentity,
        expectedWindowBounds: CGRect) async throws -> UIAutomationActionResult<TypeResult>
    {
        try await self.typeActionResult(for: .exactWindowTargetedTypeActions(.init(
            actions: actions,
            cadence: cadence,
            snapshotId: snapshotId,
            expectedWindowIdentity: expectedWindowIdentity,
            expectedWindowBounds: expectedWindowBounds,
            expectedFocusedElement: nil)))
    }

    public func typeActionsWithOutcome(
        _ actions: [TypeAction],
        cadence: TypingCadence,
        snapshotId: String?,
        target: ExactWindowKeyboardTarget) async throws -> UIAutomationActionResult<TypeResult>
    {
        try await self.typeActionResult(for: .exactWindowTargetedTypeActions(.init(
            actions: actions,
            cadence: cadence,
            snapshotId: snapshotId,
            expectedWindowIdentity: target.windowIdentity,
            expectedWindowBounds: target.windowBounds,
            expectedFocusedElement: target.focusedElement)))
    }

    public func scrollWithOutcome(
        _ request: ScrollRequest) async throws -> UIAutomationActionResult<Void>
    {
        try request.validatePointSelector()
        let payload = PeekabooBridgeScrollRequest(request: request)
        let requiresAttestedTarget = !request.foreground
        return try await self.voidActionResult(
            for: request.foreground ? .scroll(payload) : .targetedScroll(payload),
            expectedResponse: "scroll",
            requiresTargetIdentity: requiresAttestedTarget,
            operationReceiptRequirement: requiresAttestedTarget ? .required : .whenAvailable)
    }

    public func hotkeyWithOutcome(
        keys: String,
        holdDuration: Int) async throws -> UIAutomationActionResult<Void>
    {
        try await self.voidActionResult(
            for: .hotkey(.init(keys: keys, holdDuration: holdDuration)),
            expectedResponse: "hotkey")
    }

    public func hotkeyWithOutcome(
        keys: String,
        holdDuration: Int,
        targetProcessIdentifier: pid_t) async throws -> UIAutomationActionResult<Void>
    {
        if let expectedIdentity = Self.currentProcessIdentity(targetProcessIdentifier) {
            return try await self.hotkeyWithOutcome(
                keys: keys,
                holdDuration: holdDuration,
                expectedProcessIdentity: expectedIdentity)
        }
        return try await self.voidActionResult(
            for: .targetedHotkey(.init(
                keys: keys,
                holdDuration: holdDuration,
                targetProcessIdentifier: Int32(targetProcessIdentifier))),
            expectedResponse: "targeted hotkey")
    }

    nonisolated static func currentProcessIdentity(
        _ processIdentifier: pid_t) -> ApplicationProcessIdentity?
    {
        SystemIdentityResolver.processStartIdentity(processIdentifier).map {
            ApplicationProcessIdentity(
                processIdentifier: processIdentifier,
                processStartIdentity: $0)
        }
    }

    public func hotkeyWithOutcome(
        keys: String,
        holdDuration: Int,
        expectedProcessIdentity: ApplicationProcessIdentity) async throws -> UIAutomationActionResult<Void>
    {
        try await self.voidActionResult(
            for: .targetedHotkey(.init(
                keys: keys,
                holdDuration: holdDuration,
                targetProcessIdentifier: expectedProcessIdentity.processIdentifier,
                expectedProcessIdentity: expectedProcessIdentity)),
            expectedResponse: "generation-pinned hotkey")
    }

    public func hotkeyWithOutcome(
        keys: String,
        holdDuration: Int,
        expectedWindowIdentity: WindowMutationIdentity,
        expectedWindowBounds: CGRect) async throws -> UIAutomationActionResult<Void>
    {
        try await self.voidActionResult(
            for: .exactWindowTargetedHotkey(.init(
                keys: keys,
                holdDuration: holdDuration,
                expectedWindowIdentity: expectedWindowIdentity,
                expectedWindowBounds: expectedWindowBounds,
                expectedFocusedElement: nil)),
            expectedResponse: "exact-window hotkey")
    }

    public func hotkeyWithOutcome(
        keys: String,
        holdDuration: Int,
        target: ExactWindowKeyboardTarget) async throws -> UIAutomationActionResult<Void>
    {
        try await self.voidActionResult(
            for: .exactWindowTargetedHotkey(.init(
                keys: keys,
                holdDuration: holdDuration,
                expectedWindowIdentity: target.windowIdentity,
                expectedWindowBounds: target.windowBounds,
                expectedFocusedElement: target.focusedElement)),
            expectedResponse: "focused exact-window hotkey")
    }

    public func hotkeyWithOutcome(
        keys: String,
        holdDuration: Int,
        target: UIAutomationTarget.ExactWindow,
        clipboardClaim: GeneralPasteboardWriteClaim,
        preparation: BackgroundWindowKeyboardPreparationMode? = nil) async throws -> UIAutomationActionResult<Void>
    {
        try await self.voidActionResult(
            for: .exactWindowTargetedHotkey(.init(
                keys: keys,
                holdDuration: holdDuration,
                expectedWindowIdentity: target.identity,
                expectedWindowBounds: target.bounds,
                expectedFocusedElement: target.focusedElement,
                clipboardClaim: clipboardClaim,
                backgroundPreparation: preparation)),
            expectedResponse: "clipboard-guarded exact-window paste",
            requiresTargetIdentity: true,
            operationReceiptRequirement: .required)
    }

    public func setValueWithOutcome(
        target: String,
        value: UIElementValue,
        snapshotId: String?) async throws -> UIAutomationActionResult<ElementActionResult>
    {
        try await self.actionResult(
            for: .setValue(.init(target: target, value: value, snapshotId: snapshotId)),
            expectedResponse: "setValue",
            requiresTargetIdentity: true,
            operationReceiptRequirement: .required)
        { response in
            guard case let .elementActionResult(result) = response else { return nil }
            return result
        }
    }

    public func selectText(
        target: String,
        request: TextSelectionRequest,
        snapshotId: String?) async throws -> UIAutomationActionResult<ElementActionResult>
    {
        let result: UIAutomationActionResult<ElementActionResult> = try await self.actionResult(
            for: .selectText(.init(target: target, request: request, snapshotId: snapshotId)),
            expectedResponse: "selectText",
            requiresTargetIdentity: true,
            operationReceiptRequirement: .required)
        { response in
            guard case let .elementActionResult(result) = response else { return nil }
            return result
        }
        guard result.targetIdentity?.exactWindow != nil else {
            throw DesktopActionFailure.indeterminate(
                route: .bridge,
                delivery: result.outcome?.delivery,
                evidence: .completionUnknown,
                unitCount: result.outcome?.dispatchState.unitCount ?? .one,
                message: "The selection host returned no exact-window target receipt.",
                hint: "Observe the target before retrying.")
                .attributed(to: result.targetIdentity?.actionTargetReceipt)
        }
        return result
    }

    public func performActionWithOutcome(
        target: String,
        actionName: String,
        snapshotId: String?) async throws -> UIAutomationActionResult<ElementActionResult>
    {
        try await self.actionResult(
            for: .performAction(.init(target: target, actionName: actionName, snapshotId: snapshotId)),
            expectedResponse: "performAction",
            requiresTargetIdentity: true,
            operationReceiptRequirement: .required)
        { response in
            guard case let .elementActionResult(result) = response else { return nil }
            return result
        }
    }

    private func typeActionResult(
        for request: PeekabooBridgeRequest,
        requiresTargetIdentity: Bool = false,
        operationReceiptRequirement: PeekabooBridgeOperationReceiptRequirement = .whenAvailable) async throws
        -> UIAutomationActionResult<TypeResult>
    {
        try await self.actionResult(
            for: request,
            expectedResponse: "type actions",
            requiresTargetIdentity: requiresTargetIdentity,
            operationReceiptRequirement: operationReceiptRequirement)
        { response in
            guard case let .typeResult(result) = response else { return nil }
            return result
        }
    }

    static func hotkeyRequestTimeout(
        for request: PeekabooBridgeRequest,
        defaultTimeoutSec: TimeInterval) -> TimeInterval?
    {
        let holdMilliseconds: Int
        switch request {
        case let .hotkey(payload): holdMilliseconds = payload.holdDuration
        case let .targetedHotkey(payload): holdMilliseconds = payload.holdDuration
        case let .exactWindowTargetedHotkey(payload): holdMilliseconds = payload.holdDuration
        default: return nil
        }

        guard defaultTimeoutSec.isFinite, defaultTimeoutSec > 0,
              holdMilliseconds > 0, UInt64(holdMilliseconds) <= UInt64.max / 1_000_000
        else { return nil }
        return max(defaultTimeoutSec, Double(holdMilliseconds) / 1000 + 3)
    }

    func voidActionResult(
        for request: PeekabooBridgeRequest,
        expectedResponse: String,
        requiresTargetIdentity: Bool = false,
        timeoutSec: TimeInterval? = nil,
        operationReceiptRequirement: PeekabooBridgeOperationReceiptRequirement = .whenAvailable) async throws
        -> UIAutomationActionResult<Void>
    {
        try await self.actionResult(
            for: request,
            expectedResponse: expectedResponse,
            requiresTargetIdentity: requiresTargetIdentity,
            timeoutSec: timeoutSec ?? Self.hotkeyRequestTimeout(
                for: request,
                defaultTimeoutSec: self.requestTimeoutSec),
            operationReceiptRequirement: operationReceiptRequirement)
        { response in
            guard case .ok = response else { return nil }
            return ()
        }
    }

    func actionResult<Payload: Sendable>(
        for request: PeekabooBridgeRequest,
        expectedResponse: String,
        requiresTargetIdentity: Bool = false,
        timeoutSec: TimeInterval? = nil,
        operationReceiptRequirement: PeekabooBridgeOperationReceiptRequirement = .whenAvailable,
        extract: (PeekabooBridgeResponse) -> Payload?) async throws -> UIAutomationActionResult<Payload>
    {
        try await self.actionResultWithTransportProvenance(
            for: request,
            expectedResponse: expectedResponse,
            requiresTargetIdentity: requiresTargetIdentity,
            timeoutSec: timeoutSec,
            operationReceiptRequirement: operationReceiptRequirement,
            extract: extract).result
    }

    func actionResultWithTransportProvenance<Payload: Sendable>(
        for request: PeekabooBridgeRequest,
        expectedResponse: String,
        requiresTargetIdentity: Bool = false,
        timeoutSec: TimeInterval? = nil,
        operationReceiptRequirement: PeekabooBridgeOperationReceiptRequirement = .whenAvailable,
        extract: (PeekabooBridgeResponse) -> Payload?) async throws
        -> PeekabooBridgeActionResultWithTransportProvenance<Payload>
    {
        if requiresTargetIdentity, self.usesExplicitReceiptlessTransport() {
            throw DesktopActionFailure.preDispatchRefusal(
                route: .bridge,
                reason: .runtimeIncompatible,
                message: "\(expectedResponse) requires an attested exact-target result.",
                hint: "Update the Bridge host to protocol 1.29 before retrying this mutation.")
        }
        let reply = try await self.sendCarryingActionOutcome(
            request,
            timeoutSec: timeoutSec,
            operationReceiptRequirement: operationReceiptRequirement)
        if case let .error(envelope) = reply.response {
            try Self.throwActionFailureOrEnvelope(envelope)
        }
        guard let payload = extract(reply.response) else {
            throw PeekabooBridgeErrorEnvelope(
                code: .invalidRequest,
                message: "Unexpected \(expectedResponse) response")
        }
        if requiresTargetIdentity, reply.targetIdentity == nil {
            throw DesktopActionFailure.indeterminate(
                route: reply.outcome?.outcome.route ?? .bridge,
                delivery: reply.outcome?.outcome.delivery,
                evidence: .completionUnknown,
                unitCount: reply.outcome?.outcome.dispatchState.unitCount,
                message: "\(expectedResponse) returned without its attested exact target.",
                hint: "Observe the target before retrying and update the Bridge host.")
        }
        return PeekabooBridgeActionResultWithTransportProvenance(
            result: UIAutomationActionResult(
                payload: payload,
                outcome: reply.outcome?.outcome,
                targetIdentity: reply.targetIdentity,
                selectedLeafEvidence: reply.selectedLeafEvidence),
            hasVerifiedOperationReceipt: reply.hasVerifiedOperationReceipt)
    }
}

struct PeekabooBridgeActionResultWithTransportProvenance<Payload: Sendable>: Sendable {
    let result: UIAutomationActionResult<Payload>
    let hasVerifiedOperationReceipt: Bool
}
