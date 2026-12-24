import AppKit
@preconcurrency import AXorcist
import CoreGraphics
import Foundation
import os.log
import PeekabooFoundation

private struct PixelFocusSnapshotPreparationFailure: Error {
    let causeDescription: String
}

private struct PixelFocusSnapshotPreparationCancellation: Error {}

private struct PixelFocusActionPreDispatchCancellation: Error {}

private struct PixelFocusActionPreDispatchFailure: Error {
    let causeDescription: String
}

@MainActor
private final class PixelFocusPlanEntryState {
    var entered = false
}

struct TypeActionDispatchSummary: Equatable, Sendable {
    let dispatchedUnitCount: Int
    let keyPressCount: Int
    let delivery: DesktopActionOutcome.Delivery?
    let fallbackReason: UIInputFallbackReason?

    static let noChange = Self(dispatchedUnitCount: 0, keyPressCount: 0, delivery: nil, fallbackReason: nil)

    static func dispatched(
        delivery: DesktopActionOutcome.Delivery,
        keyPressCount: Int,
        unitCount: Int = 1,
        fallbackReason: UIInputFallbackReason? = nil) -> Self
    {
        Self(
            dispatchedUnitCount: unitCount,
            keyPressCount: keyPressCount,
            delivery: delivery,
            fallbackReason: fallbackReason)
    }
}

private struct TypeActionDeliverySummary {
    let mode: DesktopActionOutcome.Delivery.Mode
    private(set) var delivery: DesktopActionOutcome.Delivery?
    private(set) var fallbackReason: UIInputFallbackReason?

    mutating func record(_ dispatch: TypeActionDispatchSummary) {
        self.fallbackReason = self.fallbackReason ?? dispatch.fallbackReason
        guard let next = dispatch.delivery else { return }
        if let current = self.delivery, current != next {
            self.delivery = .init(mechanism: .composite, mode: self.mode)
        } else {
            self.delivery = next
        }
    }
}

/// Service for handling typing and text input operations
typealias TypeServiceExactFocusedValueRunner = @Sendable (
    pid_t,
    UInt64,
    Duration,
    @escaping @Sendable () -> Result<ExactWindowFocusSnapshot, FocusedElementReceiptError>) async
    -> Result<ExactWindowFocusSnapshot, FocusedElementReceiptError>?

@MainActor
public final class TypeService {
    struct TypeExecutionSummary {
        let result: UIInputExecutionResult
        let typedIntoSecureField: Bool
    }

    struct TypeActionExecutionSummary {
        let result: TypeResult
        let executionResult: UIInputExecutionResult
        let typedIntoSecureField: Bool
    }

    private struct TypeActionPayloadSummary {
        let result: TypeResult
        let typedIntoSecureField: Bool
        let dispatchedUnitCount: Int
        let delivery: DesktopActionOutcome.Delivery?
        let fallbackReason: UIInputFallbackReason?
    }

    private let logger = Logger(subsystem: "boo.peekaboo.core", category: "TypeService")
    let snapshotManager: any SnapshotManagerProtocol
    private let clickService: ClickService
    let cadenceRandom: any TypingCadenceRandomSource
    let inputPolicy: UIInputPolicy
    private let actionInputDriver: any ActionInputDriving
    private let syntheticInputDriver: any SyntheticInputDriving
    private let automationElementResolver: any AutomationElementResolving
    private let focusedElementSecurityProbe: @MainActor (pid_t?) -> Bool
    private let focusedUIElementReader: @MainActor () throws -> AXUIElement
    private let legacyTextInputRouteResolver: @MainActor (AXUIElement) -> TextInputRoute
    let foregroundKeyEventPoster: @MainActor (CGEvent) -> Void
    private let targetedCharacterTyper: (@MainActor (
        Character,
        pid_t,
        DesktopActionOutcome.Delivery) throws -> TypeActionDispatchSummary)?
    private let targetedSpecialKeyTyper: (@MainActor (
        PeekabooFoundation.SpecialKey,
        pid_t,
        DesktopActionOutcome.Delivery) throws -> TypeActionDispatchSummary)?
    private let targetedInputDriver: TargetedTypeInputDriver
    private let targetBundleIdentifier: @MainActor (pid_t) -> String?
    private let desktopOperationExecutor: DesktopOperationExecutor
    private let operationFinalizer: @MainActor () -> Void
    private let pixelFocusReceiptPlanner: @MainActor @Sendable (String) async throws -> SnapshotTargetReceiptPlan
    private let pixelFocusPlanEntryHook: @MainActor @Sendable () async throws -> Void
    private let exactFocusedElementValueReader: @Sendable (FocusedElementIdentity, RetainedFocusElement?)
        -> Result<ExactWindowFocusSnapshot, FocusedElementReceiptError>
    private let exactFocusedValueRunner: TypeServiceExactFocusedValueRunner
    private let processStartIdentityProvider: @Sendable (pid_t) -> UInt64?
    private let effectConfirmationTiming: ExactLiteralTypingEffectConfirmationTiming

    public convenience init(
        snapshotManager: (any SnapshotManagerProtocol)? = nil,
        clickService: ClickService? = nil,
        inputPolicy: UIInputPolicy = .currentBehavior)
    {
        self.init(
            snapshotManager: snapshotManager,
            clickService: clickService,
            inputPolicy: inputPolicy,
            actionInputDriver: ActionInputDriver(),
            syntheticInputDriver: SyntheticInputDriver(),
            automationElementResolver: AutomationElementResolver())
    }

    convenience init(
        snapshotManager: (any SnapshotManagerProtocol)? = nil,
        clickService: ClickService? = nil,
        inputPolicy: UIInputPolicy = .currentBehavior,
        actionInputDriver: any ActionInputDriving = ActionInputDriver(),
        syntheticInputDriver: any SyntheticInputDriving = SyntheticInputDriver(),
        automationElementResolver: any AutomationElementResolving = AutomationElementResolver(),
        exactFocusedElementValueReader: @escaping @Sendable (FocusedElementIdentity, RetainedFocusElement?)
            -> Result<ExactWindowFocusSnapshot, FocusedElementReceiptError> = DetachedExactWindowFocusReader.readValue,
        exactFocusedValueRunner: @escaping TypeServiceExactFocusedValueRunner =
            TypeService.runExactFocusedValueObservation,
        processStartIdentityProvider: @escaping @Sendable (pid_t) -> UInt64? =
            SystemIdentityResolver.processStartIdentity,
        desktopOperationExecutor: DesktopOperationExecutor = DesktopOperationExecutor(),
        operationFinalizer: @escaping @MainActor () -> Void = {})
    {
        self.init(
            snapshotManager: snapshotManager,
            clickService: clickService,
            inputPolicy: inputPolicy,
            actionInputDriver: actionInputDriver,
            syntheticInputDriver: syntheticInputDriver,
            automationElementResolver: automationElementResolver,
            randomSource: SystemTypingCadenceRandomSource(),
            focusedElementSecurityProbe: Self.focusedElementIsSecureField,
            exactFocusedElementValueReader: exactFocusedElementValueReader,
            exactFocusedValueRunner: exactFocusedValueRunner,
            processStartIdentityProvider: processStartIdentityProvider,
            desktopOperationExecutor: desktopOperationExecutor,
            operationFinalizer: operationFinalizer)
    }

