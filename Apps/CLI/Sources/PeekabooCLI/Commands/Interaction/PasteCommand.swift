import Commander
import Foundation
import PeekabooAutomationKit
import PeekabooCore
import PeekabooFoundation
import UniformTypeIdentifiers

/// Pastes text through background typing when targeted, otherwise uses clipboard + Cmd+V.
@available(macOS 14.0, *)
@MainActor
struct PasteCommand: ActionOutputFormattable, ErrorHandlingCommand, OutputFormattable, RuntimeBackedCommand {
    @Argument(help: "Text to paste")
    var text: String?

    @Option(name: .customLong("text"), help: "Text to paste (alternative to positional argument)")
    var textOption: String?

    @Option(name: .long, help: "Path to file to paste (copies file bytes into clipboard first)")
    var filePath: String?

    @Option(name: .long, help: "Base64 data to paste")
    var dataBase64: String?

    @Option(name: .long, help: "UTI for base64 payload or to force type")
    var uti: String?

    @Option(name: .long, help: "Optional plain-text companion when setting binary")
    var alsoText: String?

    @Flag(name: .long, help: "Allow payloads larger than 10 MB")
    var allowLarge = false

    @Option(
        help: "Delay before restoring the previous clipboard (bare values are milliseconds; " +
            "default: 250ms, maximum 10000ms)"
    )
    var restoreDelay: CLIDuration?

    @OptionGroup var target: InteractionTargetOptions
    @OptionGroup var focusOptions: FocusCommandOptions

    @RuntimeStorage var runtime: CommandRuntime?
    var runtimeOptions = CommandRuntimeOptions()
    var transactionGate: any ClipboardPasteTransactionGating = NativeClipboardPasteTransactionGate()

    private var resolvedText: String? {
        if let primary = self.text, !primary.isEmpty {
            return primary
        }
        return self.textOption
    }

    private var resolvedRestoreDelayMs: Int {
        self.restoreDelay?.roundedMilliseconds ?? ClipboardPasteTransactionGate.defaultRestoreDelayMilliseconds
    }

    private var hasExplicitPayload: Bool {
        // Any payload source OR payload-modifier flag counts: `paste --uti public.rtf`
        // or `paste --allow-large` without data must fail validation, not silently
        // paste the current clipboard. An explicitly provided empty positional ("")
        // is also an explicit payload. Only targeting/focus/delivery flags may
        // combine with the bare-paste path. The restore delay is also the
        // consumption window for a current-clipboard paste, so it is valid there.
        self.text != nil || self.textOption != nil || self.filePath != nil
            || self.dataBase64 != nil || self.uti != nil || self.alsoText != nil
            || self.allowLarge
    }

