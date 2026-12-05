import AppKit
import AXorcist
import CoreGraphics
import Foundation
import PeekabooFoundation

private struct ForegroundCloseWindowRemainedVisibleError: Error {}

@MainActor
extension WindowManagementService {
    func closeWindowWithForegroundFallbackResult(
        target: WindowTarget,
        expectedIdentity: WindowMutationIdentity) async throws -> DesktopActionResult<Void>
    {
        let targetReceipt = expectedIdentity.actionTargetReceipt
        var sequence = DesktopActionSequenceAccumulator()
        var cleanupFailureDescription: String?

        do {
            let outcome = try await self.operationLaneCoordinator.run(scope: .global, access: .write) {
                try self.validatePinnedWindowMutation(target: target, expectedIdentity: expectedIdentity)
                let trackedWindowID = expectedIdentity.windowID
                let exactTarget = WindowTarget.windowId(trackedWindowID)
                try Task.checkCancellation()
                let windowServerInfo = self.windowIdentityService
                    .getWindowServerInfo(windowID: CGWindowID(trackedWindowID))
                guard hasSufficientMetadataForPinnedClose(
                    hasWindowServerMetadata: windowServerInfo != nil,
                    expectedMinimized: expectedIdentity.isMinimized == true)
                else {
                    throw PeekabooError.windowNotFound(criteria: "windowId \(trackedWindowID)")
                }

                let backgroundAttempt = if expectedIdentity.isMinimized == true {
                    PinnedWindowCloseAttemptResult(dispatchCount: 0, disappeared: false)
                } else {
                    try await self.attemptPinnedBackgroundClose(expectedIdentity)
                }
                if backgroundAttempt.dispatched {
                    let backgroundOutcome = backgroundAttempt.disappeared
                        ? WindowManagementActionOutcome.confirmedChange(
                            delivery: WindowManagementActionOutcome.backgroundActionDelivery,
                            dispatchCount: backgroundAttempt.dispatchCount)
                        : DesktopActionOutcome.suspectedNoop(
                            delivery: WindowManagementActionOutcome.backgroundActionDelivery,
                            unitCount: Self.windowDispatchUnitCount(backgroundAttempt.dispatchCount))
                    if backgroundAttempt.disappeared {
                        return backgroundOutcome
                    }
                    sequence.record(.outcome(backgroundOutcome))
                }

                self.logger.warning(
                    "Background close left window; foreground fallback. id=\(trackedWindowID, privacy: .public)")

                do {
                    try Task.checkCancellation()
                    return try await Self.closeAfterPreparingForegroundIdentity(
                        expectedIdentity: expectedIdentity,
                        restoreMinimized: {
                            try await self.restorePinnedMinimizedWindow(
                                expectedIdentity,
                                onDispatchAccepted: {
                                    ForegroundCloseRecoveryAccounting.recordAcceptedDispatch(in: &sequence)
                                })
                        },
                        attemptExactClose: { try await self.attemptPinnedBackgroundClose($0) },
                        recordExactClose: { outcome in
                            sequence.record(.outcome(outcome))
                            return sequence
                        },
                        foregroundFallback: { focusIdentity in
                            let window = try await self.element(for: exactTarget)
                            try self.validatePinnedWindowElement(window, expectedIdentity: focusIdentity)
                            let focusService = FocusManagementService(
                                applications: self.applicationService,
                                operationLaneCoordinator: self.operationLaneCoordinator)
                            try await focusService.focusWindowWithOwnedLane(
                                windowID: CGWindowID(trackedWindowID),
                                options: foregroundCloseFocusOptions(),
                                expectedIdentity: focusIdentity,
                                onDispatch: { record in
                                    sequence.record(record.sequenceStep)
                                })
                            try await self.requirePinnedForegroundCloseReadiness(
                                focusIdentity,
                                focusSucceeded: true)

                            try await self.dispatchForegroundCloseHotkey(
                                keys: ["cmd", "w"],
                                sequence: &sequence)
                            if try await self.pinnedWindowDisappeared(expectedIdentity) {
                                return try Self.confirmedCloseOutcome(sequence)
                            }

                            // Cmd-W may surface a sheet or move key status to a sibling. Re-prove the exact
                            // target immediately before the broader Cmd-Shift-W fallback.
                            try await self.requirePinnedForegroundCloseReadiness(
                                focusIdentity,
                                focusSucceeded: true)
                            try await self.dispatchForegroundCloseHotkey(
                                keys: ["cmd", "shift", "w"],
                                sequence: &sequence)
                            if try await self.pinnedWindowDisappeared(expectedIdentity) {
                                return try Self.confirmedCloseOutcome(sequence)
                            }

                            throw ForegroundCloseWindowRemainedVisibleError()
                        })
                } catch is CancellationError
                    where !sequence.mutationDisposition.mutationDispatched
                {
                    throw CancellationError()
                } catch {
                    if ForegroundCloseRecoveryAccounting.shouldRecover(
                        wasMinimized: expectedIdentity.isMinimized == true,
                        sequence: sequence)
                    {
                        if let failureDetail = await self.reminimizePinnedWindowAfterCloseFailure(
                            expectedIdentity,
                            onDispatchAccepted: {
                                ForegroundCloseRecoveryAccounting.recordAcceptedDispatch(in: &sequence)
                            })
                        {
                            cleanupFailureDescription = failureDetail
                            self.logger.error(
                                """
                                Failed to re-minimize window after foreground close failure. \
                                id=\(trackedWindowID, privacy: .public) detail=\(failureDetail, privacy: .public)
                                """)
                        }
                    }
                    throw error
                }
            }
            return DesktopActionResult(outcome: outcome)
        } catch is ForegroundCloseWindowRemainedVisibleError {
            throw Self.remainedVisibleCloseFailure(
                sequence: sequence,
                targetReceipt: targetReceipt,
                cleanupFailureDescription: cleanupFailureDescription)
        } catch let failure as DesktopActionFailure {
            throw Self.compositeCloseFailure(
                failure,
                sequence: sequence,
                targetReceipt: targetReceipt,
                cleanupFailureDescription: cleanupFailureDescription)
        } catch is CancellationError {
            if let failure = sequence.cancellationFailure(
                fallbackRoute: .local,
                message: "Window close was cancelled after dispatch may have begun.",
                hint: "Observe the exact window before retrying close.",
                causeDescription: Self.combinedCauseDescription(
                    "Close task cancelled",
                    cleanupFailure: cleanupFailureDescription) ?? "Close task cancelled")
            {
                throw failure.attributed(to: targetReceipt)
            }
            throw CancellationError()
        } catch {
            let failure = WindowManagementActionOutcome.refused(action: "close window", error: error)
            throw sequence.failure(
                combining: failure,
                message: "Window close did not complete with a verified exact result.",
                hint: "Observe the exact window before retrying close.",
                causeDescription: Self.combinedCauseDescription(
                    failure.causeDescription ?? error.localizedDescription,
                    cleanupFailure: cleanupFailureDescription))
                .attributed(to: targetReceipt)
        }
    }