    init(
        snapshotManager: (any SnapshotManagerProtocol)? = nil,
        clickService: ClickService? = nil,
        inputPolicy: UIInputPolicy = .currentBehavior,
        actionInputDriver: any ActionInputDriving = ActionInputDriver(),
        syntheticInputDriver: any SyntheticInputDriving = SyntheticInputDriver(),
        automationElementResolver: any AutomationElementResolving = AutomationElementResolver(),
        randomSource: any TypingCadenceRandomSource,
        focusedElementSecurityProbe: @escaping @MainActor (pid_t?) -> Bool = TypeService.focusedElementIsSecureField,
        focusedUIElementReader: @escaping @MainActor () throws -> AXUIElement = TypeService.readCurrentFocusedElement,
        legacyTextInputRouteResolver: @escaping @MainActor (AXUIElement) -> TextInputRoute = {
            TextInputRoute.resolve(focusedElement: $0)
        },
        foregroundKeyEventPoster: @escaping @MainActor (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) },
        targetedCharacterTyper: (@MainActor (
            Character,
            pid_t,
            DesktopActionOutcome.Delivery) throws -> TypeActionDispatchSummary)? = nil,
        targetedSpecialKeyTyper: (@MainActor (
            PeekabooFoundation.SpecialKey,
            pid_t,
            DesktopActionOutcome.Delivery) throws -> TypeActionDispatchSummary)? = nil,
        targetedKeyTapper: (@MainActor (CGKeyCode, CGEventFlags, pid_t) throws -> Void)? = nil,
        targetedTextReplacer: (@MainActor (
            String,
            pid_t,
            UIAutomationTarget.ExactWindow?,
            KeyboardFocusValidationPhase,
            Element?) async throws -> FocusedTextKeyDispatch)? = nil,
        targetedInputDriver: TargetedTypeInputDriver = TargetedTypeInputDriver(),
        targetBundleIdentifier: @escaping @MainActor (pid_t) -> String? = {
            NSRunningApplication(processIdentifier: $0)?.bundleIdentifier
        },
        exactFocusedElementValueReader: @escaping @Sendable (FocusedElementIdentity, RetainedFocusElement?)
            -> Result<ExactWindowFocusSnapshot, FocusedElementReceiptError> = DetachedExactWindowFocusReader.readValue,
        exactFocusedValueRunner: @escaping TypeServiceExactFocusedValueRunner =
            TypeService.runExactFocusedValueObservation,
        processStartIdentityProvider: @escaping @Sendable (pid_t) -> UInt64? =
            SystemIdentityResolver.processStartIdentity,
        desktopOperationExecutor: DesktopOperationExecutor = DesktopOperationExecutor(),
        operationFinalizer: @escaping @MainActor () -> Void = {},
        pixelFocusReceiptPlanner: (@MainActor @Sendable (String) async throws -> SnapshotTargetReceiptPlan)? = nil,
        pixelFocusPlanEntryHook: @escaping @MainActor @Sendable () async throws -> Void = {},
        effectConfirmationTiming: ExactLiteralTypingEffectConfirmationTiming = .live)
    {
        let manager = snapshotManager ?? SnapshotManager()
        self.snapshotManager = manager
        self.clickService = clickService ?? ClickService(
            snapshotManager: manager,
            inputPolicy: inputPolicy,
            actionInputDriver: actionInputDriver,
            syntheticInputDriver: syntheticInputDriver,
            automationElementResolver: automationElementResolver,
            desktopOperationExecutor: desktopOperationExecutor,
            operationFinalizer: operationFinalizer)
        self.inputPolicy = inputPolicy
        self.actionInputDriver = actionInputDriver
        self.syntheticInputDriver = syntheticInputDriver
        self.automationElementResolver = automationElementResolver
        self.cadenceRandom = randomSource
        self.focusedElementSecurityProbe = focusedElementSecurityProbe
        self.focusedUIElementReader = focusedUIElementReader
        self.legacyTextInputRouteResolver = legacyTextInputRouteResolver
        self.foregroundKeyEventPoster = foregroundKeyEventPoster
        self.targetedCharacterTyper = targetedCharacterTyper
        self.targetedSpecialKeyTyper = targetedSpecialKeyTyper
        var targetedInputDriver = targetedInputDriver
        if let targetedKeyTapper {
            targetedInputDriver.tapKey = targetedKeyTapper
        }
        if let targetedTextReplacer {
            targetedInputDriver.replaceText = targetedTextReplacer
        }
        self.targetedInputDriver = targetedInputDriver
        self.targetBundleIdentifier = targetBundleIdentifier
        self.exactFocusedElementValueReader = exactFocusedElementValueReader
        self.exactFocusedValueRunner = exactFocusedValueRunner
        self.processStartIdentityProvider = processStartIdentityProvider
        self.desktopOperationExecutor = desktopOperationExecutor
        self.operationFinalizer = operationFinalizer
        self.pixelFocusReceiptPlanner = pixelFocusReceiptPlanner ?? { snapshotID in
            try await SnapshotTargetReceiptPlanner(snapshots: manager).plan(snapshotID: snapshotID)
        }
        self.pixelFocusPlanEntryHook = pixelFocusPlanEntryHook
        self.effectConfirmationTiming = effectConfirmationTiming
    }

    /// Type text with optional target and settings
    @discardableResult
    @MainActor
    public func type(
        text: String,
        target: String?,
        clearExisting: Bool,
        typingDelay: Int,
        snapshotId: String?) async throws -> UIInputExecutionResult
    {
        try await self.typeTrackingSecureInput(
            text: text,
            target: target,
            clearExisting: clearExisting,
            typingDelay: typingDelay,
            snapshotId: snapshotId).result
    }

    func typeTrackingSecureInput(
        text: String,
        target: String?,
        clearExisting: Bool,
        typingDelay: Int,
        snapshotId: String?,
        lanePreparation: @escaping @MainActor () async -> Void = {},
        laneCompletion: @escaping @MainActor (UIInputExecutionResult, Bool) async -> Void = { _, _ in })
        async throws -> TypeExecutionSummary
    {
        self.logger
            .debug("Type requested - text: '\(text)', target: \(target ?? "current focus"), clear: \(clearExisting)")
        var bundleIdentifier: String?
        var typedIntoSecureField = false
        let plan = try DesktopOperationPlan(
            verb: .type,
            selector: .element(target),
            captureReceipt: DesktopOperationPlan.CaptureReceipt(
                snapshotID: snapshotId,
                target: .foreground),
            strategy: self.inputPolicy.strategy(for: .type),
            prepare: {
                bundleIdentifier = await self.bundleIdentifier(snapshotId: snapshotId)
                typedIntoSecureField = if let target {
                    await self.typingTargetIsSecureField(target: target, snapshotId: snapshotId)
                } else {
                    self.focusedElementSecurityProbe(nil)
                }
                await lanePreparation()
            },
            routing: {
                DesktopOperationPlan.Routing(
                    strategy: self.inputPolicy.strategy(for: .type, bundleIdentifier: bundleIdentifier),
                    bundleIdentifier: bundleIdentifier)
            },
            action: DesktopOperationPlan.ActionRoute {
                try await self.performActionType(
                    text: text,
                    target: target,
                    clearExisting: clearExisting,
                    typingDelay: typingDelay,
                    snapshotId: snapshotId)
            },
            synthesis: DesktopOperationPlan.SynthesisRoute {
                try await self.performSyntheticType(
                    text: text,
                    target: target,
                    clearExisting: clearExisting,
                    typingDelay: typingDelay,
                    snapshotId: snapshotId)
            },
            success: { result in await laneCompletion(result, typedIntoSecureField) },
            finalize: self.operationFinalizer)
        let result = try await self.desktopOperationExecutor.execute(plan)

        self.logger.debug("Type completed via \(result.path.rawValue, privacy: .public)")
        return TypeExecutionSummary(result: result, typedIntoSecureField: typedIntoSecureField)
    }

    private func performActionType(
        text: String,
        target: String?,
        clearExisting: Bool,
        typingDelay: Int,
        snapshotId: String?) async throws -> UIInputExecutionResult.Action
    {
        guard let target,
              let element = try await self.resolveAutomationElement(target: target, snapshotId: snapshotId)
        else {
            throw ActionInputError.unsupported(.missingElement)
        }
        guard clearExisting else {
            throw ActionInputError.unsupported(.attributeUnsupported)
        }
        guard typingDelay == 0 else {
            throw ActionInputError.unsupported(.actionUnsupported)
        }
        // Whole-value replacement cannot establish focus or honor requested per-keystroke pacing.
        // Read the live global receiver; AXorcist's stored AXFocused attribute may be stale.
        let focusedElement = try self.focusedUIElementReader()
        guard CFEqual(focusedElement, element.element.underlyingElement) else {
            throw ActionInputError.unsupported(.actionUnsupported)
        }
        guard try self.legacyTextInputRouteResolver(focusedElement).permitsAccessibilityEditing() else {
            throw ActionInputError.unsupported(.actionUnsupported)
        }
        guard let processIdentifier = AutomationElementResolver.processIdentifier(of: element),
              let processGeneration = self.processStartIdentityProvider(processIdentifier)
        else { throw ActionInputError.targetUnavailable }
        return try await self.actionInputDriver.trySetText(
            element: element,
            text: text,
            replace: clearExisting,
            beforeMutation: {
                guard self.processStartIdentityProvider(processIdentifier) == processGeneration,
                      try CFEqual(self.focusedUIElementReader(), focusedElement),
                      try self.legacyTextInputRouteResolver(focusedElement).permitsAccessibilityEditing()
                else {
                    throw DesktopActionFailure.preDispatchRefusal(
                        reason: .targetUnavailable,
                        message: "The foreground text receiver changed before the value write.")
                }
            })
    }

    static func readCurrentFocusedElement() throws -> AXUIElement {
        try Element.systemWide().withMessagingTimeout(0.25) { systemWide in
            var focused: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(
                systemWide.underlyingElement,
                kAXFocusedUIElementAttribute as CFString,
                &focused)
            guard result == .success else {
                throw AccessibilitySystemError(result)
            }
            guard let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
                throw ActionInputError.failed("Current keyboard focus returned no valid accessibility element")
            }
            return unsafeDowncast(focused, to: AXUIElement.self)
        }
    }

    private func performSyntheticType(
        text: String,
        target: String?,
        clearExisting: Bool,
        typingDelay: Int,
        snapshotId: String?) async throws -> DesktopActionOutcome
    {
        var focus: UIInputExecutionResult?
        if let target {
            var elementFound = false
            var elementFrame: CGRect?
            var elementId: String?

            if let snapshotId,
               let detectionResult = try? await snapshotManager.getDetectionResult(snapshotId: snapshotId),
               let element = detectionResult.elements.findById(target)
            {
                guard !element.isOCRSemanticEvidence else {
                    throw PeekabooError.invalidInput(OCRSemanticEvidencePolicy.interactionRefusalMessage)
                }
                elementFound = true
                elementFrame = element.bounds
                elementId = element.id
            }

            if !elementFound {
                let searchResult = try await findAndClickElement(query: target, snapshotId: snapshotId)
                elementFound = searchResult.found
                elementFrame = searchResult.frame
            }

            if elementFound {
                if let elementId {
                    focus = try await self.clickService.clickOwned(
                        target: .elementId(elementId),
                        clickType: .single,
                        snapshotId: snapshotId)
                } else if let frame = elementFrame {
                    let center = CGPoint(x: frame.midX, y: frame.midY)
                    let adjusted = try await self.resolveAdjustedPoint(center, snapshotId: snapshotId)
                    focus = try await self.clickService.clickOwned(
                        target: .coordinates(adjusted),
                        clickType: .single,
                        snapshotId: snapshotId)
                }
            } else {
                throw NotFoundError.element(target)
            }
        }

        do {
            if target != nil {
                try await Task.sleep(for: .milliseconds(100))
            }
            let clear = clearExisting ? try await self.clearCurrentField() : TypeActionDispatchSummary.noChange
            try await self.typeTextWithDelay(
                text,
                delay: TimeInterval(typingDelay) / 1000.0,
                priorEmittedUnitCount: clear.dispatchedUnitCount)
        } catch {
            guard let focus = focus?.outcome, focus.dispatchState.mutationDispatched else { throw error }
            var sequence = DesktopActionSequenceAccumulator()
            sequence.record(.reportedOutcome(focus, defaultDispatchedUnitCount: .one))
            let typingError = error as? InputDeliveryIndeterminateError
            if let typingError {
                sequence.record(.outcome(typingError.desktopActionFailure(delivery: nil).outcome))
            } else if let failure = error as? DesktopActionFailure {
                sequence.record(.outcome(failure.outcome))
            }
            let prefix = sequence.successResolution()
            throw InputDeliveryIndeterminateError(
                operation: .type,
                emittedUnitCount: prefix.mutationDisposition.unitCount?.rawValue,
                causeDescription: typingError?.causeDescription ?? error.localizedDescription,
                delivery: prefix.outcome?.delivery)
        }

        self.logger.debug("Successfully typed \(text.count) characters")
        return .dispatchedUnverified(
            delivery: DesktopActionOutcome.Delivery(mechanism: .globalEvents, mode: .foreground),
            evidence: .deliveryAccepted)
    }

    /// Type actions (advanced typing with special keys)
    public func typeActions(
        _ actions: [TypeAction],
        cadence: TypingCadence,
        snapshotId: String?) async throws -> TypeResult
    {
        try await self.typeActionsTrackingSecureInput(
            actions,
            cadence: cadence,
            snapshotId: snapshotId,
            targetProcessIdentifier: nil).result
    }

    public func typeActions(
        _ actions: [TypeAction],
        cadence: TypingCadence,
        snapshotId: String?,
        targetProcessIdentifier: pid_t?) async throws -> TypeResult
    {
        try await self.typeActionsTrackingSecureInput(
            actions,
            cadence: cadence,
            snapshotId: snapshotId,
            targetProcessIdentifier: targetProcessIdentifier).result
    }

    func typeActionsTrackingSecureInput(
        _ actions: [TypeAction],
        cadence: TypingCadence,
        snapshotId: String?,
        targetProcessIdentifier: pid_t?,
        deliveryValidator: (@MainActor @Sendable () async throws -> Void)? = nil,
        continuationValidator: (@MainActor @Sendable () async throws -> Void)? = nil,
        validatedReceiverProvider: @escaping @MainActor @Sendable () -> Element? = { nil },
        expectedProcessIdentity: ApplicationProcessIdentity? = nil,
        lanePreparation: @escaping @MainActor () async -> Void = {},
        laneCompletion: @escaping @MainActor (TypeActionExecutionSummary) async -> Void = { _ in }) async throws
        -> TypeActionExecutionSummary
    {
        let automationTarget: UIAutomationTarget = if let targetProcessIdentifier {
            try .process(UIAutomationTarget.Process(
                processIdentifier: targetProcessIdentifier,
                identity: expectedProcessIdentity))
        } else {
            .foreground
        }
        return try await self.typeActionsTrackingSecureInput(
            actions,
            cadence: cadence,
            snapshotId: snapshotId,
            automationTarget: automationTarget,
            deliveryValidator: deliveryValidator,
            continuationValidator: continuationValidator,
            validatedReceiverProvider: validatedReceiverProvider,
            lanePreparation: lanePreparation,
            laneCompletion: laneCompletion)
    }

    func typeActionsTrackingSecureInput(
        _ actions: [TypeAction],
        cadence: TypingCadence,
        snapshotId: String?,
        automationTarget: UIAutomationTarget,
        deliveryValidator: (@MainActor @Sendable () async throws -> Void)? = nil,
        continuationValidator: (@MainActor @Sendable () async throws -> Void)? = nil,
        validatedReceiverProvider: @escaping @MainActor @Sendable () -> Element? = { nil },
        lanePreparation: @escaping @MainActor () async -> Void = {},
        laneCompletion: @escaping @MainActor (TypeActionExecutionSummary) async -> Void = { _ in }) async throws
        -> TypeActionExecutionSummary
    {
        var payloadSummary: TypeActionPayloadSummary?
        var summary: TypeActionExecutionSummary?
        let targetProcessIdentifier = automationTarget.processIdentifier
        let effectConfirmation = automationTarget.exactWindow.flatMap {
            ExactLiteralTypingEffectConfirmation.plan(actions: actions, target: $0)
        }
        var confirmationBaseline: ExactWindowFocusSnapshot?
        var bundleIdentifier: String?
        var strategy = self.actionArrayStrategy(for: automationTarget)
        let executePayload: @MainActor () async throws -> DesktopActionOutcome = {
            payloadSummary = try await self.performTypeActions(
                actions,
                cadence: cadence,
                automationTarget: automationTarget,
                targetedStrategy: strategy,
                deliveryValidator: deliveryValidator,
                continuationValidator: continuationValidator,
                validatedReceiverProvider: validatedReceiverProvider)
            guard let payloadSummary else {
                throw PeekabooError.operationError(message: "Type action execution produced no payload")
            }
            guard payloadSummary.dispatchedUnitCount > 0 else {
                return .confirmedNoChange()
            }
            guard let delivery = payloadSummary.delivery,
                  let unitCount = DesktopActionOutcome.DispatchUnitCount(payloadSummary.dispatchedUnitCount)
            else {
                throw PeekabooError.operationError(message: "Type action execution lost dispatch evidence")
            }
            return .dispatchedUnverified(
                delivery: delivery,
                evidence: .deliveryAccepted,
                unitCount: unitCount)
        }
        let plan = try DesktopOperationPlan(
            verb: .type,
            selector: .focused,
            captureReceipt: DesktopOperationPlan.CaptureReceipt(
                snapshotID: snapshotId,
                target: automationTarget),
            strategy: strategy,
            prepare: {
                bundleIdentifier = targetProcessIdentifier.flatMap(self.targetBundleIdentifier)
                strategy = self.actionArrayStrategy(for: automationTarget, bundleIdentifier: bundleIdentifier)
                confirmationBaseline = await self.prepareEffectConfirmationBaseline(
                    effectConfirmation,
                    lanePreparation: lanePreparation)
            },
            routing: {
                DesktopOperationPlan.Routing(strategy: strategy, bundleIdentifier: bundleIdentifier)
            },
            action: targetProcessIdentifier == nil ? nil : DesktopOperationPlan.ActionRoute {
                try await .init(outcome: executePayload())
            },
            synthesis: DesktopOperationPlan.SynthesisRoute(execute: executePayload),
            success: { executionResult in
                guard let payloadSummary else {
                    return
                }
                var verifiedExecutionResult = executionResult
                if targetProcessIdentifier != nil {
                    if let delivery = payloadSummary.delivery {
                        verifiedExecutionResult.path = delivery.mechanism == .accessibilityValue ? .action : .synth
                    }
                    verifiedExecutionResult.fallbackReason = payloadSummary.fallbackReason
                }
                verifiedExecutionResult.outcome = await self.confirmExactLiteralTypingEffect(
                    from: executionResult.outcome,
                    confirmation: payloadSummary.typedIntoSecureField ? nil : effectConfirmation,
                    baseline: confirmationBaseline)
                let completedSummary = TypeActionExecutionSummary(
                    result: payloadSummary.result,
                    executionResult: verifiedExecutionResult,
                    typedIntoSecureField: payloadSummary.typedIntoSecureField)
                summary = completedSummary
                await laneCompletion(completedSummary)
            },
            finalize: self.operationFinalizer)
        _ = try await self.desktopOperationExecutor.execute(plan)

        guard let summary else {
            throw PeekabooError.operationError(message: "Type action execution did not produce a result")
        }
        return summary
    }

    private func actionArrayStrategy(
        for target: UIAutomationTarget,
        bundleIdentifier: String? = nil) -> UIInputStrategy
    {
        if target.processIdentifier != nil {
            return self.inputPolicy.backgroundTypingStrategy(bundleIdentifier: bundleIdentifier)
        }
        return self.inputPolicy.strategy(for: .type, bundleIdentifier: bundleIdentifier)
    }

    private func performTypeActions(
        _ actions: [TypeAction],
        cadence: TypingCadence,
        automationTarget: UIAutomationTarget,
        targetedStrategy: UIInputStrategy,
        deliveryValidator: (@MainActor @Sendable () async throws -> Void)?,
        continuationValidator: (@MainActor @Sendable () async throws -> Void)? = nil,
        validatedReceiverProvider: @escaping @MainActor @Sendable () -> Element? = { nil }) async throws
        -> TypeActionPayloadSummary
    {
        let targetProcessIdentifier = automationTarget.processIdentifier
        let keyboardDelivery = automationTarget.keyboardDelivery
        var totalChars = 0
        var keyPresses = 0
        var specialKeyPresses = 0
        var emittedUnitCount = 0
        var lastDeliveredActionWasKey = false
        var typedIntoSecureField = false
        var deliverySummary = TypeActionDeliverySummary(mode: keyboardDelivery.mode)
        var humanContext: HumanTypingContext?
        let fixedDelay = self.fixedDelaySeconds(for: cadence)

        self.logger.debug("Processing \(actions.count) type actions with cadence: \(cadence.logDescription)")

        do {
            for action in actions {
                switch action {
                case let .text(text):
                    if Self.actionTypesSensitiveText(
                        action,
                        focusedElementIsSecure: self.focusedElementSecurityProbe(targetProcessIdentifier))
                    {
                        typedIntoSecureField = true
                    }
                    for character in text {
                        try await self.validateDelivery(
                            deliveryValidator,
                            continuationValidator: continuationValidator,
                            emittedUnitCount: emittedUnitCount)
                        do {
                            let dispatch = try await self.typeCharacter(
                                character,
                                targetProcessIdentifier: targetProcessIdentifier,
                                exactWindow: automationTarget.exactWindow,
                                priorEmittedUnitCount: emittedUnitCount,
                                validatedReceiver: validatedReceiverProvider(),
                                targetedStrategy: targetedStrategy,
                                keyboardDelivery: keyboardDelivery)
                            deliverySummary.record(dispatch)
                            keyPresses += dispatch.keyPressCount
                            emittedUnitCount += dispatch.dispatchedUnitCount
                        } catch let cancellation as CancellationError {
                            throw cancellation
                        } catch let error as InputDeliveryIndeterminateError {
                            throw error
                        } catch {
                            throw Self.indeterminateDeliveryError(
                                from: error,
                                emittedUnitCount: emittedUnitCount > 0 ? emittedUnitCount : nil)
                        }
                        totalChars += 1
                        lastDeliveredActionWasKey = false
                        try await self.sleepAfterKeystroke(
                            typedCharacter: character,
                            cadence: cadence,
                            fixedDelaySeconds: fixedDelay,
                            humanContext: &humanContext)
                    }

                case let .key(key):
                    try await self.validateDelivery(
                        deliveryValidator,
                        continuationValidator: continuationValidator,
                        emittedUnitCount: emittedUnitCount)
                    do {
                        let dispatch = try await self.dispatchSpecialKey(
                            key,
                            automationTarget: automationTarget,
                            priorEmittedUnitCount: emittedUnitCount,
                            validatedReceiver: validatedReceiverProvider(),
                            targetedStrategy: targetedStrategy)
                        deliverySummary.record(dispatch)
                        keyPresses += dispatch.keyPressCount
                        specialKeyPresses += dispatch.keyPressCount
                        emittedUnitCount += dispatch.dispatchedUnitCount
                        lastDeliveredActionWasKey = dispatch.dispatchedUnitCount > 0 || lastDeliveredActionWasKey
                    } catch let cancellation as CancellationError {
                        throw cancellation
                    } catch let error as InputDeliveryIndeterminateError {
                        throw error
                    } catch {
                        throw Self.indeterminateDeliveryError(
                            from: error,
                            emittedUnitCount: emittedUnitCount > 0 ? emittedUnitCount : nil)
                    }
                    try await self.sleepAfterKeystroke(
                        typedCharacter: nil,
                        cadence: cadence,
                        fixedDelaySeconds: fixedDelay,
                        humanContext: &humanContext)

                case .clear:
                    let clearSummary = try await self.clearCurrentField(
                        targetProcessIdentifier: targetProcessIdentifier,
                        exactWindow: automationTarget.exactWindow,
                        targetedStrategy: targetedStrategy,
                        keyboardDelivery: keyboardDelivery,
                        deliveryValidator: deliveryValidator,
                        continuationValidator: continuationValidator,
                        validatedReceiverProvider: validatedReceiverProvider,
                        priorEmittedUnitCount: emittedUnitCount)
                    emittedUnitCount += clearSummary.dispatchedUnitCount
                    deliverySummary.record(clearSummary)
                    lastDeliveredActionWasKey = false
                    keyPresses += clearSummary.keyPressCount
                    specialKeyPresses += clearSummary.keyPressCount
                    try await self.sleepAfterKeystroke(
                        typedCharacter: nil,
                        cadence: cadence,
                        fixedDelaySeconds: fixedDelay,
                        humanContext: &humanContext)
                }
            }

            // A delivered key may intentionally dismiss or replace its receiver.
            if !lastDeliveredActionWasKey {
                try await self.validateDelivery(
                    deliveryValidator,
                    continuationValidator: continuationValidator,
                    emittedUnitCount: emittedUnitCount)
            }
        } catch let error as InputDeliveryIndeterminateError {
            throw InputDeliveryIndeterminateError(
                operation: error.operation,
                emittedUnitCount: error.emittedUnitCount ?? (emittedUnitCount > 0 ? emittedUnitCount : nil),
                causeDescription: error.causeDescription,
                delivery: Self.combinedDelivery(
                    deliverySummary.delivery,
                    error.delivery,
                    mode: keyboardDelivery.mode))
        } catch {
            guard emittedUnitCount > 0 else { throw error }
            throw Self.indeterminateDeliveryError(
                from: error,
                emittedUnitCount: emittedUnitCount,
                delivery: deliverySummary.delivery)
        }

        return TypeActionPayloadSummary(
            result: TypeResult(
                totalCharacters: totalChars,
                keyPresses: keyPresses,
                specialKeyPresses: specialKeyPresses),
            typedIntoSecureField: typedIntoSecureField,
            dispatchedUnitCount: emittedUnitCount,
            delivery: deliverySummary.delivery,
            fallbackReason: deliverySummary.fallbackReason)
    }

    /// Sample the actual delivery scope immediately before each text segment.
    /// This catches focus-changing sequences such as Tab → password → Return,
    /// where before/after samples both observe a non-secure field.
    static func focusedElementIsSecureField(processIdentifier: pid_t? = nil) -> Bool {
        let container: AXUIElement = if let processIdentifier {
            AXUIElementCreateApplication(processIdentifier)
        } else {
            AXUIElementCreateSystemWide()
        }

        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            container,
            kAXFocusedUIElementAttribute as CFString,
            &focused) == .success,
            let focused,
            CFGetTypeID(focused) == AXUIElementGetTypeID()
        else {
            return false
        }

        let element = unsafeDowncast(focused, to: AXUIElement.self)
        func stringAttribute(_ name: String) -> String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            return value as? String
        }

        return stringAttribute(kAXRoleAttribute as String) == "AXSecureTextField"
            || stringAttribute(kAXSubroleAttribute as String) == "AXSecureTextField"
    }

    static func actionTypesSensitiveText(_ action: TypeAction, focusedElementIsSecure: Bool) -> Bool {
        guard focusedElementIsSecure, case let .text(text) = action else { return false }
        return !text.isEmpty
    }

    /// Whether a typing target resolves to a secure (password) field, so the
    /// visualizer masks its caption. The resolved destination element is
    /// authoritative — focus sampling can miss it when the target is focused
    /// only mid-flow and a trailing submit key moves focus afterwards.
    /// Resolution failures err on not-secure; delivery fails the same way.
    func typingTargetIsSecureField(target: String, snapshotId: String?) async -> Bool {
        guard let element = try? await self.resolveAutomationElement(target: target, snapshotId: snapshotId) else {
            return false
        }
        return element.role == "AXSecureTextField" || element.subrole == "AXSecureTextField"
    }

    private func resolveAutomationElement(target: String, snapshotId: String?) async throws -> AutomationElement? {
        if let snapshotId {
            guard let detectionResult = try? await self.snapshotManager.getDetectionResult(snapshotId: snapshotId)
            else {
                throw ActionInputError.staleElement
            }

            if let element = detectionResult.elements.findById(target) ??
                Self.resolveTargetElement(query: target, in: detectionResult)
            {
                guard !element.isOCRSemanticEvidence else {
                    throw PeekabooError.invalidInput(OCRSemanticEvidencePolicy.interactionRefusalMessage)
                }
                guard let resolved = self.automationElementResolver.resolve(
                    detectedElement: element,
                    windowContext: detectionResult.metadata.windowContext)
                else {
                    throw ActionInputError.staleElement
                }
                return resolved
            }

            throw NotFoundError.element(target)
        }

        return self.automationElementResolver.resolve(query: target, windowContext: nil, requireTextInput: true)
    }

    private func bundleIdentifier(snapshotId: String?) async -> String? {
        if let snapshotId,
           let detectionResult = try? await self.snapshotManager.getDetectionResult(snapshotId: snapshotId),
           let bundleIdentifier = detectionResult.metadata.windowContext?.applicationBundleId
        {
            return bundleIdentifier
        }

        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }
}