    @MainActor
    mutating func run(using runtime: CommandRuntime) async throws {
        self.runtime = runtime
        self.logger.setJsonOutputMode(self.jsonOutput)
        let clipboardMutation = PasteClipboardMutation()

        do {
            try self.validate()

            guard self.hasExplicitPayload else {
                try await self.pasteCurrentClipboard(
                    expectedPIDIdentity: self.explicitPIDIdentity()
                )
                return
            }

            let request = try self.makeWriteRequest()
            if let text = Self.backgroundPlainText(
                preferredText: self.resolvedText,
                request: request
            ) {
                let expectedPIDIdentity = try self.explicitPIDIdentity()
                if let deliveryTarget = try await self.preDispatchBackgroundTarget(
                    expectedPIDIdentity: expectedPIDIdentity
                ) {
                    try await self.pasteTextInBackground(text, request: request, target: deliveryTarget)
                    return
                }
            }

            _ = try self.temporaryClipboardProvider()
            let expectedPIDIdentity = try self.explicitPIDIdentity()
            let actionSequence = CommandActionSequenceAccumulator()
            let actionRoute = commandActionRoute(for: self.services)
            let outcome = try await self.preservingPasteSequence(actionSequence, route: actionRoute) {
                try await self.transactionGate.withExclusiveTransaction {
                    try await self.withInteractionMutationInvalidation(
                        actionSequence: actionSequence,
                        clipboardMutation: clipboardMutation
                    ) {
                        let deliveryTarget = try await self.preDispatchBackgroundTarget(
                            expectedPIDIdentity: expectedPIDIdentity,
                            requiresClipboardClaim: true
                        )
                        if deliveryTarget == nil {
                            try await self.ensureForegroundFocus(
                                recordingIn: actionSequence,
                                route: actionRoute
                            )
                        }
                        return try await self.performClipboardPasteTransaction(
                            request: request,
                            target: deliveryTarget ?? .foreground,
                            actionSequence: deliveryTarget == nil ? actionSequence : nil,
                            actionRoute: actionRoute,
                            clipboardMutation: clipboardMutation
                        )
                    }
                }
            }
            if Task.isCancelled {
                let error = ClipboardPasteOutcomeError(
                    kind: .indeterminate,
                    causeDescription: "The caller cancelled after Cmd+V dispatch completed.",
                    clipboardRestoreAttempted: true,
                    clipboardRestoreErrorDescription: outcome.restoreErrorDescription,
                    clipboardCleanupStatus: outcome.cleanupStatus
                )
                throw self.preservedPasteFailure(error, sequence: actionSequence, route: actionRoute)
            }

            let result = PasteResult(
                pastedUti: outcome.setResult.utiIdentifier,
                pastedSize: outcome.setResult.data.count,
                pastedTextPreview: outcome.setResult.textPreview,
                previousClipboardPresent: outcome.previousClipboardPresent,
                restoredUti: outcome.restoreResult?.utiIdentifier,
                restoredSize: outcome.restoreResult?.data.count,
                restoreSucceeded: outcome.cleanupStatus == .restored && outcome.restoreErrorDescription == nil,
                restoreError: outcome.restoreErrorDescription,
                restoreDelayMs: self.resolvedRestoreDelayMs,
                deliveryMode: outcome.targetPID == nil ? KeyboardDeliveryMode.foreground.rawValue :
                    KeyboardDeliveryMode.background.rawValue,
                targetPID: outcome.targetPID.map(Int.init),
                targetWindowID: outcome.targetWindowID,
                clipboardCleanupStatus: outcome.cleanupStatus?.rawValue
            )
            let actionResult = actionSequence.result(payload: result)
            let outputOutcome = Self.outputOutcome(
                actionResult.outcome,
                mutationDisposition: actionSequence.mutationDisposition,
                restoreErrorDescription: outcome.restoreErrorDescription,
                fallbackRoute: actionRoute
            )

            self.output(
                actionResult.payload,
                effect: outcome.restoreErrorDescription == nil ? .unverifiable :
                    (outputOutcome?.effect ?? .unverifiable),
                outcome: outputOutcome,
                targetIdentity: outputOutcome == nil ? nil : actionResult.targetIdentity
            ) {
                print(ActionOutcomeHumanRenderer.statusLine(for: outputOutcome, operation: "Paste"))
                print("📋 Payload: \(outcome.setResult.utiIdentifier) (\(outcome.setResult.data.count) bytes)")
                print("♻️  \(ClipboardTemporaryCleanupStatus.humanDescription(for: outcome.cleanupStatus))")
                if outcome.restoreErrorDescription != nil {
                    print("⚠️  Clipboard restoration failed. Do not retry the paste; " +
                        "the previous clipboard contents may be unavailable.")
                }
                if let restoreErrorDescription = outcome.restoreErrorDescription {
                    print("♻️  Restore error: \(restoreErrorDescription)")
                } else if outcome.cleanupStatus == .restored {
                    if outcome.previousClipboardPresent {
                        print("♻️  Restored: \(outcome.restoreResult?.utiIdentifier ?? "unknown")")
                    } else {
                        print("🧹 Restored: cleared (prior clipboard empty)")
                    }
                }
                if let targetPID = outcome.targetPID {
                    print("🎯 Mode: background to PID \(targetPID)")
                }
                if let targetWindowID = outcome.targetWindowID {
                    print("🪟 Window: \(targetWindowID)")
                }
            }
        } catch let error as ClipboardPasteOutcomeError {
            self.handleError(
                error,
                customCode: .INTERACTION_FAILED,
                clipboardCleanupStatus: clipboardMutation.cleanupStatus?.rawValue
            )
            throw ExitCode.failure
        } catch {
            self.handleError(error, clipboardCleanupStatus: clipboardMutation.cleanupStatus?.rawValue)
            throw ExitCode.failure
        }
    }

    private func requireClipboardPasteRoute(for target: UIAutomationTarget) throws {
        if target.exactWindow != nil {
            _ = try ExactWindowKeyboardRuntime.requirePreparedClipboardGuardedPasteProvider(
                automation: self.services.automation,
                operation: "Exact-window paste"
            )
        } else if target.processIdentifier != nil {
            guard let automation = self.services.automation as? any TargetedHotkeyServiceProtocol,
                  automation.supportsTargetedHotkeys,
                  automation.supportsProcessGenerationPinnedHotkeys
            else {
                throw ValidationError("This automation host does not support background paste delivery.")
            }
        }
    }

