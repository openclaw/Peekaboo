import AppKit
import AXorcist
import CoreGraphics
import Darwin
import Foundation
import os.log
import PeekabooFoundation

/// Service for handling keyboard shortcuts and hotkeys.
@MainActor
public final class HotkeyService {
    private struct HeldHotkeyState {
        var pressedModifierKeyCodes: Set<Int64> = []
        var primaryKeyIsDown = false
        var emittedUnitCount = 0
    }

    private let logger = Logger(subsystem: "boo.peekaboo.core", category: "HotkeyService")
    private let postEventAccessEvaluator: @MainActor @Sendable () -> Bool
    private let eventPoster: @MainActor @Sendable (CGEvent, pid_t) -> Void
    private let foregroundEventPoster: @MainActor @Sendable (CGEvent) -> Void
    private let frontmostApplicationResolver: @MainActor @Sendable () -> NSRunningApplication?
    private let runningApplicationResolver: @MainActor @Sendable (pid_t) -> NSRunningApplication?
    private let processStartIdentityProvider: @Sendable (pid_t) -> UInt64?
    private let clipboardChangeCountProvider: @MainActor @Sendable () -> Int
    private let holdSleeper: @MainActor @Sendable (UInt64) async throws -> Void
    private let heldInterEventDelay: @MainActor @Sendable () -> Void
    private let backgroundWindowPreparer: @MainActor (
        UIAutomationTarget.ExactWindow, @escaping @MainActor () throws -> Void) async throws -> DesktopActionOutcome
    let inputPolicy: UIInputPolicy
    private let actionInputDriver: any ActionInputDriving
    private let focusedTextHotkey: @MainActor (
        String, CGEventFlags, pid_t, UIAutomationTarget.ExactWindow?) throws -> Bool
    private let desktopOperationExecutor: DesktopOperationExecutor
    private let operationFinalizer: @MainActor () -> Void

    public convenience init(
        inputPolicy: UIInputPolicy = .currentBehavior,
        postEventAccessEvaluator: @escaping @MainActor @Sendable ()
            -> Bool = { CGPreflightPostEventAccess() },
        eventPoster: (@MainActor @Sendable (CGEvent, pid_t) -> Void)? = nil,
        runningApplicationResolver: @escaping @MainActor @Sendable (pid_t) -> NSRunningApplication? = {
            NSRunningApplication(processIdentifier: $0)
        })
    {
        self.init(
            inputPolicy: inputPolicy,
            actionInputDriver: ActionInputDriver(),
            postEventAccessEvaluator: postEventAccessEvaluator,
            eventPoster: eventPoster ?? Self.defaultTargetedEventPoster,
            runningApplicationResolver: runningApplicationResolver,
            processStartIdentityProvider: SystemIdentityResolver.processStartIdentity,
            desktopOperationExecutor: DesktopOperationExecutor())
    }