extension TypeService {
    // MARK: - Input Helpers

    private func dispatchSpecialKey(
        _ key: PeekabooFoundation.SpecialKey,
        automationTarget: UIAutomationTarget,
        priorEmittedUnitCount: Int,
        validatedReceiver: Element?,
        targetedStrategy: UIInputStrategy) async throws -> TypeActionDispatchSummary
    {
        let keyboardDelivery = automationTarget.keyboardDelivery
        if let targetProcessIdentifier = automationTarget.processIdentifier {
            if let targetedSpecialKeyTyper = self.targetedSpecialKeyTyper {
                return try targetedSpecialKeyTyper(key, targetProcessIdentifier, keyboardDelivery)
            }
            return try await self.targetedInputDriver.specialKey(
                key,
                processIdentifier: targetProcessIdentifier,
                exactWindow: automationTarget.exactWindow,
                phase: priorEmittedUnitCount > 0 ? .continuation : .initial,
                validatedReceiver: validatedReceiver,
                strategy: targetedStrategy,
                keyboardDelivery: keyboardDelivery)
        } else {
            try await Self.prepareForegroundStroke(after: priorEmittedUnitCount)
            return try self.typeSpecialKey(key, keyboardDelivery: keyboardDelivery)
        }
    }

    private func clearCurrentField(
        targetProcessIdentifier: pid_t? = nil,
        exactWindow: UIAutomationTarget.ExactWindow? = nil,
        targetedStrategy: UIInputStrategy = .synthOnly,
        keyboardDelivery: DesktopActionOutcome.Delivery? = nil,
        deliveryValidator: (@MainActor @Sendable () async throws -> Void)? = nil,
        continuationValidator: (@MainActor @Sendable () async throws -> Void)? = nil,
        validatedReceiverProvider: @MainActor @Sendable () -> Element? = { nil },
        priorEmittedUnitCount: Int = 0) async throws -> TypeActionDispatchSummary
    {
        self.logger.debug("Clearing current field")
        try await self.validateDelivery(
            deliveryValidator,
            continuationValidator: continuationValidator,
            emittedUnitCount: priorEmittedUnitCount)
        let fallbackDelivery = keyboardDelivery ?? (targetProcessIdentifier == nil
            ? DesktopActionOutcome.Delivery(mechanism: .globalEvents, mode: .foreground)
            : DesktopActionOutcome.Delivery(mechanism: .processTargetedEvents, mode: .background))

        if let targetProcessIdentifier {
            do {
                switch try await self.targetedInputDriver.clearUsingAccessibility(
                    processIdentifier: targetProcessIdentifier,
                    exactWindow: exactWindow,
                    phase: priorEmittedUnitCount > 0 ? .continuation : .initial,
                    validatedReceiver: validatedReceiverProvider(),
                    strategy: targetedStrategy)
                {
                case .noChange:
                    return .noChange
                case .unsupported:
                    break
                case .accessibilityValue:
                    return TypeActionDispatchSummary.dispatched(
                        delivery: .init(mechanism: .accessibilityValue, mode: .background),
                        keyPressCount: 0)
                }
            } catch let cancellation as CancellationError {
                // Accepted AX writes report typed uncertainty; raw cancellation means this clear did not dispatch.
                throw cancellation
            } catch let error as InputDeliveryIndeterminateError {
                throw error
            } catch {
                throw Self.indeterminateDeliveryError(
                    from: error,
                    emittedUnitCount: priorEmittedUnitCount > 0 ? priorEmittedUnitCount : nil)
            }

            do {
                try self.targetedInputDriver.tapKeyboardKey(
                    0x00,
                    flags: .maskCommand,
                    processIdentifier: targetProcessIdentifier)
            } catch let cancellation as CancellationError {
                throw cancellation
            } catch {
                throw Self.indeterminateDeliveryError(
                    from: error,
                    emittedUnitCount: priorEmittedUnitCount > 0 ? priorEmittedUnitCount : nil)
            }
        } else {
            try Task.checkCancellation()
            do {
                try self.syntheticInputDriver.hotkey(keys: ["cmd", "a"], holdDuration: 0.1)
            } catch {
                throw Self.indeterminateDeliveryError(
                    from: error,
                    emittedUnitCount: priorEmittedUnitCount > 0 ? priorEmittedUnitCount : nil)
            }
        }
        try await Self.waitAfterDispatch(
            for: .milliseconds(50),
            emittedUnitCount: priorEmittedUnitCount + 1,
            delivery: fallbackDelivery)

        do {
            try await self.validateDelivery(
                deliveryValidator,
                continuationValidator: continuationValidator,
                emittedUnitCount: priorEmittedUnitCount + 1)
        } catch {
            throw Self.indeterminateDeliveryError(
                from: error,
                emittedUnitCount: priorEmittedUnitCount + 1,
                delivery: fallbackDelivery)
        }
        if let targetProcessIdentifier {
            do {
                try self.targetedInputDriver.tapKeyboardKey(
                    TypeServiceSpecialKeyMapping.keyCode(for: .delete),
                    flags: [],
                    processIdentifier: targetProcessIdentifier)
            } catch {
                throw Self.indeterminateDeliveryError(
                    from: error,
                    emittedUnitCount: priorEmittedUnitCount + 1,
                    delivery: fallbackDelivery)
            }
        } else {
            do {
                try Task.checkCancellation()
                try self.syntheticInputDriver.tapKey(.delete, modifiers: [])
            } catch {
                throw Self.indeterminateDeliveryError(
                    from: error,
                    emittedUnitCount: priorEmittedUnitCount + 1,
                    delivery: fallbackDelivery)
            }
        }
        try await Self.waitAfterDispatch(
            for: .milliseconds(50),
            emittedUnitCount: priorEmittedUnitCount + 2,
            delivery: fallbackDelivery)
        return TypeActionDispatchSummary.dispatched(
            delivery: fallbackDelivery,
            keyPressCount: 2,
            unitCount: 2,
            fallbackReason: targetProcessIdentifier != nil && targetedStrategy == .actionFirst
                ? .attributeUnsupported : nil)
    }