    private func performClipboardPasteTransaction(
        request: ClipboardWriteRequest,
        target: UIAutomationTarget,
        actionSequence: CommandActionSequenceAccumulator?,
        actionRoute: DesktopActionOutcome.Route,
        clipboardMutation: PasteClipboardMutation
    ) async throws -> ClipboardPasteTransactionOutcome {
        try self.requireClipboardPasteRoute(for: target)
        try Task.checkCancellation()
        let transaction: any ClipboardTemporaryWriteTransaction
        do {
            transaction = try self.temporaryClipboardProvider().prepareTemporaryWrite()
        } catch let failure as DesktopActionFailure {
            throw failure
        } catch {
            throw self.preDispatchActionError(for: error)
        }
        try Task.checkCancellation()

        let claimProvider: (any ClipboardTemporaryWriteClaimProviding)?
        if target.exactWindow != nil {
            guard let provider = transaction as? any ClipboardTemporaryWriteClaimProviding else {
                throw DesktopActionFailure.preDispatchRefusal(
                    reason: .runtimeIncompatible,
                    message: "This clipboard transaction cannot retain a General pasteboard write claim."
                )
            }
            claimProvider = provider
        } else {
            claimProvider = nil
        }
        var restorePending = false
        func restoreBeforeDispatchFailure(_ primaryError: any Error) throws -> Never {
            var cleanupErrorDescription: String?
            do {
                clipboardMutation.cleanupStatus = try transaction.cleanup().status
            } catch {
                cleanupErrorDescription = error.localizedDescription
            }
            restorePending = false
            throw ClipboardTemporaryWriteFailure.make(
                primaryError,
                didMutate: transaction.didMutate,
                cleanupStatus: clipboardMutation.cleanupStatus,
                cleanupErrorDescription: cleanupErrorDescription,
                reportedFailure: actionErrorEnvelopeMetadata(for: primaryError, isActionCommand: true).failure,
                standardErrorCode: StandardErrorCode(rawValue:
                    ((primaryError as? any ResultEnvelopeError)?.envelopeCode ?? self.mapErrorToCode(primaryError))
                        .rawValue)
            )
        }
        defer {
            if restorePending {
                do {
                    clipboardMutation.cleanupStatus = try transaction.cleanup().status
                } catch {
                    self.logger.error(
                        "Failed to restore clipboard after paste error: \(error.localizedDescription)"
                    )
                }
            }
        }

        restorePending = true
        let setResult: ClipboardReadResult
        let clipboardClaim: GeneralPasteboardWriteClaim?
        do {
            if let claimProvider {
                let write = try claimProvider.writeWithClaim(request)
                setResult = write.result
                clipboardClaim = write.claim
            } else {
                setResult = try transaction.write(request)
                clipboardClaim = nil
            }
            clipboardMutation.wasAttempted = transaction.didMutate
            try Task.checkCancellation()
        } catch {
            clipboardMutation.wasAttempted = transaction.didMutate
            try restoreBeforeDispatchFailure(error)
        }

        let dispatchFailure: DesktopActionFailure?
        let dispatchErrorDescription: String?
        do {
            try await self.dispatchPasteHotkey(
                target: target,
                recordingIn: actionSequence,
                route: actionRoute,
                clipboardClaim: clipboardClaim
            )
            dispatchFailure = nil
            dispatchErrorDescription = nil
        } catch let failure as DesktopActionFailure {
            dispatchFailure = failure
            dispatchErrorDescription = nil
        } catch {
            dispatchFailure = nil
            dispatchErrorDescription = error.localizedDescription
        }

        let restoreResult: ClipboardReadResult?
        let restoreErrorDescription: String?
        do {
            await ClipboardPasteTransactionGate.waitForPasteConsumption(milliseconds: self.resolvedRestoreDelayMs)
            let cleanup = try transaction.cleanup()
            clipboardMutation.cleanupStatus = cleanup.status
            if case let .restored(value) = cleanup {
                restoreResult = value
            } else {
                restoreResult = nil
            }
            restoreErrorDescription = nil
        } catch {
            restoreResult = nil
            restoreErrorDescription = error.localizedDescription
            self.logger.error("Failed to restore clipboard: \(error.localizedDescription)")
        }
        restorePending = false

        if let dispatchFailure {
            if let clipboardFailure = ClipboardTemporaryWriteFailure.refusedInput(
                dispatchFailure,
                didMutate: transaction.didMutate,
                cleanupStatus: clipboardMutation.cleanupStatus,
                cleanupErrorDescription: restoreErrorDescription
            ) {
                throw clipboardFailure
            }
            guard let restoreErrorDescription else { throw dispatchFailure }
            let error = ClipboardPasteOutcomeError(
                kind: .indeterminate,
                causeDescription: "\(dispatchFailure.localizedDescription); clipboard restoration also failed: " +
                    restoreErrorDescription,
                clipboardRestoreAttempted: true,
                clipboardRestoreErrorDescription: restoreErrorDescription,
                targetProcessIdentifier: target.processIdentifier,
                clipboardCleanupStatus: clipboardMutation.cleanupStatus
            )
            throw self.postDispatchPasteFailure(error, target: target, route: actionRoute)
        }
        if dispatchErrorDescription != nil || Task.isCancelled {
            let error = ClipboardPasteOutcomeError(
                kind: .indeterminate,
                causeDescription: dispatchErrorDescription ?? "The caller cancelled after Cmd+V dispatch began.",
                clipboardRestoreAttempted: true,
                clipboardRestoreErrorDescription: restoreErrorDescription,
                targetProcessIdentifier: target.processIdentifier,
                clipboardCleanupStatus: clipboardMutation.cleanupStatus
            )
            if dispatchErrorDescription != nil || actionSequence?.mutationDisposition.mutationDispatched != true {
                throw self.postDispatchPasteFailure(error, target: target, route: actionRoute)
            }
            throw error
        }
        if target.processIdentifier != nil {
            let error = ClipboardPasteOutcomeError(
                kind: .unverified,
                causeDescription: "The targeted event API does not acknowledge receiver consumption.",
                clipboardRestoreAttempted: true,
                clipboardRestoreErrorDescription: restoreErrorDescription,
                targetProcessIdentifier: target.processIdentifier,
                clipboardCleanupStatus: clipboardMutation.cleanupStatus
            )
            throw self.postDispatchPasteFailure(error, target: target, route: actionRoute)
        }

        return ClipboardPasteTransactionOutcome(
            setResult: setResult,
            previousClipboardPresent: transaction.priorClipboardPresent,
            restoreResult: restoreResult,
            restoreErrorDescription: restoreErrorDescription,
            cleanupStatus: clipboardMutation.cleanupStatus,
            targetPID: target.processIdentifier,
            targetWindowID: target.exactWindow?.identity.windowID
        )
    }