    init(
        inputPolicy: UIInputPolicy = .currentBehavior,
        actionInputDriver: any ActionInputDriving = ActionInputDriver(),
        focusedTextHotkey: @escaping @MainActor (
            String, CGEventFlags, pid_t, UIAutomationTarget.ExactWindow?) throws
            -> Bool = { key, flags, pid, exactWindow in
                try BackgroundInputDriver.performFocusedTextHotkey(
                    primaryKey: key,
                    modifierFlags: flags,
                    targetProcessIdentifier: pid,
                    exactWindow: exactWindow)
            },
        postEventAccessEvaluator: @escaping @MainActor @Sendable ()
            -> Bool = { CGPreflightPostEventAccess() },
        eventPoster: @escaping @MainActor @Sendable (CGEvent, pid_t) -> Void = HotkeyService.defaultTargetedEventPoster,
        foregroundEventPoster: @escaping @MainActor @Sendable (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) },
        frontmostApplicationResolver: @escaping @MainActor @Sendable () -> NSRunningApplication? = {
            NSWorkspace.shared.frontmostApplication
        },
        runningApplicationResolver: @escaping @MainActor @Sendable (pid_t) -> NSRunningApplication? = {
            NSRunningApplication(processIdentifier: $0)
        },
        processStartIdentityProvider: @escaping @Sendable (pid_t) -> UInt64? =
            SystemIdentityResolver.processStartIdentity,
        clipboardChangeCountProvider: @escaping @MainActor @Sendable () -> Int = {
            NSPasteboard.general.changeCount
        },
        holdSleeper: @escaping @MainActor @Sendable (UInt64) async throws -> Void = {
            try await Task.sleep(for: .nanoseconds($0))
        },
        heldInterEventDelay: @escaping @MainActor @Sendable () -> Void = { usleep(1000) },
        backgroundWindowPreparer: @escaping @MainActor (
            UIAutomationTarget.ExactWindow, @escaping @MainActor () throws -> Void) async throws
            -> DesktopActionOutcome = {
                try await BackgroundWindowKeyboardPreparation.perform(target: $0, validateOwnership: $1)
            },
        desktopOperationExecutor: DesktopOperationExecutor = DesktopOperationExecutor(),
        operationFinalizer: @escaping @MainActor () -> Void = {})
    {
        self.inputPolicy = inputPolicy
        self.actionInputDriver = actionInputDriver
        self.focusedTextHotkey = focusedTextHotkey
        self.postEventAccessEvaluator = postEventAccessEvaluator
        self.eventPoster = eventPoster
        self.foregroundEventPoster = foregroundEventPoster
        self.frontmostApplicationResolver = frontmostApplicationResolver
        self.runningApplicationResolver = runningApplicationResolver
        self.processStartIdentityProvider = processStartIdentityProvider
        self.clipboardChangeCountProvider = clipboardChangeCountProvider
        self.holdSleeper = holdSleeper
        self.heldInterEventDelay = heldInterEventDelay
        self.backgroundWindowPreparer = backgroundWindowPreparer
        self.desktopOperationExecutor = desktopOperationExecutor
        self.operationFinalizer = operationFinalizer
    }

    private static func defaultTargetedEventPoster(_ event: CGEvent, _ pid: pid_t) {
        BackgroundInputDriver.postEvent(event, to: pid)
    }

    /// Press a hotkey combination.
    /// Keys are comma-separated (e.g. "cmd,shift,4" or "ctrl,alt,backspace").
    @discardableResult
    public func hotkey(keys: String, holdDuration: Int) async throws -> UIInputExecutionResult {
        try await self.hotkeyWithLanePreparation(keys: keys, holdDuration: holdDuration)
    }

    func hotkeyWithLanePreparation(
        keys: String,
        holdDuration: Int,
        lanePreparation: @escaping @MainActor () async -> Void = {},
        laneCompletion: @escaping @MainActor (UIInputExecutionResult) async -> Void = { _ in }) async throws
        -> UIInputExecutionResult
    {
        self.logger.debug("Hotkey requested: '\(keys)', hold: \(holdDuration)ms")
        let parsedKeys = try Self.parsedKeys(keys)
        var application: NSRunningApplication?
        var bundleIdentifier: String?
        let plan = try DesktopOperationPlan(
            verb: .hotkey,
            selector: .focused,
            captureReceipt: DesktopOperationPlan.CaptureReceipt(target: .foreground),
            strategy: self.inputPolicy.strategy(for: .hotkey),
            prepare: {
                application = self.frontmostApplicationResolver()
                bundleIdentifier = application?.bundleIdentifier
                await lanePreparation()
            },
            routing: {
                DesktopOperationPlan.Routing(
                    strategy: self.inputPolicy.strategy(for: .hotkey, bundleIdentifier: bundleIdentifier),
                    bundleIdentifier: bundleIdentifier)
            },
            action: DesktopOperationPlan.ActionRoute {
                guard let application else {
                    throw ActionInputError.unsupported(.missingElement)
                }
                return try self.actionInputDriver.tryHotkey(application: application, keys: parsedKeys)
            },
            synthesis: DesktopOperationPlan.SynthesisRoute {
                try await self.performSyntheticHotkey(keys: parsedKeys, holdDuration: holdDuration)
                return .dispatchedUnverified(
                    delivery: DesktopActionOutcome.Delivery(mechanism: .globalEvents, mode: .foreground),
                    evidence: .deliveryAccepted)
            },
            success: laneCompletion,
            finalize: self.operationFinalizer)
        let result = try await self.desktopOperationExecutor.execute(plan)

        self.logger.debug("Hotkey completed via \(result.path.rawValue, privacy: .public)")
        return result
    }

    /// Press a hotkey combination by posting the key event to a specific process.
    ///
    /// This path avoids changing the frontmost application, but macOS delivers it differently
    /// from hardware keyboard input. Some apps only handle shortcuts for their key window and
    /// may ignore targeted events while in the background.
    @discardableResult
    public func hotkey(
        keys: String,
        holdDuration: Int,
        targetProcessIdentifier: pid_t,
        deliveryValidator: (@MainActor @Sendable () async throws -> Void)? = nil,
        expectedProcessIdentity: ApplicationProcessIdentity? = nil) async throws
        -> UIInputExecutionResult
    {
        let automationTarget: UIAutomationTarget = try .process(UIAutomationTarget.Process(
            processIdentifier: targetProcessIdentifier,
            identity: expectedProcessIdentity))
        return try await self.hotkey(
            keys: keys,
            holdDuration: holdDuration,
            automationTarget: automationTarget,
            deliveryValidator: deliveryValidator).payload
    }

    @discardableResult
    func hotkey(
        keys: String,
        holdDuration: Int,
        automationTarget: UIAutomationTarget,
        clipboardClaim: GeneralPasteboardWriteClaim? = nil,
        prepareBackgroundWindow: Bool = false,
        deliveryValidator: (@MainActor @Sendable () async throws -> Void)? = nil) async throws
        -> UIAutomationActionResult<UIInputExecutionResult>
    {
        guard let targetProcessIdentifier = automationTarget.processIdentifier else {
            throw PeekabooError.invalidInput("Targeted hotkey requires a process target")
        }
        self.logger.debug(
            "Targeted hotkey requested: '\(keys)', hold: \(holdDuration)ms, pid: \(targetProcessIdentifier)")

        try BackgroundHotkeyPolicy.validate(keys: keys)
        let parsedKeys = try Self.parsedKeys(keys)
        let plannedChord = try? HotkeyPlan(keys: parsedKeys)
        if clipboardClaim != nil || prepareBackgroundWindow {
            guard automationTarget.exactWindow != nil, holdDuration > 0,
                  !prepareBackgroundWindow ||
                  (clipboardClaim != nil && automationTarget.exactWindow?.focusedElement != nil),
                  let plannedChord,
                  Self.isPasteShortcut(primaryKey: plannedChord.primaryKey, flags: plannedChord.modifierFlags)
            else {
                throw DesktopActionFailure.preDispatchRefusal(
                    reason: .invalidRequest,
                    message: "A temporary clipboard claim requires an exact-window Cmd+V chord with a positive hold.")
            }
        }
        let isSelectAll = plannedChord.map {
            Self.isSelectAllShortcut(primaryKey: $0.primaryKey, flags: $0.modifierFlags)
        } ?? false
        var strategy = self.inputPolicy.resolvedBackgroundHotkeyStrategy(isSelectAll: isSelectAll)
        let preparationOwnershipValidator: @MainActor () throws -> Void = {
            try Task.checkCancellation()
            guard let identity = automationTarget.processIdentity,
                  self.processStartIdentityProvider(targetProcessIdentifier) == identity.processStartIdentity,
                  let clipboardClaim, self.clipboardChangeCountProvider() == clipboardClaim.changeCount
            else {
                throw DesktopActionFailure.preDispatchRefusal(
                    reason: .targetUnavailable,
                    message: "Background preparation lost its original process or temporary clipboard owner.")
            }
        }
        let targetValidator: @MainActor @Sendable () async throws -> Void = {
            if let expectedProcessIdentity = automationTarget.processIdentity,
               self.processStartIdentityProvider(targetProcessIdentifier) !=
               expectedProcessIdentity.processStartIdentity
            {
                throw PeekabooError.invalidInput(
                    "Background hotkey target process exited or changed process generation")
            }
            try await deliveryValidator?()
            if let clipboardClaim,
               self.clipboardChangeCountProvider() != clipboardClaim.changeCount
            {
                throw DesktopActionFailure.preDispatchRefusal(
                    reason: .invalidRequest,
                    message: "The temporary clipboard write was superseded; no new key input was sent.",
                    hint: "Preserve the newer clipboard contents and observe before attempting another paste.")
            }
        }
        var application: NSRunningApplication?
        var bundleIdentifier: String?
        let plan = try DesktopOperationPlan(
            verb: .hotkey,
            selector: .focused,
            captureReceipt: DesktopOperationPlan.CaptureReceipt(target: automationTarget),
            strategy: strategy.strategy,
            prepare: {
                application = self.runningApplicationResolver(targetProcessIdentifier)
                bundleIdentifier = application?.bundleIdentifier
                strategy = self.inputPolicy.resolvedBackgroundHotkeyStrategy(
                    isSelectAll: isSelectAll, bundleIdentifier: bundleIdentifier)
            },
            routing: {
                DesktopOperationPlan.Routing(
                    strategy: strategy.strategy,
                    bundleIdentifier: bundleIdentifier)
            },
            action: DesktopOperationPlan.ActionRoute {
                if isSelectAll, let plan = plannedChord {
                    try await self.validateDelivery(targetValidator, emittedUnitCount: 0)
                    try Self.validateTargetProcess(targetProcessIdentifier)
                    if try self.focusedTextHotkey(
                        plan.primaryKey,
                        plan.modifierFlags,
                        targetProcessIdentifier,
                        automationTarget.exactWindow)
                    {
                        if automationTarget.exactWindow == nil {
                            try await self.validateDelivery(
                                targetValidator,
                                emittedUnitCount: 1,
                                delivery: .init(mechanism: .accessibilityValue, mode: .background))
                        }
                        return UIInputExecutionResult.Action(outcome: .dispatchedUnverified(
                            delivery: .init(mechanism: .accessibilityValue, mode: .background),
                            evidence: .deliveryAccepted,
                            unitCount: .one))
                    }
                    // The built-in preference authorizes focused selection, not app-wide menu semantics.
                    guard !strategy.usesBuiltInPreference else {
                        throw ActionInputError.unsupported(.actionUnsupported)
                    }
                }
                // An application menu cannot certify the exact document receiver before AXPress.
                guard automationTarget.exactWindow == nil else {
                    throw ActionInputError.unsupported(.actionUnsupported)
                }
                try await self.validateDelivery(
                    targetValidator,
                    emittedUnitCount: 0)
                try Self.validateTargetProcess(targetProcessIdentifier)
                guard let application else {
                    throw ActionInputError.unsupported(.missingElement)
                }
                let actionResult = try self.actionInputDriver.tryHotkey(application: application, keys: parsedKeys)
                try await self.validateDelivery(
                    targetValidator, emittedUnitCount: 1, delivery: actionResult.outcome.delivery)
                return actionResult
            },
            synthesis: DesktopOperationPlan.SynthesisRoute {
                let holdNanoseconds = try Self.holdNanoseconds(for: holdDuration)
                var preparation = DesktopActionSequenceAccumulator()
                do {
                    if prepareBackgroundWindow, let exactWindow = automationTarget.exactWindow {
                        guard self.postEventAccessEvaluator() else {
                            throw PeekabooError.permissionDeniedEventSynthesizing
                        }
                        try preparationOwnershipValidator()
                        try await preparation.record(.outcome(self.backgroundWindowPreparer(
                            exactWindow, preparationOwnershipValidator)))
                    }
                    let outcome = try await self.performTargetedHotkey(
                        parsedKeys: parsedKeys, plannedChord: plannedChord, holdDuration: holdDuration,
                        holdNanoseconds: holdNanoseconds,
                        automationTarget: automationTarget, targetValidator: targetValidator)
                    guard prepareBackgroundWindow else { return outcome }
                    preparation.record(.outcome(outcome))
                    guard let result = preparation.successResolution().outcome else {
                        throw PeekabooError.operationError(message: "Prepared hotkey outcomes could not be composed")
                    }
                    return result
                } catch {
                    guard preparation.mutationDisposition.mutationDispatched else { throw error }
                    throw preparation.failure(
                        combining: BackgroundWindowKeyboardPreparation.leafFailure(
                            error, delivery: automationTarget.keyboardDelivery),
                        message: "Prepared background hotkey did not finish; observe before another input.")
                }
            },
            finalize: self.operationFinalizer)
        let result: UIAutomationActionResult<UIInputExecutionResult>
        do {
            result = try await self.desktopOperationExecutor.executeWithTargetIdentity(plan)
        } catch let error as ActionInputError where error == .unsupported(.actionUnsupported) &&
            automationTarget.exactWindow != nil &&
            strategy.strategy == .actionOnly
        {
            throw DesktopActionFailure.preDispatchRefusal(
                reason: .operationUnsupported,
                message: "Exact-window hotkeys cannot use application-wide menu actions.",
                hint: "Use actionFirst to permit receipt-pinned background keyboard delivery.")
        }

        self.logger.debug("Targeted hotkey completed via \(result.payload.path.rawValue, privacy: .public)")
        return result
    }

    private func performTargetedHotkey(
        parsedKeys: [String],
        plannedChord: HotkeyPlan?,
        holdDuration: Int,
        holdNanoseconds: UInt64,
        automationTarget: UIAutomationTarget,
        targetValidator: @escaping @MainActor @Sendable () async throws -> Void) async throws -> DesktopActionOutcome
    {
        guard let targetProcessIdentifier = automationTarget.processIdentifier else {
            throw PeekabooError.invalidInput("Targeted hotkey requires a process target")
        }
        try await self.validateDelivery(
            targetValidator,
            emittedUnitCount: 0)
        try Self.validateTargetProcess(targetProcessIdentifier)
        let plan = try plannedChord ?? HotkeyPlan(keys: parsedKeys)
        let emittedUnitCount = try await self.postHotkey(
            plan,
            holdNanoseconds: holdNanoseconds,
            targetProcessIdentifier: targetProcessIdentifier,
            deliveryValidator: targetValidator,
            cleanupProcessIdentity: automationTarget.exactWindow?.identity.processIdentity)

        do {
            if holdDuration <= 0 {
                try await Task.sleep(for: .milliseconds(10))
            }
            // The chord's effect can change focus; exact destination proof belongs before delivery.
            if automationTarget.exactWindow == nil {
                try await self.validateDelivery(targetValidator, emittedUnitCount: emittedUnitCount)
            }
        } catch let error as InputDeliveryIndeterminateError {
            throw error
        } catch {
            throw InputDeliveryIndeterminateError(
                operation: .hotkey,
                emittedUnitCount: emittedUnitCount,
                causeDescription: error.localizedDescription)
        }
        return .dispatchedUnverified(
            delivery: automationTarget.keyboardDelivery,
            evidence: .deliveryAccepted,
            unitCount: holdNanoseconds > 0 && automationTarget.exactWindow != nil
                ? DesktopActionOutcome.DispatchUnitCount(emittedUnitCount)
                : nil)
    }

    private func performSyntheticHotkey(keys: [String], holdDuration: Int) async throws {
        guard !BackgroundOnlyPolicy.isEnabled else {
            throw DesktopActionFailure.preDispatchRefusal(
                reason: .operationUnsupported,
                message: BackgroundOnlyPolicy.refusalMessage,
                hint: BackgroundOnlyPolicy.refusalHint)
        }
        let plan = try HotkeyPlan(keys: keys)
        let holdNanoseconds = try Self.holdNanoseconds(for: holdDuration)
        let source = CGEventSource(stateID: .hidSystemState)
        guard let events = ForegroundKeyboardEventPair(
            source: source,
            keyCode: plan.keyCode,
            keyDownFlags: plan.modifierFlags)
        else {
            throw PeekabooError.operationError(message: "Failed to create keyboard events")
        }

        try Task.checkCancellation()
        self.foregroundEventPoster(events.keyDown)
        var emittedUnitCount = 1
        var keyUpPosted = false
        func releaseKey() {
            guard !keyUpPosted else { return }
            self.foregroundEventPoster(events.keyUp)
            emittedUnitCount += 1
            keyUpPosted = true
        }
        defer { releaseKey() }

        do {
            if holdNanoseconds > 0 {
                try await self.holdSleeper(holdNanoseconds)
            }

            releaseKey()

            if holdDuration <= 0 {
                try await self.holdSleeper(10_000_000)
            }
        } catch {
            releaseKey()
            throw InputDeliveryIndeterminateError(
                operation: .hotkey,
                emittedUnitCount: emittedUnitCount,
                causeDescription: error.localizedDescription,
                delivery: .init(mechanism: .globalEvents, mode: .foreground))
        }
    }

    private func postHotkey(
        _ plan: HotkeyPlan,
        holdNanoseconds: UInt64,
        targetProcessIdentifier: pid_t,
        deliveryValidator: (@MainActor @Sendable () async throws -> Void)? = nil,
        cleanupProcessIdentity: ApplicationProcessIdentity? = nil) async throws
        -> Int
    {
        guard self.postEventAccessEvaluator() else {
            throw PeekabooError.permissionDeniedEventSynthesizing
        }

        let eventPlan = try BackgroundInputDriver.keyboardEventPlan(
            keyCode: plan.keyCode,
            flags: plan.modifierFlags,
            targetProcessIdentifier: targetProcessIdentifier)

        if let cleanupProcessIdentity {
            return try await self.postHeldHotkey(
                eventPlan,
                holdNanoseconds: holdNanoseconds,
                targetProcessIdentifier: targetProcessIdentifier,
                deliveryValidator: deliveryValidator,
                cleanupProcessIdentity: cleanupProcessIdentity)
        }

        var pressedModifierKeyCodes: Set<Int64> = []
        var primaryKeyIsDown = false
        var emittedUnitCount = 0
        defer {
            if primaryKeyIsDown {
                self.eventPoster(eventPlan.primaryKeyUpEvent, targetProcessIdentifier)
            }
            for event in eventPlan.modifierKeyUpEvents where pressedModifierKeyCodes.contains(
                event.getIntegerValueField(.keyboardEventKeycode))
            {
                self.eventPoster(event, targetProcessIdentifier)
            }
        }

        do {
            // Exact-window targeting must fail before the first event is posted. Validate again after
            // the modifier sequence because focus can move while those events are being delivered.
            try await self.validateDelivery(
                deliveryValidator,
                emittedUnitCount: emittedUnitCount)

            for event in eventPlan.modifierKeyDownEvents {
                pressedModifierKeyCodes.insert(event.getIntegerValueField(.keyboardEventKeycode))
                self.eventPoster(event, targetProcessIdentifier)
                emittedUnitCount += 1
                usleep(1000)
            }

            try await self.validateDelivery(
                deliveryValidator,
                emittedUnitCount: emittedUnitCount)
            primaryKeyIsDown = true
            self.eventPoster(eventPlan.primaryKeyDownEvent, targetProcessIdentifier)
            emittedUnitCount += 1

            if holdNanoseconds > 0 {
                try await Task.sleep(for: .nanoseconds(holdNanoseconds))
            }

            self.eventPoster(eventPlan.primaryKeyUpEvent, targetProcessIdentifier)
            emittedUnitCount += 1
            primaryKeyIsDown = false
            for event in eventPlan.modifierKeyUpEvents {
                usleep(1000)
                self.eventPoster(event, targetProcessIdentifier)
                emittedUnitCount += 1
                pressedModifierKeyCodes.remove(event.getIntegerValueField(.keyboardEventKeycode))
            }
            return emittedUnitCount
        } catch let error as InputDeliveryIndeterminateError {
            throw error
        } catch {
            guard emittedUnitCount > 0 else { throw error }
            throw InputDeliveryIndeterminateError(
                operation: .hotkey,
                emittedUnitCount: emittedUnitCount,
                causeDescription: error.localizedDescription)
        }
    }

    private func postHeldHotkey(
        _ eventPlan: BackgroundInputDriver.KeyboardEventPlan,
        holdNanoseconds: UInt64,
        targetProcessIdentifier: pid_t,
        deliveryValidator: (@MainActor @Sendable () async throws -> Void)?,
        cleanupProcessIdentity: ApplicationProcessIdentity) async throws -> Int
    {
        var state = HeldHotkeyState()

        do {
            for event in eventPlan.modifierKeyDownEvents {
                if state.emittedUnitCount > 0 {
                    self.heldInterEventDelay()
                }
                try await self.validateDelivery(
                    deliveryValidator,
                    emittedUnitCount: state.emittedUnitCount)
                state.pressedModifierKeyCodes.insert(event.getIntegerValueField(.keyboardEventKeycode))
                self.eventPoster(event, targetProcessIdentifier)
                state.emittedUnitCount += 1
            }

            if state.emittedUnitCount > 0 {
                self.heldInterEventDelay()
            }
            try await self.validateDelivery(
                deliveryValidator,
                emittedUnitCount: state.emittedUnitCount)
            state.primaryKeyIsDown = true
            self.eventPoster(eventPlan.primaryKeyDownEvent, targetProcessIdentifier)
            state.emittedUnitCount += 1

            try await self.holdSleeper(holdNanoseconds)
            try self.releaseHeldHotkey(
                eventPlan,
                targetProcessIdentifier: targetProcessIdentifier,
                cleanupProcessIdentity: cleanupProcessIdentity,
                state: &state)
            return state.emittedUnitCount
        } catch {
            guard state.emittedUnitCount > 0 else { throw error }
            let operationCause = error.localizedDescription
            do {
                try self.releaseHeldHotkey(
                    eventPlan,
                    targetProcessIdentifier: targetProcessIdentifier,
                    cleanupProcessIdentity: cleanupProcessIdentity,
                    state: &state)
            } catch {
                throw InputDeliveryIndeterminateError(
                    operation: .hotkey,
                    emittedUnitCount: state.emittedUnitCount,
                    causeDescription: "\(operationCause) Cleanup failed closed: \(error.localizedDescription)")
            }
            throw InputDeliveryIndeterminateError(
                operation: .hotkey,
                emittedUnitCount: state.emittedUnitCount,
                causeDescription: "\(operationCause) Held keys were released to the original process generation.")
        }
    }

    private func releaseHeldHotkey(
        _ eventPlan: BackgroundInputDriver.KeyboardEventPlan,
        targetProcessIdentifier: pid_t,
        cleanupProcessIdentity: ApplicationProcessIdentity,
        state: inout HeldHotkeyState) throws
    {
        guard cleanupProcessIdentity.processIdentifier == targetProcessIdentifier else {
            throw PeekabooError.operationError(
                message: "Held hotkey cleanup process receipt does not match its target PID")
        }

        if state.primaryKeyIsDown {
            try self.requireCleanupProcessGeneration(cleanupProcessIdentity)
            self.eventPoster(eventPlan.primaryKeyUpEvent, targetProcessIdentifier)
            state.emittedUnitCount += 1
            state.primaryKeyIsDown = false
        }
        for event in eventPlan.modifierKeyUpEvents {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            guard state.pressedModifierKeyCodes.contains(keyCode) else { continue }
            self.heldInterEventDelay()
            try self.requireCleanupProcessGeneration(cleanupProcessIdentity)
            self.eventPoster(event, targetProcessIdentifier)
            state.emittedUnitCount += 1
            state.pressedModifierKeyCodes.remove(keyCode)
        }
    }

    private func requireCleanupProcessGeneration(_ identity: ApplicationProcessIdentity) throws {
        guard self.processStartIdentityProvider(identity.processIdentifier) == identity.processStartIdentity else {
            throw PeekabooError.snapshotStale(
                "Original hotkey process generation disappeared; cleanup was not retargeted to the recycled PID")
        }
    }

    private func validateDelivery(
        _ deliveryValidator: (@MainActor @Sendable () async throws -> Void)?,
        emittedUnitCount: Int,
        delivery: DesktopActionOutcome.Delivery? = nil) async throws
    {
        guard let deliveryValidator else { return }

        do {
            try await deliveryValidator()
        } catch let error as InputDeliveryIndeterminateError {
            throw error
        } catch {
            guard emittedUnitCount > 0 else { throw error }
            throw InputDeliveryIndeterminateError(
                operation: .hotkey,
                emittedUnitCount: emittedUnitCount,
                causeDescription: error.localizedDescription,
                delivery: delivery)
        }
    }

    private static func holdNanoseconds(for holdDuration: Int) throws -> UInt64 {
        let holdMilliseconds = max(0, holdDuration)
        let (nanoseconds, overflow) = UInt64(holdMilliseconds).multipliedReportingOverflow(by: 1_000_000)
        if overflow {
            throw PeekabooError.invalidInput("Hold duration is too large")
        }

        return nanoseconds
    }

    private static func validateTargetProcess(_ targetProcessIdentifier: pid_t) throws {
        guard targetProcessIdentifier > 0 else {
            throw PeekabooError.invalidInput("Target process identifier must be greater than 0")
        }

        guard self.isProcessAlive(targetProcessIdentifier) else {
            throw PeekabooError.invalidInput("Target process identifier is not running: \(targetProcessIdentifier)")
        }
    }

    private static func isProcessAlive(_ processIdentifier: pid_t) -> Bool {
        errno = 0
        if kill(processIdentifier, 0) == 0 {
            return true
        }

        return errno == EPERM
    }
}

#if DEBUG
extension HotkeyService {
    public func normalizeKeysForTesting(_ raw: [String]) -> [String] {
        raw.map { HotkeyKey.normalizedName(for: $0) }
    }

    public func parsedKeysForTesting(_ raw: String) throws -> [String] {
        try Self.parsedKeys(raw)
    }

    func targetedHotkeyPlanForTesting(_ raw: [String]) throws
    -> (primaryKey: String, keyCode: CGKeyCode, flags: CGEventFlags) {
        let plan = try HotkeyPlan(keys: raw)
        return (plan.primaryKey, plan.keyCode, plan.modifierFlags)
    }

    static func holdNanosecondsForTesting(_ holdDuration: Int) throws -> UInt64 {
        try self.holdNanoseconds(for: holdDuration)
    }

    static func isProcessAliveForTesting(_ processIdentifier: pid_t) -> Bool {
        self.isProcessAlive(processIdentifier)
    }
}
#endif