    private func validateDelivery(
        _ deliveryValidator: (@MainActor @Sendable () async throws -> Void)?,
        continuationValidator: (@MainActor @Sendable () async throws -> Void)? = nil,
        emittedUnitCount: Int) async throws
    {
        let validator = emittedUnitCount > 0 ? continuationValidator ?? deliveryValidator : deliveryValidator
        guard let validator else { return }

        do {
            try await validator()
        } catch let error as InputDeliveryIndeterminateError {
            throw error
        } catch {
            guard emittedUnitCount > 0 else { throw error }
            throw InputDeliveryIndeterminateError(
                operation: .type,
                emittedUnitCount: emittedUnitCount,
                causeDescription: error.localizedDescription)
        }
    }
}

extension TypeService {
    private static func prepareForegroundStroke(after emittedUnitCount: Int) async throws {
        if emittedUnitCount > 0, emittedUnitCount.isMultiple(of: 32) {
            await Task.yield()
        }
        guard Task.isCancelled else { return }
        guard emittedUnitCount > 0 else { throw CancellationError() }
        throw self.indeterminateDeliveryError(
            from: CancellationError(),
            emittedUnitCount: emittedUnitCount,
            delivery: .init(mechanism: .globalEvents, mode: .foreground))
    }

    private static func waitAfterDispatch(
        for duration: Duration,
        emittedUnitCount: Int,
        delivery: DesktopActionOutcome.Delivery) async throws
    {
        do {
            try await Task.sleep(for: duration)
        } catch {
            throw self.indeterminateDeliveryError(from: error, emittedUnitCount: emittedUnitCount, delivery: delivery)
        }
    }