    private func pasteTextInBackground(
        _ text: String,
        request: ClipboardWriteRequest,
        target: UIAutomationTarget
    ) async throws {
        let setResult = try Self.readResult(for: request)
        let actionResult = try await self.withInteractionMutationInvalidation {
            try await AutomationServiceBridge.typeActions(
                automation: self.services.automation,
                request: TypeActionsRequest(
                    actions: [.text(text)],
                    cadence: .fixed(milliseconds: 0),
                    snapshotId: nil
                ),
                target: target
            )
        }
        let resultTargetIdentity = try Self.validateBackgroundTextResult(
            actionResult,
            authorizedTarget: target
        )
        let resultTarget = resultTargetIdentity.target

        let result = PasteResult(
            pastedUti: setResult.utiIdentifier,
            pastedSize: setResult.data.count,
            pastedTextPreview: setResult.textPreview,
            previousClipboardPresent: false,
            restoredUti: nil,
            restoredSize: nil,
            restoreSucceeded: true,
            restoreError: nil,
            restoreDelayMs: 0,
            deliveryMode: KeyboardDeliveryMode.background.rawValue,
            targetPID: resultTarget.processIdentifier.map(Int.init),
            targetWindowID: resultTarget.exactWindow?.identity.windowID
        )

        self.output(
            result,
            outcome: actionResult.outcome,
            targetIdentity: resultTargetIdentity
        ) {
            print("✅ Pasted text")
            print("📋 Pasted: \(setResult.utiIdentifier) (\(setResult.data.count) bytes)")
            if let processIdentifier = resultTarget.processIdentifier {
                print("🎯 Mode: background to PID \(processIdentifier)")
            }
            if let windowID = resultTarget.exactWindow?.identity.windowID {
                print("🪟 Window: \(windowID)")
            }
        }
    }

    private func makeWriteRequest() throws -> ClipboardWriteRequest {
        if let text = self.resolvedText {
            return try ClipboardPayloadBuilder.textRequest(
                text: text,
                alsoText: nil,
                allowLarge: self.allowLarge
            )
        }

        if let path = self.filePath {
            let url = ClipboardPathResolver.fileURL(from: path)
            let forced = self.uti.flatMap(UTType.init(_:))
            return try ClipboardPayloadBuilder.dataRequest(
                fileURL: url,
                uti: forced,
                alsoText: self.alsoText,
                allowLarge: self.allowLarge
            )
        }

        if let b64 = self.dataBase64, let utiId = self.uti {
            guard let data = Data(base64Encoded: b64) else {
                throw ValidationError("data-base64 is not valid base64")
            }
            return ClipboardPayloadBuilder.dataRequest(
                data: data,
                utiIdentifier: utiId,
                alsoText: self.alsoText,
                allowLarge: self.allowLarge
            )
        }

        throw ValidationError("Provide text, --file-path, or --data-base64 with --uti")
    }