    private func dispatchForegroundCloseHotkey(
        keys: [String],
        sequence: inout DesktopActionSequenceAccumulator) async throws
    {
        try Task.checkCancellation()
        do {
            try InputDriver.hotkey(keys: keys, holdDuration: 0.05)
            sequence.record(.dispatched(
                route: .local,
                delivery: .init(mechanism: .globalEvents, mode: .foreground),
                unitCount: .one))
        } catch {
            sequence.record(.mayHaveDispatched(
                route: .local,
                delivery: .init(mechanism: .globalEvents, mode: .foreground),
                unitCount: .one))
            throw error
        }
    }

    private static func confirmedCloseOutcome(
        _ sequence: DesktopActionSequenceAccumulator) throws -> DesktopActionOutcome
    {
        let resolution = sequence.successResolution()
        guard case .definite = resolution.mutationDisposition,
              let delivery = resolution.outcome?.delivery,
              let unitCount = resolution.mutationDisposition.unitCount
        else {
            throw PeekabooError.commandFailed(
                "Verified window close completed without exact dispatch accounting")
        }
        return .confirmedChange(delivery: delivery, unitCount: unitCount)
    }

    static func remainedVisibleCloseFailure(
        sequence: DesktopActionSequenceAccumulator,
        targetReceipt: DesktopActionTargetReceipt,
        cleanupFailureDescription: String? = nil) -> DesktopActionFailure
    {
        let resolution = sequence.successResolution()
        guard let delivery = resolution.outcome?.delivery else {
            let fallback = WindowManagementActionOutcome.refused(
                action: "close window",
                error: OperationError.interactionFailed(
                    action: "close window",
                    reason: "Foreground close completed without canonical delivery evidence"))
            return sequence.failure(
                combining: fallback,
                message: "Window close did not complete with a verified exact result.",
                hint: "Observe the exact window before retrying close.",
                causeDescription: Self.combinedCauseDescription(
                    fallback.causeDescription ?? fallback.message,
                    cleanupFailure: cleanupFailureDescription))
                .attributed(to: targetReceipt)
        }
        return DesktopActionFailure.dispatchedUnverified(
            delivery: delivery,
            evidence: .deliveryAccepted,
            unitCount: resolution.mutationDisposition.unitCount,
            message: "Foreground close was dispatched, but the exact window remained visible.",
            hint: "Observe the exact window before retrying.",
            causeDescription: cleanupFailureDescription)
            .attributed(to: targetReceipt)
    }