    private func typeTextWithDelay(_ text: String, delay: TimeInterval, priorEmittedUnitCount: Int) async throws {
        let delivery = DesktopActionOutcome.Delivery(mechanism: .globalEvents, mode: .foreground)
        for (index, char) in text.enumerated() {
            _ = try await self.typeCharacter(
                char,
                priorEmittedUnitCount: priorEmittedUnitCount + index,
                keyboardDelivery: delivery)

            if delay > 0 {
                try await Self.waitAfterDispatch(
                    for: .seconds(delay),
                    emittedUnitCount: priorEmittedUnitCount + index + 1,
                    delivery: delivery)
            }
        }
    }

    private func typeCharacter(
        _ char: Character,
        targetProcessIdentifier: pid_t? = nil,
        exactWindow: UIAutomationTarget.ExactWindow? = nil,
        priorEmittedUnitCount: Int,
        validatedReceiver: Element? = nil,
        targetedStrategy: UIInputStrategy = .synthOnly,
        keyboardDelivery: DesktopActionOutcome.Delivery) async throws -> TypeActionDispatchSummary
    {
        if let targetProcessIdentifier {
            if let targetedCharacterTyper = self.targetedCharacterTyper {
                return try targetedCharacterTyper(char, targetProcessIdentifier, keyboardDelivery)
            }
            return try await self.targetedInputDriver.character(
                char,
                processIdentifier: targetProcessIdentifier,
                exactWindow: exactWindow,
                phase: priorEmittedUnitCount > 0 ? .continuation : .initial,
                validatedReceiver: validatedReceiver,
                strategy: targetedStrategy,
                keyboardDelivery: keyboardDelivery)
        } else {
            try await Self.prepareForegroundStroke(after: priorEmittedUnitCount)
            try self.syntheticInputDriver.type(String(char), delayPerCharacter: 0)
            return .dispatched(delivery: keyboardDelivery, keyPressCount: 1)
        }
    }