    private func pasteCurrentClipboard(expectedPIDIdentity: UInt64?) async throws {
        let actionSequence = CommandActionSequenceAccumulator()
        let actionRoute = commandActionRoute(for: self.services)
        let outcome = try await self.preservingPasteSequence(actionSequence, route: actionRoute) {
            let outcome = try await self.transactionGate.withExclusiveTransaction {
                try await self.withInteractionMutationInvalidation(actionSequence: actionSequence) {
                    let deliveryTarget = try await self.preDispatchBackgroundTarget(
                        expectedPIDIdentity: expectedPIDIdentity
                    )
                    if deliveryTarget == nil {
                        try await self.ensureForegroundFocus(
                            recordingIn: actionSequence,
                            route: actionRoute
                        )
                    }
                    let currentClipboard = try self.services.clipboard.get(prefer: nil)
                    try Task.checkCancellation()
                    let dispatchFailure: DesktopActionFailure?
                    let dispatchErrorDescription: String?
                    do {
                        try await self.dispatchPasteHotkey(
                            target: deliveryTarget ?? .foreground,
                            recordingIn: deliveryTarget == nil ? actionSequence : nil,
                            route: actionRoute
                        )
                        dispatchFailure = nil
                        dispatchErrorDescription = nil
                    } catch let failure as DesktopActionFailure {
                        dispatchFailure = failure
                        dispatchErrorDescription = nil
                    } catch {
                        dispatchFailure = nil
                        dispatchErrorDescription = error.localizedDescription
                    }
                    await ClipboardPasteTransactionGate.waitForPasteConsumption(
                        milliseconds: self.resolvedRestoreDelayMs
                    )
                    if let dispatchFailure {
                        throw dispatchFailure
                    }
                    if dispatchErrorDescription != nil || Task.isCancelled {
                        let error = ClipboardPasteOutcomeError(
                            kind: .indeterminate,
                            causeDescription: dispatchErrorDescription ??
                                "The caller cancelled after Cmd+V dispatch began.",
                            clipboardRestoreAttempted: false,
                            targetProcessIdentifier: deliveryTarget?.processIdentifier
                        )
                        if dispatchErrorDescription != nil ||
                            !actionSequence.mutationDisposition.mutationDispatched {
                            throw self.postDispatchPasteFailure(
                                error,
                                target: deliveryTarget ?? .foreground,
                                route: actionRoute
                            )
                        }
                        throw error
                    }
                    if let deliveryTarget {
                        let error = ClipboardPasteOutcomeError(
                            kind: .unverified,
                            causeDescription: "The targeted event API does not acknowledge receiver consumption.",
                            clipboardRestoreAttempted: false,
                            targetProcessIdentifier: deliveryTarget.processIdentifier
                        )
                        throw self.postDispatchPasteFailure(
                            error,
                            target: deliveryTarget,
                            route: actionRoute
                        )
                    }
                    return CurrentClipboardPasteOutcome(
                        clipboard: currentClipboard,
                        targetPID: deliveryTarget?.processIdentifier,
                        targetWindowID: deliveryTarget?.exactWindow?.identity.windowID
                    )
                }
            }
            if Task.isCancelled {
                throw ClipboardPasteOutcomeError(
                    kind: .indeterminate,
                    causeDescription: "The caller cancelled after Cmd+V dispatch completed.",
                    clipboardRestoreAttempted: false
                )
            }
            return outcome
        }

        let result = PasteResult(
            pastedUti: outcome.clipboard?.utiIdentifier ?? "current-clipboard",
            pastedSize: outcome.clipboard?.data.count ?? 0,
            // Never echo ambient clipboard content into structured output: the
            // user did not supply it to this command, and JSON lands in agent/CI
            // logs. Explicit-payload pastes still report the preview the caller
            // provided themselves.
            pastedTextPreview: nil,
            previousClipboardPresent: outcome.clipboard != nil,
            restoredUti: nil,
            restoredSize: nil,
            restoreSucceeded: true,
            restoreError: nil,
            restoreDelayMs: self.resolvedRestoreDelayMs,
            deliveryMode: outcome.targetPID == nil ? KeyboardDeliveryMode.foreground.rawValue :
                KeyboardDeliveryMode.background.rawValue,
            targetPID: outcome.targetPID.map(Int.init),
            targetWindowID: outcome.targetWindowID
        )
        let actionResult = actionSequence.result(payload: result)

        self.output(
            actionResult.payload,
            effect: .unverifiable,
            outcome: actionResult.outcome,
            targetIdentity: actionResult.targetIdentity
        ) {
            print(ActionOutcomeHumanRenderer.statusLine(for: actionResult.outcome, operation: "Paste"))
            if let targetPID = outcome.targetPID {
                print("🎯 Mode: background to PID \(targetPID)")
            } else {
                print("🎯 Mode: foreground")
            }
            if let targetWindowID = outcome.targetWindowID {
                print("🪟 Window: \(targetWindowID)")
            }
        }
    }

    private func dispatchPasteHotkey(
        target: UIAutomationTarget,
        recordingIn actionSequence: CommandActionSequenceAccumulator?,
        route: DesktopActionOutcome.Route,
        clipboardClaim: GeneralPasteboardWriteClaim? = nil
    ) async throws {
        let result = try await AutomationServiceBridge.hotkey(
            automation: self.services.automation,
            keys: "cmd,v",
            holdDuration: 50,
            target: target,
            clipboardClaim: clipboardClaim
        )
        if result.outcome != nil {
            _ = try UIAutomationActionResultSemantics.requireAcceptedOutcome(
                result.outcome,
                policy: .confirmed,
                operation: "Paste hotkey",
                targetReceipt: target.processIdentifier == nil ? nil : result.actionTargetReceipt,
                rejectedOutcomeMessage: "Paste hotkey did not return a confirmed outcome."
            )
        }
        if let actionSequence {
            try actionSequence.recordExactTargetLeaf(
                outcome: result.outcome,
                targetIdentity: nil,
                operation: "Paste hotkey",
                receiptlessStep: .dispatched(
                    route: route,
                    delivery: .init(mechanism: .globalEvents, mode: .foreground),
                    unitCount: .one
                )
            )
        }
    }

    private func preservingPasteSequence<T: Sendable>(
        _ actionSequence: CommandActionSequenceAccumulator,
        route: DesktopActionOutcome.Route,
        operation: @MainActor () async throws -> T
    ) async throws -> T {
        do {
            return try await operation()
        } catch {
            throw self.preservedPasteFailure(error, sequence: actionSequence, route: route)
        }
    }