    static func compositeCloseFailure(
        _ failure: DesktopActionFailure,
        sequence: DesktopActionSequenceAccumulator,
        targetReceipt: DesktopActionTargetReceipt,
        cleanupFailureDescription: String? = nil) -> DesktopActionFailure
    {
        let resolution = sequence.successResolution()
        if failure.outcome.delivery == resolution.outcome?.delivery,
           failure.outcome.dispatchState.unitCount == resolution.mutationDisposition.unitCount
        {
            return Self.appendingCleanupFailure(cleanupFailureDescription, to: failure)
                .attributed(to: targetReceipt)
        }
        return sequence.failure(
            combining: failure,
            message: "Window close did not complete with a verified exact result.",
            hint: "Observe the exact window before retrying close.",
            causeDescription: Self.combinedCauseDescription(
                failure.causeDescription ?? failure.message,
                cleanupFailure: cleanupFailureDescription))
            .attributed(to: targetReceipt)
    }

    static func combinedCauseDescription(
        _ primaryCause: String?,
        cleanupFailure: String?) -> String?
    {
        switch (primaryCause, cleanupFailure) {
        case (nil, nil):
            nil
        case let (primary?, nil):
            primary
        case let (nil, cleanup?):
            cleanup
        case let (primary?, cleanup?):
            "\(primary); \(cleanup)"
        }
    }

    private static func appendingCleanupFailure(
        _ cleanupFailureDescription: String?,
        to failure: DesktopActionFailure) -> DesktopActionFailure
    {
        guard let cleanupFailureDescription else { return failure }
        let combined = Self.combinedCauseDescription(
            failure.causeDescription,
            cleanupFailure: cleanupFailureDescription)
        return DesktopActionFailure(
            outcome: failure.outcome,
            message: failure.message,
            hint: failure.hint,
            causeDescription: combined,
            standardErrorCode: failure.standardErrorCode,
            targetReceipt: failure.targetReceipt,
            selectedLeafEvidence: failure.selectedLeafEvidence,
            screenCaptureKitOwnershipDiagnostic: failure.screenCaptureKitOwnershipDiagnostic,
            desktopObservationTargetChangeDiagnostic: failure.desktopObservationTargetChangeDiagnostic)
            ?? failure
    }

    private static func windowDispatchUnitCount(
        _ count: Int) -> DesktopActionOutcome.DispatchUnitCount
    {
        guard let count = DesktopActionOutcome.DispatchUnitCount(count) else {
            preconditionFailure("A window dispatch count must be positive")
        }
        return count
    }

    static func closeAfterPreparingForegroundIdentity(
        expectedIdentity: WindowMutationIdentity,
        restoreMinimized: @MainActor () async throws -> WindowMutationIdentity,
        attemptExactClose: @MainActor (WindowMutationIdentity) async throws -> PinnedWindowCloseAttemptResult,
        recordExactClose: @MainActor (DesktopActionOutcome) -> DesktopActionSequenceAccumulator,
        foregroundFallback: @MainActor (WindowMutationIdentity) async throws -> DesktopActionOutcome) async throws
        -> DesktopActionOutcome
    {
        let focusIdentity = try await prepareForegroundCloseIdentity(
            expectedIdentity: expectedIdentity,
            restoreMinimized: restoreMinimized)

        if expectedIdentity.isMinimized == true {
            // Cmd-W follows AppKit's key window, which can differ from AXFocusedWindow; exact close does not.
            let attempt = try await attemptExactClose(focusIdentity)
            if attempt.dispatched {
                let delivery = WindowManagementActionOutcome.backgroundActionDelivery
                let unitCount = Self.windowDispatchUnitCount(attempt.dispatchCount)
                let outcome: DesktopActionOutcome = attempt.disappeared
                    ? .confirmedChange(delivery: delivery, unitCount: unitCount)
                    : .suspectedNoop(delivery: delivery, unitCount: unitCount)
                let sequence = recordExactClose(outcome)
                if attempt.disappeared {
                    return try Self.confirmedCloseOutcome(sequence)
                }
            }
        }

        return try await foregroundFallback(focusIdentity)
    }
}

@MainActor
func prepareForegroundCloseIdentity(
    expectedIdentity: WindowMutationIdentity,
    restoreMinimized: @MainActor () async throws -> WindowMutationIdentity) async throws -> WindowMutationIdentity
{
    guard expectedIdentity.isMinimized == true else { return expectedIdentity }
    return try await restoreMinimized()
}

func foregroundCloseFocusOptions() -> FocusManagementService.FocusOptions {
    .init(
        timeout: 5.0,
        retryCount: 3,
        switchSpace: true,
        bringToCurrentSpace: false,
        recoverNonPositiveFrontmostProcessIdentifier: true)
}

enum ForegroundCloseRecoveryAccounting {
    static func shouldRecover(
        wasMinimized: Bool,
        sequence: DesktopActionSequenceAccumulator) -> Bool
    {
        wasMinimized && sequence.mutationDisposition.mutationDispatched
    }

    static func recordAcceptedDispatch(in sequence: inout DesktopActionSequenceAccumulator) {
        sequence.record(.dispatched(
            route: .local,
            delivery: WindowManagementActionOutcome.backgroundValueDelivery,
            unitCount: .one))
    }
}