    private static func indeterminateDeliveryError(
        from error: any Error,
        emittedUnitCount: Int?,
        delivery: DesktopActionOutcome.Delivery? = nil) -> any Error
    {
        if (emittedUnitCount ?? 0) == 0,
           let failure = error as? DesktopActionFailure,
           failure.outcome.state == .refused,
           failure.outcome.dispatchState == .none
        {
            return failure
        }
        if let failure = error as? DesktopActionFailure {
            let failedUnits = failure.outcome.dispatchState.unitCount?.rawValue
            let totalUnits = failedUnits.map { (emittedUnitCount ?? 0) + $0 } ?? emittedUnitCount
            let failedDelivery = failure.outcome.delivery
            return InputDeliveryIndeterminateError(
                operation: .type,
                emittedUnitCount: totalUnits,
                causeDescription: failure.causeDescription.map { "\(failure.message) \($0)" } ?? failure.message,
                delivery: self.combinedDelivery(
                    delivery,
                    failedDelivery,
                    mode: delivery?.mode ?? failedDelivery?.mode))
        }
        if let error = error as? InputDeliveryIndeterminateError {
            return InputDeliveryIndeterminateError(
                operation: error.operation,
                emittedUnitCount: error.emittedUnitCount,
                causeDescription: error.causeDescription,
                delivery: self.combinedDelivery(delivery, error.delivery, mode: delivery?.mode ?? error.delivery?.mode))
        }
        return InputDeliveryIndeterminateError(
            operation: .type,
            emittedUnitCount: emittedUnitCount,
            causeDescription: error.localizedDescription,
            delivery: delivery)
    }

    private static func combinedDelivery(
        _ first: DesktopActionOutcome.Delivery?,
        _ second: DesktopActionOutcome.Delivery?,
        mode: DesktopActionOutcome.Delivery.Mode?) -> DesktopActionOutcome.Delivery?
    {
        guard let first else { return second }
        guard let second else { return first }
        guard first != second else { return first }
        guard let mode, first.mode == mode, second.mode == mode else { return nil }
        return .init(mechanism: .composite, mode: mode)
    }