    private func preservedPasteFailure(
        _ error: any Error,
        sequence: CommandActionSequenceAccumulator,
        route: DesktopActionOutcome.Route
    ) -> any Error {
        sequence.preservingFailure(
            error,
            fallbackRoute: route,
            message: error.localizedDescription,
            hint: "Observe the target and clipboard before deciding whether to retry the paste."
        )
    }

    private func postDispatchPasteFailure(
        _ error: ClipboardPasteOutcomeError,
        target: UIAutomationTarget,
        route: DesktopActionOutcome.Route
    ) -> DesktopActionFailure {
        let delivery = Self.pasteDelivery(for: target)
        let failure: DesktopActionFailure = switch error.kind {
        case .unverified:
            .dispatchedUnverified(
                route: route,
                delivery: delivery,
                evidence: .deliveryAccepted,
                unitCount: .one,
                message: error.localizedDescription,
                hint: "Observe the exact target before deciding how to continue.",
                causeDescription: error.causeDescription
            )
        case .indeterminate:
            .indeterminate(
                route: route,
                delivery: delivery,
                evidence: .completionUnknown,
                unitCount: .one,
                message: error.localizedDescription,
                hint: "Observe the exact target before deciding how to continue.",
                causeDescription: error.causeDescription
            )
        }
        return failure.attributed(to: try? UIAutomationActionResultSemantics.actionTargetReceipt(for: target))
    }

    private func ensureForegroundFocus(
        recordingIn actionSequence: CommandActionSequenceAccumulator,
        route _: DesktopActionOutcome.Route
    ) async throws {
        guard let focusResult = try await ensureConfirmedForegroundFocus(
            snapshotId: nil,
            target: self.target,
            options: self.focusOptions,
            services: self.services,
            operation: "Paste setup focus"
        ) else { return }
        try actionSequence.record(focusResult, operation: "Paste setup focus")
    }

    private static func outputOutcome(
        _ actionOutcome: DesktopActionOutcome?,
        mutationDisposition: DesktopActionMutationDisposition,
        restoreErrorDescription: String?,
        fallbackRoute: DesktopActionOutcome.Route
    ) -> DesktopActionOutcome? {
        guard restoreErrorDescription != nil else { return actionOutcome }
        guard mutationDisposition.mutationDispatched else { return actionOutcome }
        let route = actionOutcome?.route ?? fallbackRoute
        switch mutationDisposition {
        case .none:
            return actionOutcome
        case .definite:
            if let delivery = actionOutcome?.delivery {
                return .partial(
                    route: route,
                    delivery: delivery,
                    unitCount: mutationDisposition.unitCount
                )
            }
            return .indeterminate(
                route: route,
                evidence: .completionUnknown,
                unitCount: mutationDisposition.unitCount
            )
        case .possible:
            return .indeterminate(
                route: route,
                delivery: actionOutcome?.delivery,
                evidence: .completionUnknown,
                unitCount: mutationDisposition.unitCount
            )
        }
    }

    private static func readResult(for request: ClipboardWriteRequest) throws -> ClipboardReadResult {
        guard let primary = request.representations.first else {
            throw ClipboardServiceError.writeFailed("No representations provided.")
        }

        let textPreview: String? = if let text = request.alsoText {
            Self.makePreview(text)
        } else if primary.utiIdentifier == UTType.plainText.identifier ||
            primary.utiIdentifier == UTType.utf8PlainText.identifier,
            let string = String(data: primary.data, encoding: .utf8) {
            Self.makePreview(string)
        } else {
            nil
        }

        return ClipboardReadResult(
            utiIdentifier: primary.utiIdentifier,
            data: primary.data,
            textPreview: textPreview
        )
    }

    private static func backgroundPlainText(
        preferredText: String?,
        request: ClipboardWriteRequest
    ) -> String? {
        if let preferredText {
            return preferredText
        }
        guard let primary = request.representations.first,
              primary.utiIdentifier == UTType.plainText.identifier ||
              primary.utiIdentifier == UTType.utf8PlainText.identifier
        else {
            return nil
        }
        return String(data: primary.data, encoding: .utf8)
    }

    private static func makePreview(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let max = 80
        guard trimmed.count > max else { return trimmed }
        let head = trimmed.prefix(max)
        return "\(head)..."
    }

    private func explicitPIDIdentity() throws -> UInt64? {
        guard let pid = self.target.pid else { return nil }
        guard let identity = ClipboardPasteTransactionGate.processStartIdentity(pid_t(pid)) else {
            throw self.preDispatchActionError(
                for: ValidationError("Could not verify process identity for --pid \(pid)."),
                reason: .targetUnavailable
            )
        }
        return identity
    }

    private func verifiedBackgroundTarget(
        expectedPIDIdentity: UInt64? = nil,
        requiresClipboardClaim: Bool = false
    ) async throws -> UIAutomationTarget? {
        if self.focusOptions.foreground {
            try self.validateExplicitPIDIdentity(expectedPIDIdentity)
            return nil
        }

        let plannedTarget = try await KeyboardDeliverySupport.requireBackgroundKeyboardTarget(
            target: self.target,
            snapshotId: nil,
            services: self.services
        )
        guard let processIdentifier = plannedTarget.processIdentifier else {
            throw ValidationError("Background paste requires a resolved target process.")
        }
        if self.target.pid != nil {
            guard let expectedPIDIdentity,
                  ClipboardPasteTransactionGate.processStartIdentity(processIdentifier) == expectedPIDIdentity
            else {
                throw ValidationError("Target process PID \(processIdentifier) changed identity while waiting.")
            }
        }
        if plannedTarget.exactWindow != nil {
            do {
                if requiresClipboardClaim {
                    _ = try ExactWindowKeyboardRuntime.requirePreparedClipboardGuardedPasteProvider(
                        automation: self.services.automation,
                        operation: "Exact-window paste"
                    )
                } else {
                    _ = try ExactWindowKeyboardRuntime.requireOutcomeProvider(
                        automation: self.services.automation,
                        operation: "Exact-window paste"
                    )
                }
            } catch {
                throw PreDispatchActionError(
                    message: error.localizedDescription,
                    code: .INTERACTION_FAILED,
                    hint: "Check the selected runtime's capabilities. For Bridge, inspect the same socket with " +
                        "`peekaboo bridge status --bridge-socket <path>`; custom-socket trust policy can cap " +
                        "negotiation at protocol 1.28 even on a current host.",
                    reason: .runtimeIncompatible
                )
            }
            guard self.services.automation is any TargetedFocusedElementServiceProtocol else {
                throw PreDispatchActionError(
                    message: "This automation host does not support focused exact-window background paste.",
                    code: .INTERACTION_FAILED,
                    hint: "Update the Peekaboo host and retry with a fresh exact-window target.",
                    reason: .runtimeIncompatible
                )
            }
            return try await plannedTarget.pinningCurrentFocusedElement(using: self.services.automation)
        }
        return plannedTarget
    }

    private func preDispatchBackgroundTarget(
        expectedPIDIdentity: UInt64? = nil,
        requiresClipboardClaim: Bool = false
    ) async throws -> UIAutomationTarget? {
        do {
            return try await self.verifiedBackgroundTarget(
                expectedPIDIdentity: expectedPIDIdentity,
                requiresClipboardClaim: requiresClipboardClaim
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw self.preDispatchActionError(for: error, reason: .targetUnavailable)
        }
    }

    private func validateExplicitPIDIdentity(_ expectedPIDIdentity: UInt64?) throws {
        guard let pid = self.target.pid else { return }
        guard let expectedPIDIdentity,
              ClipboardPasteTransactionGate.processStartIdentity(pid_t(pid)) == expectedPIDIdentity
        else {
            throw ValidationError("Target process PID \(pid) changed identity while waiting.")
        }
    }
}

extension PasteCommand {
    private func temporaryClipboardProvider() throws -> any ClipboardTemporaryWriteProviding {
        guard let provider = self.services.clipboard as? any ClipboardTemporaryWriteProviding else {
            throw DesktopActionFailure.preDispatchRefusal(
                reason: .runtimeIncompatible,
                message: "This clipboard provider does not support ownership-aware temporary writes."
            )
        }
        return provider
    }

    /// A temporary paste writes this process's own clipboard. Behind a Bridge, whose host admits only its own
    /// requests, nothing else checks the desktop lock before that write, so take the caller's barrier from before it
    /// until restoration. A local runtime already holds one for the whole command.
    private func withClipboardWriteAdmission<T: Sendable>(
        _ clipboardMutation: PasteClipboardMutation?,
        _ operation: @MainActor () async throws -> T
    ) async throws -> T {
        guard let clipboardMutation, self.resolvedRuntime.selectedRemoteSocketPath != nil else {
            return try await operation()
        }
        let tracker = self.resolvedRuntime.interactionMutationTracker
        let barrier = UUID()
        do {
            try await tracker.beginConcurrentDurableMutation(id: barrier)
        } catch let error as CancellationError {
            throw error
        } catch let error as DesktopLockError {
            throw error.preDispatchRefusal(route: .local)
        } catch {
            throw self.preDispatchActionError(for: error, reason: .targetUnavailable)
        }
        defer {
            do {
                if clipboardMutation.wasAttempted {
                    _ = try tracker.completeConcurrentDurableMutation(id: barrier, through: Date())
                } else {
                    try tracker.cancelConcurrentDurableMutation(id: barrier)
                }
            } catch {
                self.logger.error("Failed to end the clipboard write barrier: \(error.localizedDescription)")
            }
        }
        return try await operation()
    }