    func typeActionsByFocusingPixel(
        _ request: ExactWindowPixelFocusTypeRequest,
        deliveryValidator: @escaping @MainActor @Sendable (
            FocusedElementIdentity) async throws -> Void,
        continuationValidator: (@MainActor @Sendable (FocusedElementIdentity) async throws -> Void)? = nil,
        validatedReceiverProvider: @escaping @MainActor @Sendable () -> Element? = { nil }) async throws
        -> UIAutomationActionResult<TypeResult>
    {
        guard request.point.x.isFinite, request.point.y.isFinite else {
            throw PeekabooError.invalidInput("Pixel-focus coordinates must be finite")
        }
        guard !request.actions.isEmpty else {
            throw PeekabooError.invalidInput("Pixel-focus typing requires at least one typing action")
        }
        guard Self.plannedKeyPressCount(request.actions) > 0 else {
            throw PeekabooError.invalidInput("Pixel-focus typing requires at least one keyboard unit")
        }
        let exactWindow = try UIAutomationTarget.ExactWindow(
            identity: request.windowIdentity,
            bounds: request.windowBounds)

        let lease = try await self.snapshotManager.beginSnapshotMutation(snapshotId: request.snapshotID)
        let planEntryState = PixelFocusPlanEntryState()
        let result: UIAutomationActionResult<TypeResult>
        do {
            result = try await self.executePixelFocusType(
                request,
                exactWindow: exactWindow,
                deliveryValidator: { element, phase in
                    let validator = phase == .continuation ? continuationValidator ?? deliveryValidator :
                        deliveryValidator
                    try await validator(element)
                },
                validatedReceiverProvider: validatedReceiverProvider,
                planDidEnter: { planEntryState.entered = true })
        } catch let error as SnapshotTargetReceiptPreDispatchError {
            try? await self.snapshotManager.finishSnapshotMutation(
                lease,
                requiresFreshObservation: false)
            throw error
        } catch let error as PixelFocusSnapshotPreparationFailure {
            try? await self.snapshotManager.finishSnapshotMutation(
                lease,
                requiresFreshObservation: false)
            throw DesktopActionFailure.preDispatchRefusal(
                reason: .targetUnavailable,
                message: "Pixel-focus typing could not validate its snapshot before dispatch.",
                hint: "Observe the exact target again before retrying.",
                causeDescription: error.causeDescription)
        } catch is PixelFocusSnapshotPreparationCancellation {
            try? await self.snapshotManager.finishSnapshotMutation(
                lease,
                requiresFreshObservation: false)
            throw CancellationError()
        } catch is PixelFocusActionPreDispatchCancellation {
            try? await self.snapshotManager.finishSnapshotMutation(
                lease,
                requiresFreshObservation: false)
            throw CancellationError()
        } catch is CancellationError {
            guard !planEntryState.entered else { throw CancellationError() }
            try? await self.snapshotManager.finishSnapshotMutation(
                lease,
                requiresFreshObservation: false)
            throw CancellationError()
        } catch let error as PixelFocusActionPreDispatchFailure {
            try? await self.snapshotManager.finishSnapshotMutation(
                lease,
                requiresFreshObservation: false)
            throw DesktopActionFailure.preDispatchRefusal(
                reason: .permissionDenied,
                message: "Pixel-focus typing could not establish Accessibility focus before dispatch.",
                hint: "Grant Accessibility permission before retrying.",
                causeDescription: error.causeDescription)
                .attributed(to: DesktopTargetIdentity(exactWindow: exactWindow).actionTargetReceipt)
        } catch let failure as DesktopActionFailure {
            try? await self.snapshotManager.finishSnapshotMutation(
                lease,
                requiresFreshObservation: failure.outcome.projection.requiresFreshObservation)
            throw failure
        } catch {
            try? await self.snapshotManager.finishSnapshotMutation(
                lease,
                requiresFreshObservation: true)
            throw DesktopActionFailure.indeterminate(
                evidence: .completionUnknown,
                message: "Pixel-focus typing failed without a canonical action outcome.",
                hint: "Observe the exact target before any retry and do not reuse this snapshot.",
                causeDescription: error.localizedDescription)
                .attributed(to: DesktopTargetIdentity(exactWindow: exactWindow).actionTargetReceipt)
        }
        do {
            try await self.snapshotManager.finishSnapshotMutation(
                lease,
                requiresFreshObservation: result.outcome?.projection.requiresFreshObservation ?? true)
        } catch {
            throw DesktopActionFailure.indeterminate(
                route: result.outcome?.route ?? .local,
                delivery: result.outcome?.delivery,
                evidence: .completionUnknown,
                unitCount: result.outcome?.dispatchState.unitCount,
                message: "Pixel-focus typing completed, but its snapshot mutation lease could not be finalized.",
                hint: "Observe the exact target before any retry and do not reuse this snapshot.",
                causeDescription: error.localizedDescription)
                .attributed(to: DesktopTargetIdentity(exactWindow: exactWindow).actionTargetReceipt)
        }
        return result
    }

    private func executePixelFocusType(
        _ request: ExactWindowPixelFocusTypeRequest,
        exactWindow: UIAutomationTarget.ExactWindow,
        deliveryValidator: @escaping @MainActor @Sendable (
            FocusedElementIdentity, KeyboardFocusValidationPhase) async throws -> Void,
        validatedReceiverProvider: @escaping @MainActor @Sendable () -> Element?,
        planDidEnter: @escaping @MainActor @Sendable () -> Void) async throws
        -> UIAutomationActionResult<TypeResult>
    {
        let automationTarget = UIAutomationTarget.exactWindow(exactWindow)
        var payloadSummary: TypeActionPayloadSummary?
        var sequenceResolution: DesktopActionSequenceAccumulator.Resolution?

        let plan = try DesktopOperationPlan(
            verb: .type,
            selector: .coordinates(request.point),
            captureReceipt: .init(snapshotID: request.snapshotID, target: automationTarget),
            strategy: .synthOnly,
            prepare: {
                planDidEnter()
                try await self.pixelFocusPlanEntryHook()
                do {
                    let receiptPlan = try await self.pixelFocusReceiptPlanner(request.snapshotID)
                    let authority = try receiptPlan.receipt.requireCoordinateAuthority()
                    guard authority.target == exactWindow else {
                        throw SnapshotTargetReceiptPreDispatchError(.coordinateWindowMismatch)
                    }
                    guard authority.sourceBounds.contains(request.point),
                          exactWindow.bounds.contains(request.point)
                    else {
                        throw SnapshotTargetReceiptPreDispatchError(.coordinateBoundsMismatch)
                    }
                } catch let error as SnapshotTargetReceiptPreDispatchError {
                    throw error
                } catch is CancellationError {
                    throw PixelFocusSnapshotPreparationCancellation()
                } catch {
                    throw PixelFocusSnapshotPreparationFailure(causeDescription: error.localizedDescription)
                }
            },
            action: nil,
            synthesis: DesktopOperationPlan.SynthesisRoute {
                let targetedStrategy = self.inputPolicy.backgroundTypingStrategy(
                    bundleIdentifier: self.targetBundleIdentifier(exactWindow.identity.ownerProcessIdentifier))
                var sequence = DesktopActionSequenceAccumulator()
                do {
                    let focus = try await self.clickService.focusExactWindowPixelOwned(
                        at: request.point,
                        exactWindow: exactWindow)
                    guard let focusOutcome = focus.outcome else {
                        throw DesktopActionFailure.indeterminate(
                            delivery: .init(mechanism: .accessibilityValue, mode: .background),
                            evidence: .completionUnknown,
                            message: "Pixel focus returned no canonical action outcome.",
                            hint: "Observe the exact target before deciding whether to retry typing.")
                    }
                    sequence.record(.reportedOutcome(
                        focusOutcome,
                        defaultDispatchedUnitCount: .one))

                    let focusedElement = focus.payload
                    let validateFocusedElement: @MainActor @Sendable () async throws -> Void = {
                        try await deliveryValidator(focusedElement, .initial)
                    }
                    try await validateFocusedElement()
                    let typingExactWindow = try UIAutomationTarget.ExactWindow(
                        identity: exactWindow.identity,
                        bounds: exactWindow.bounds,
                        focusedElement: focusedElement)
                    let effectConfirmation = ExactLiteralTypingEffectConfirmation.plan(
                        actions: request.actions, target: typingExactWindow)
                    let confirmationBaseline = await self.prepareEffectConfirmationBaseline(
                        effectConfirmation,
                        lanePreparation: {})
                    let typed = try await self.performTypeActions(
                        request.actions,
                        cadence: request.cadence,
                        automationTarget: .exactWindow(typingExactWindow),
                        targetedStrategy: targetedStrategy,
                        deliveryValidator: validateFocusedElement,
                        continuationValidator: { try await deliveryValidator(focusedElement, .continuation) },
                        validatedReceiverProvider: validatedReceiverProvider)
                    // A focus change cannot satisfy a no-op typing leaf; retain it as a retry-unsafe prefix.
                    guard let typingDelivery = typed.delivery,
                          let typingUnits = DesktopActionOutcome.DispatchUnitCount(typed.dispatchedUnitCount)
                    else {
                        throw PeekabooError.invalidInput("Pixel-focus typing produced no keyboard input")
                    }
                    payloadSummary = typed
                    var typingOutcome = DesktopActionOutcome.dispatchedUnverified(
                        route: .local,
                        delivery: typingDelivery,
                        evidence: .deliveryAccepted,
                        unitCount: typingUnits)
                    typingOutcome = await self.confirmExactLiteralTypingEffect(
                        from: typingOutcome,
                        confirmation: typed.typedIntoSecureField ? nil : effectConfirmation,
                        baseline: confirmationBaseline)
                    sequence.record(.reportedOutcome(
                        typingOutcome,
                        defaultDispatchedUnitCount: typingUnits))
                    let resolution = sequence.successResolution()
                    sequenceResolution = resolution
                    guard let outcome = resolution.outcome else {
                        throw DesktopActionFailure.indeterminate(
                            delivery: automationTarget.keyboardDelivery,
                            evidence: .completionUnknown,
                            unitCount: resolution.mutationDisposition.unitCount,
                            message: "Pixel-focus typing completed without a composable action outcome.",
                            hint: "Observe the exact target before deciding whether to retry.")
                    }
                    return outcome
                } catch is CancellationError {
                    if let failure = sequence.cancellationFailure(
                        fallbackRoute: .local,
                        message: "Pixel-focus typing was cancelled after dispatch began.",
                        hint: "Observe the exact target before deciding whether to retry.",
                        causeDescription: "Pixel-focus typing task cancelled")
                    {
                        throw failure
                    }
                    throw PixelFocusActionPreDispatchCancellation()
                } catch let error as InputDeliveryIndeterminateError {
                    throw sequence.failure(
                        combining: error.desktopActionFailure(delivery: automationTarget.keyboardDelivery),
                        message: "Pixel-focus typing stopped after a click or keyboard prefix was dispatched.",
                        hint: "Observe the exact target before deciding whether to retry.")
                } catch let failure as DesktopActionFailure {
                    throw sequence.failure(
                        combining: failure,
                        message: "Pixel-focus typing did not complete after its focus write.",
                        hint: "Observe the exact target before deciding whether to retry.")
                } catch {
                    guard sequence.mutationDisposition.mutationDispatched else {
                        if let peekabooError = error as? PeekabooError,
                           case .permissionDeniedAccessibility = peekabooError
                        {
                            throw PixelFocusActionPreDispatchFailure(
                                causeDescription: error.localizedDescription)
                        }
                        throw error
                    }
                    let leaf = DesktopActionFailure.preDispatchRefusal(
                        reason: .targetUnavailable,
                        message: error.localizedDescription)
                    throw sequence.failure(
                        combining: leaf,
                        message: "Pixel-focus typing could not prove its destination after focusing.",
                        hint: "Observe the exact target before deciding whether to retry.",
                        causeDescription: error.localizedDescription)
                }
            },
            finalize: self.operationFinalizer)

        _ = try await self.desktopOperationExecutor.executeWithTargetIdentity(plan)
        guard let payloadSummary, sequenceResolution != nil else {
            throw PeekabooError.operationError(message: "Pixel-focus typing produced no result")
        }
        return UIAutomationActionResult(
            payload: payloadSummary.result,
            outcome: sequenceResolution?.outcome,
            targetIdentity: DesktopTargetIdentity(exactWindow: exactWindow))
    }

    func prepareEffectConfirmationBaseline(
        _ confirmation: ExactLiteralTypingEffectConfirmation?,
        lanePreparation: @escaping @MainActor () async -> Void) async -> ExactWindowFocusSnapshot?
    {
        await lanePreparation()
        guard let confirmation else { return nil }
        return await self.exactFocusedValueSnapshot(for: confirmation)
    }

    func exactFocusedValueSnapshot(
        for confirmation: ExactLiteralTypingEffectConfirmation,
        retainedElement: RetainedFocusElement? = nil,
        timeout: Duration = .milliseconds(200)) async -> ExactWindowFocusSnapshot?
    {
        guard timeout > .zero else { return nil }
        let reader = self.exactFocusedElementValueReader
        let processStartIdentityProvider = self.processStartIdentityProvider
        let focusedElement = confirmation.focusedElement
        let expectedGeneration = confirmation.processStartIdentity
        let observation = await self.exactFocusedValueRunner(
            focusedElement.processIdentifier,
            expectedGeneration,
            timeout)
        {
            guard processStartIdentityProvider(focusedElement.processIdentifier) == expectedGeneration else {
                return Result<ExactWindowFocusSnapshot, FocusedElementReceiptError>.failure(.processMismatch)
            }
            let observation = reader(focusedElement, retainedElement)
            guard processStartIdentityProvider(focusedElement.processIdentifier) == expectedGeneration else {
                return Result<ExactWindowFocusSnapshot, FocusedElementReceiptError>.failure(.processMismatch)
            }
            return observation
        }
        guard let observation,
              case let .success(snapshot) = observation,
              snapshot.nativeElement != nil,
              confirmation.readableValue(from: observation, retainedElement: retainedElement) != nil
        else { return nil }
        return snapshot
    }

    private func confirmExactLiteralTypingEffect(
        from outcome: DesktopActionOutcome,
        confirmation: ExactLiteralTypingEffectConfirmation?,
        baseline: ExactWindowFocusSnapshot?) async -> DesktopActionOutcome
    {
        guard let confirmation,
              let baseline,
              let retainedElement = baseline.nativeElement,
              let preflightValue = baseline.value,
              let expected = confirmation.expectedChange(from: preflightValue, selection: baseline.selection)
        else { return outcome }
        let timing = self.effectConfirmationTiming
        let deadline = timing.now().advanced(by: timing.timeout)
        var sampleCount = 0
        while !Task.isCancelled, sampleCount < timing.maximumSampleCount {
            let sampleStart = timing.now()
            guard sampleStart < deadline else { return outcome }
            sampleCount += 1
            let sampleTimeout = min(.milliseconds(200), sampleStart.duration(to: deadline))
            guard let observed = await self.exactFocusedValueSnapshot(
                for: confirmation,
                retainedElement: retainedElement,
                timeout: sampleTimeout),
                let observedValue = observed.value,
                !Task.isCancelled
            else { return outcome }
            if observedValue.utf8.elementsEqual(expected.utf8) {
                return confirmation.confirmedOutcome(
                    from: outcome,
                    previousValue: preflightValue,
                    selection: baseline.selection,
                    observedValue: observedValue)
            }
            let now = timing.now()
            guard now < deadline else { return outcome }
            do {
                try await timing.sleep(min(timing.interval, now.duration(to: deadline)))
            } catch {
                return outcome
            }
        }
        return outcome
    }

    private static func timeInterval(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds) +
            TimeInterval(components.attoseconds) / 1_000_000_000_000_000_000
    }

    private static func runExactFocusedValueObservation(
        processIdentifier: pid_t,
        processStartIdentity: UInt64,
        timeout: Duration,
        operation: @escaping @Sendable () -> Result<ExactWindowFocusSnapshot, FocusedElementReceiptError>) async
        -> Result<ExactWindowFocusSnapshot, FocusedElementReceiptError>?
    {
        try? await ElementDetectionTimeoutRunner.runDetached(
            targetProcessIdentifier: processIdentifier,
            targetProcessStartIdentity: processStartIdentity,
            seconds: self.timeInterval(timeout),
            operation: operation)
    }

    private static func plannedKeyPressCount(_ actions: [TypeAction]) -> Int {
        actions.reduce(into: 0) { count, action in
            switch action {
            case let .text(text): count += text.count
            case .key: count += 1
            case .clear: count += 2
            }
        }
    }
}