    private func withInteractionMutationInvalidation<T: Sendable>(
        actionSequence: CommandActionSequenceAccumulator? = nil,
        clipboardMutation: PasteClipboardMutation? = nil,
        _ operation: @MainActor () async throws -> T
    ) async throws -> T {
        let tracker = self.resolvedRuntime.interactionMutationTracker
        let hadPriorMark = tracker.mutationStartedAt != nil
        let boundary = self.resolvedRuntime.beginInteractionMutation()
        let sequence = tracker.mutationSequence
        do {
            let result = try await self.withClipboardWriteAdmission(clipboardMutation, operation)
            await InteractionObservationInvalidator.invalidateAfterMutation(
                targets: self.resolvedRuntime.interactionMutationTargets,
                logger: self.logger,
                reason: "paste"
            )
            return result
        } catch {
            let metadata = actionErrorEnvelopeMetadata(for: error, isActionCommand: true)
            if clipboardMutation?.wasAttempted != true,
               actionSequence?.mutationDisposition.mutationDispatched != true,
               let outcome = metadata.outcome,
               outcome.state == .refused,
               outcome.dispatchState == .none,
               outcome.retrySafety == .safe,
               metadata.retrySafe == true,
               metadata.mutationDispatched == false {
                // Refusal proves no new effects, not ownership of another operation's pending mark.
                if !hadPriorMark,
                   sequence < UInt64.max,
                   tracker.mutationSequence == sequence,
                   tracker.mutationStartedAt == boundary,
                   !tracker.hasFailedInvalidationAttempt,
                   tracker.preservedSnapshotID == nil,
                   tracker.preservedAt == nil {
                    tracker.cancelUncommittedMutation(sequence: sequence)
                }
                throw error
            }
            await InteractionObservationInvalidator.invalidateAfterMutation(
                targets: self.resolvedRuntime.interactionMutationTargets,
                logger: self.logger,
                reason: "paste"
            )
            throw error
        }
    }
}

@MainActor
private final class PasteClipboardMutation {
    var wasAttempted = false
    var cleanupStatus: ClipboardTemporaryCleanupStatus?
}

private struct ClipboardPasteTransactionOutcome: Sendable {
    let setResult: ClipboardReadResult
    let previousClipboardPresent: Bool
    let restoreResult: ClipboardReadResult?
    let restoreErrorDescription: String?
    let cleanupStatus: ClipboardTemporaryCleanupStatus?
    let targetPID: pid_t?
    let targetWindowID: Int?
}

private struct CurrentClipboardPasteOutcome: Sendable {
    let clipboard: ClipboardReadResult?
    let targetPID: pid_t?
    let targetWindowID: Int?
}

struct PasteResult: Codable {
    let pastedUti: String
    let pastedSize: Int
    let pastedTextPreview: String?
    let previousClipboardPresent: Bool
    let restoredUti: String?
    let restoredSize: Int?
    let restoreSucceeded: Bool
    let restoreError: String?
    let restoreDelayMs: Int
    let deliveryMode: String
    let targetPID: Int?
    let targetWindowID: Int?
    var clipboardCleanupStatus: String?
}

@MainActor
extension PasteCommand: ParsableCommand {
    mutating func validate() throws {
        try self.target.validate()
        try KeyboardDeliverySupport.validateForegroundFlags(
            foreground: self.focusOptions.foreground,
            focusOptions: self.focusOptions
        )
        guard (0...ClipboardPasteTransactionGate.maximumRestoreDelayMilliseconds)
            .contains(self.resolvedRestoreDelayMs)
        else {
            throw ValidationError("--restore-delay must be between 0 and 10000ms")
        }
    }

    nonisolated(unsafe) static var commandDescription: CommandDescription {
        MainActorCommandDescription.describe {
            CommandDescription(
                commandName: "paste",
                abstract: "Paste current clipboard or set clipboard, paste, and restore",
                discussion: """
                    With no payload, paste sends Cmd+V using the current clipboard contents.
                    Background paste requires an exact window selector, or an app/PID with at most
                    one eligible window. Add --foreground for intentional foreground/global paste.

                    This command reduces drift in automation flows by collapsing:
                      1) clipboard set
                      2) paste delivery
                      3) clipboard restore
                    into one operation when you provide text, a file, an image, or base64 data.
                    Cleanup restores the prior clipboard only while the temporary contents are still
                    owned by this operation; a newer copy from you or another app is preserved.
                    Background text delivery is used by default when a target process is known;
                    binary/current-clipboard payloads use targeted Cmd+V. Because macOS does not
                    acknowledge receiver consumption, those background calls return a may-have-pasted,
                    do-not-retry error after cleanup. Add --foreground for focused/global paste.

                    EXAMPLES:
                      peekaboo paste --foreground
                      peekaboo paste \"Hello\" --app TextEdit
                      peekaboo paste \"Hello\" --app TextEdit --foreground
                      peekaboo paste --text \"Hello\" --app TextEdit --window-title \"Untitled\"
                      peekaboo paste --data-base64 \"$BASE64\" --uti public.rtf --also-text \"fallback\" --app TextEdit
                      peekaboo paste --file-path /tmp/snippet.png --app Notes
                """,
                // Bare `peekaboo paste` pastes the current clipboard; routing it to help
                // would make the documented default invocation a no-op.
                showHelpOnEmptyInvocation: false
            )
        }
    }
}

extension PasteCommand: AsyncRuntimeCommand {}
