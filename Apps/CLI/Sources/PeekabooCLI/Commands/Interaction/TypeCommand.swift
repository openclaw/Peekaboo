import Commander
import Foundation
import PeekabooCore
import PeekabooFoundation

/// Types text into focused elements or sends keyboard input using the UIAutomationService.
@available(macOS 14.0, *)
@MainActor
struct TypeCommand: ActionOutputFormattable, ErrorHandlingCommand, OutputFormattable, RuntimeBackedCommand {
    static let clearHelp =
        "Clear before typing (AXValue for eligible native background fields; Cmd+A/Delete for keyboard routes)"

    @Argument(help: "Text to type")
    var text: String?

    @Option(name: .customLong("text"), help: "Text to type (alternative to positional argument)")
    var textOption: String?

    @Option(help: "Snapshot ID (or explicit 'latest'); no snapshot is inferred when omitted")
    var snapshot: String?

    @Option(help: "Exact-window focus point in x,y form; requires a fresh screenshot snapshot")
    var at: String?

    @Option(
        name: .customLong("coordinate-space"),
        help: "Coordinate basis for --at: global_display_points, image_pixels, or normalized"
    )
    var coordinateSpaceOption: String?

    @Option(help: "Delay between keystrokes (bare values are milliseconds)")
    var delay: CLIDuration = .milliseconds(0)

    @Option(name: .customLong("wpm"), help: "Approximate human typing speed (words per minute)")
    var wordsPerMinute: Int?

    @Option(name: .customLong("profile"), help: "Typing profile: linear (default) or human")
    var profileOption: String?

    @Flag(help: TypeCommand.clearHelp)
    var clear = false

    @Flag(help: "Accept dispatched but unverified typing as success; observe before retrying")
    var acceptDispatched = false

    @OptionGroup var target: InteractionTargetOptions

    @OptionGroup var focusOptions: FocusCommandOptions
    @RuntimeStorage var runtime: CommandRuntime?
    var runtimeOptions = CommandRuntimeOptions()

    private var resolvedText: String? {
        if let primary = text, !primary.isEmpty {
            return primary
        }
        return self.textOption
    }

    private static let defaultHumanWPM = 140

    private var resolvedProfile: TypingProfile {
        if let profileOption,
           let selection = TypingProfile(rawValue: profileOption.lowercased()) {
            return selection
        }
        return self.wordsPerMinute == nil ? .linear : .human
    }

    private var resolvedWordsPerMinute: Int {
        self.wordsPerMinute ?? Self.defaultHumanWPM
    }

    private var typingCadence: TypingCadence {
        switch self.resolvedProfile {
        case .human:
            .human(wordsPerMinute: self.resolvedWordsPerMinute)
        case .linear:
            .fixed(milliseconds: self.delay.roundedMilliseconds)
        }
    }

    @MainActor
    mutating func run(using runtime: CommandRuntime) async throws {
        self.prepare(using: runtime)
        try self.validate()
        let startTime = Date()
        do {
            let actions = try self.buildActions()
            if self.at != nil {
                try await self.runPixelFocusType(actions: actions, startTime: startTime)
                return
            }
            let observation = await self.resolveObservationContext()
            do {
                try await observation.validateIfExplicit(using: self.services.snapshots)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                throw self.preDispatchActionError(for: error)
            }
            let backgroundTarget: UIAutomationTarget?
            do {
                backgroundTarget = try await self.backgroundKeyboardTarget(snapshotId: observation.snapshotId)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                throw self.preDispatchActionError(for: error, reason: .targetUnavailable)
            }
            var deliveryTarget: UIAutomationTarget
            do {
                deliveryTarget = try await self.pinningCurrentFocusedElement(on: backgroundTarget) ?? .foreground
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if let fallback = Self.processKeyboardFallback(for: backgroundTarget, after: error) {
                    // Chromium/Electron windows that do not hold the application keyboard focus
                    // report no accessibility focused element, yet per-PID key events still reach
                    // their own web focus. Accept the dispatched delivery in background-only mode.
                    deliveryTarget = fallback
                    self.acceptDispatched = true
                } else {
                    throw self.preDispatchActionError(for: error, reason: .targetUnavailable)
                }
            }
            let result = try await SnapshotMutationCoordinator.perform(
                snapshotId: observation.snapshotId,
                snapshots: self.services.snapshots,
                operation: {
                    try await self.performPreparedType(
                        actions: actions,
                        observation: observation,
                        target: deliveryTarget
                    )
                },
                outcome: { $0.outcome }
            )
            self.renderResult(
                result,
                actions: actions,
                startTime: startTime,
                target: deliveryTarget
            )
        } catch {
            if let failure = error as? DesktopActionFailure {
                await self.invalidateAfterFailedMutation(failure)
            }
            self.handleError(error)
            throw ExitCode.failure
        }
    }

    private func performPreparedType(
        actions: [TypeAction],
        observation: InteractionObservationContext,
        target deliveryTarget: UIAutomationTarget
    ) async throws -> TypeCommandRenderInput {
        self.resolvedRuntime.beginInteractionMutation()
        let actionSequence = CommandActionSequenceAccumulator()
        let actionRoute = commandActionRoute(for: self.services)
        if deliveryTarget.processIdentifier == nil {
            let focusSnapshotID = observation.focusSnapshotId(for: self.target)
            if let focusResult = try await ensureConfirmedForegroundFocus(
                snapshotId: focusSnapshotID,
                target: self.target,
                options: self.focusOptions,
                services: self.services,
                operation: "Typing setup focus"
            ) {
                try actionSequence.record(focusResult, operation: "Typing setup focus")
            }
        }
        let actionResult: UIAutomationActionResult<TypeResult>
        do {
            actionResult = try await self.executeTypeActions(
                actions: actions,
                snapshotId: observation.snapshotId,
                target: deliveryTarget
            )
            try self.requireAcceptedTyping(
                actionResult,
                deliveryMode: Self.delivery(for: deliveryTarget).mode,
                operation: "Typing"
            )
            let receiptlessStep = DesktopActionSequenceAccumulator.Step.dispatched(
                route: actionRoute,
                delivery: Self.delivery(for: deliveryTarget),
                unitCount: .one
            )
            if deliveryTarget.processIdentifier == nil {
                try actionSequence.recordExactTargetLeaf(
                    outcome: actionResult.outcome,
                    targetIdentity: actionResult.targetIdentity,
                    operation: "Typing",
                    receiptlessStep: receiptlessStep
                )
            } else {
                try actionSequence.record(
                    actionResult,
                    operation: "Typing",
                    receiptlessStep: receiptlessStep
                )
            }
        } catch let failure as DesktopActionFailure {
            throw actionSequence.preservingFailure(
                failure,
                fallbackRoute: actionRoute,
                message: "Typing failed after foreground setup may have changed focus.",
                hint: "Observe the target before deciding whether to retry typing."
            )
        } catch let error as InputDeliveryIndeterminateError {
            throw actionSequence.preservingFailure(
                error.desktopActionFailure(delivery: Self.delivery(for: deliveryTarget), route: actionRoute),
                fallbackRoute: actionRoute,
                message: "Typing outcome is indeterminate.",
                hint: "Observe the target before deciding whether to retry typing."
            )
        } catch {
            throw actionSequence.preservingFailure(
                error,
                fallbackRoute: actionRoute,
                message: "Typing failed after foreground setup may have changed focus.",
                hint: "Observe the target before deciding whether to retry typing."
            )
        }
        await InteractionObservationInvalidator.invalidateAfterMutation(
            targets: self.resolvedRuntime.interactionMutationTargets,
            logger: self.logger,
            reason: "type"
        )
        let compositeResult = actionSequence.result(payload: actionResult.payload)
        return TypeCommandRenderInput(
            typeResult: compositeResult.payload,
            outcome: compositeResult.outcome,
            typingOutcome: actionResult.outcome,
            targetIdentity: compositeResult.targetIdentity
        )
    }

    private mutating func prepare(using runtime: CommandRuntime) {
        self.runtime = runtime
        self.logger.setJsonOutputMode(self.jsonOutput)
    }

    private func buildActions() throws -> [TypeAction] {
        var actions: [TypeAction] = []

        if self.clear {
            actions.append(.clear)
        }

        if let textToType = self.resolvedText {
            actions.append(contentsOf: Self.processTextWithEscapes(textToType))
        }

        guard !actions.isEmpty else {
            throw ValidationError("No input specified. Provide text or use --clear.")
        }

        return actions
    }

    private func resolveObservationContext() async -> InteractionObservationContext {
        // With an explicit app/window target, `type` focuses that target and avoids reusing
        // a potentially unrelated latest snapshot for the keystroke injection path.
        await InteractionObservationContext.resolve(
            explicitSnapshot: self.snapshot,
            fallbackToLatest: false,
            snapshots: self.services.snapshots
        )
    }

    mutating func validate() throws {
        try self.target.validate()
        if self.text != nil, self.textOption != nil {
            throw ValidationError("Provide text either positionally or with --text, not both")
        }
        try KeyboardDeliverySupport.validateForegroundFlags(
            foreground: self.focusOptions.foreground,
            focusOptions: self.focusOptions
        )
        if let option = self.profileOption,
           TypingProfile(rawValue: option.lowercased()) == nil {
            throw ValidationError("--profile must be either 'human' or 'linear'")
        }

        if let wpm = self.wordsPerMinute {
            guard (80...220).contains(wpm) else {
                throw ValidationError("--wpm must be between 80 and 220 to stay believable")
            }
            guard self.resolvedProfile == .human else {
                throw ValidationError("--wpm is only valid when --profile human")
            }
        }
        if self.at == nil, self.coordinateSpaceOption != nil {
            throw ValidationError("--coordinate-space requires --at")
        }
        if let at = self.at {
            guard Self.parsePoint(at) != nil else {
                throw ValidationError("Invalid coordinates format. Use: x,y")
            }
            guard !self.focusOptions.foreground else {
                throw ValidationError("--at typing is an exact-window background operation; remove --foreground")
            }
            guard !self.focusOptions.hasForegroundFocusOverrides else {
                throw ValidationError(
                    "--at pixel typing owns exact-window background focus; remove foreground focus overrides"
                )
            }
            guard !self.target.hasAnyTarget else {
                throw ValidationError("--at derives its exact target from --snapshot; remove app/window selectors")
            }
            guard let snapshot = self.snapshot?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !snapshot.isEmpty,
                  snapshot.lowercased() != "latest"
            else {
                throw ValidationError("--at requires one explicit fresh screenshot --snapshot ID")
            }
            if let coordinateSpaceOption,
               CaptureCoordinateSpace(rawValue: coordinateSpaceOption) == nil {
                throw ValidationError(
                    "--coordinate-space must be global_display_points, image_pixels, or normalized"
                )
            }
        }
    }

    private func runPixelFocusType(actions: [TypeAction], startTime: Date) async throws {
        guard let rawPoint = self.at,
              let point = Self.parsePoint(rawPoint)
        else {
            throw ValidationError("Invalid coordinates format. Use: x,y")
        }
        guard let snapshotID = self.snapshot else {
            throw ValidationError("--at requires one explicit fresh screenshot --snapshot ID")
        }
        guard let service = self.services.automation as? any ExactWindowPixelFocusTypingServiceProtocol,
              service.supportsExactWindowPixelFocusTyping
        else {
            throw ValidationError(
                "This automation host cannot run atomic exact-window pixel-focus typing"
            )
        }
        if actions.contains(where: \.mayUseAccessibilityValueDelivery) {
            try ExactWindowKeyboardRuntime.requireCompositeTypeDelivery(
                automation: self.services.automation,
                operation: "Pixel-focus background typing"
            )
        }
        let receipt = try await Self.planPixelFocusReceipt(
            snapshotID: snapshotID,
            snapshots: self.services.snapshots
        )
        let authority: SnapshotTargetReceipt.CoordinateAuthority
        do {
            authority = try receipt.requireCoordinateAuthority()
        } catch {
            throw ValidationError("Snapshot '\(snapshotID)' has no capture-owned exact-window coordinates")
        }
        let mappedPoint: CGPoint
        do {
            mappedPoint = try CaptureCoordinateMapper.globalPoint(
                for: point,
                in: self.coordinateSpaceOption.flatMap(CaptureCoordinateSpace.init(rawValue:)) ??
                    .globalDisplayPoints,
                context: authority.context
            )
        } catch {
            throw ValidationError(error.localizedDescription)
        }
        guard authority.sourceBounds.contains(mappedPoint), authority.target.bounds.contains(mappedPoint) else {
            throw ValidationError("--at is outside the captured exact window")
        }

        let expectedTarget = DesktopTargetIdentity(exactWindow: authority.target)
        let result: UIAutomationActionResult<TypeResult>
        do {
            result = try await service.typeActionsByFocusingPixelWithOutcome(
                ExactWindowPixelFocusTypeRequest(
                    point: mappedPoint,
                    actions: actions,
                    cadence: self.typingCadence,
                    snapshotID: snapshotID,
                    windowIdentity: authority.target.identity,
                    windowBounds: authority.target.bounds
                )
            )
            try self.requireAcceptedTyping(
                result,
                deliveryMode: .background,
                targetRequirement: .exact(expectedTarget),
                operation: "Pixel-focus typing"
            )
            if result.outcome?.dispatchState.mutationDispatched == true {
                self.resolvedRuntime.beginInteractionMutation()
            }
        } catch let failure as DesktopActionFailure {
            if failure.outcome.dispatchState.mutationDispatched {
                self.resolvedRuntime.beginInteractionMutation()
            }
            throw failure
        }
        await InteractionObservationInvalidator.invalidateAfterMutation(
            targets: self.resolvedRuntime.interactionMutationTargets,
            logger: self.logger,
            reason: "pixel-focus type"
        )
        self.renderResult(
            TypeCommandRenderInput(
                typeResult: result.payload,
                outcome: result.outcome,
                typingOutcome: result.outcome,
                targetIdentity: result.targetIdentity
            ),
            actions: actions,
            startTime: startTime,
            target: .exactWindow(authority.target)
        )
    }

    static func planPixelFocusReceipt(
        snapshotID: String,
        snapshots: any SnapshotManagerProtocol
    ) async throws -> SnapshotTargetReceipt {
        do {
            return try await SnapshotTargetReceiptPlanner(
                snapshots: snapshots
            ).plan(snapshotID: snapshotID).receipt
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ValidationError("Snapshot '\(snapshotID)' is stale or has inconsistent target metadata")
        }
    }

    private func requireAcceptedTyping(
        _ result: UIAutomationActionResult<TypeResult>,
        deliveryMode: DesktopActionOutcome.Delivery.Mode,
        targetRequirement: UIAutomationActionResultSemantics.TargetRequirement = .optional,
        operation: String
    ) throws {
        if self.acceptDispatched, result.outcome?.state == .dispatchedUnverified {
            _ = try UIAutomationActionResultSemantics.requireAcceptedOutcome(
                result,
                policy: .confirmedOrDispatched(requiring: deliveryMode),
                targetRequirement: targetRequirement,
                operation: operation
            )
        } else {
            _ = try UIAutomationActionResultSemantics.requireConfirmedChange(
                result,
                deliveryMode: deliveryMode,
                targetRequirement: targetRequirement,
                operation: operation
            )
        }
    }

    private static func parsePoint(_ value: String) -> CGPoint? {
        let components = value.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard components.count == 2,
              let x = Double(components[0]),
              let y = Double(components[1]),
              x.isFinite,
              y.isFinite
        else { return nil }
        return CGPoint(x: x, y: y)
    }

    private func executeTypeActions(
        actions: [TypeAction],
        snapshotId: String?,
        target: UIAutomationTarget
    ) async throws -> UIAutomationActionResult<TypeResult> {
        let request = TypeActionsRequest(actions: actions, cadence: self.typingCadence, snapshotId: snapshotId)
        return try await AutomationServiceBridge.typeActions(
            automation: self.services.automation,
            request: request,
            target: target
        )
    }

    /// Background-only fallback for Chromium/Electron windows that report no accessibility
    /// focused element: reuse the same process generation for process-targeted (per-PID) keys.
    static func processKeyboardFallback(
        for target: UIAutomationTarget?,
        after error: Error) -> UIAutomationTarget?
    {
        guard BackgroundOnlyPolicy.isEnabled,
              case let .exactWindow(exactWindow) = target,
              case let PeekabooError.invalidInput(message) = error,
              message.contains(FocusedElementReceiptError.noFocusedElement.localizedDescription)
        else { return nil }
        let identity = ApplicationProcessIdentity(
            processIdentifier: exactWindow.identity.ownerProcessIdentifier,
            processStartIdentity: exactWindow.identity.ownerProcessStartIdentity)
        return try? UIAutomationTarget.process(UIAutomationTarget.Process(
            processIdentifier: identity.processIdentifier,
            identity: identity))
    }

    private func backgroundKeyboardTarget(snapshotId: String?) async throws -> UIAutomationTarget? {
        guard !self.focusOptions.foreground else {
            return nil
        }

        return try await KeyboardDeliverySupport.requireBackgroundKeyboardTarget(
            target: self.target,
            snapshotId: snapshotId,
            services: self.services
        )
    }

    private func pinningCurrentFocusedElement(on target: UIAutomationTarget?) async throws -> UIAutomationTarget? {
        guard let target, target.exactWindow != nil else { return target }
        guard let exactService = self.services.automation as? any ExactWindowTargetedKeyboardServiceProtocol,
              exactService.supportsExactWindowTargetedKeyboard,
              self.services.automation is any UIAutomationActionOutcomeProviding,
              self.services.automation is any TargetedFocusedElementServiceProtocol
        else {
            throw PreDispatchActionError(
                message: "This automation host does not support receipt-pinned exact-window background typing.",
                code: .INTERACTION_FAILED,
                hint: "Update the Peekaboo host and retry with a fresh exact-window target.",
                reason: .runtimeIncompatible
            )
        }
        return try await target.pinningCurrentFocusedElement(using: self.services.automation)
    }

    private func renderResult(
        _ input: TypeCommandRenderInput,
        actions: [TypeAction],
        startTime: Date,
        target: UIAutomationTarget
    ) {
        let typeResult = input.typeResult
        let targetProcessIdentifier = target.processIdentifier
        let targetWindowID = target.exactWindow?.identity.windowID
        let effectConfirmed = input.typingOutcome?.state == .confirmedChange
        let confirmedCharacters = effectConfirmed ? typeResult.totalCharacters : 0
        let confirmedKeyPresses = effectConfirmed ? typeResult.keyPresses : 0
        let specialKeys = effectConfirmed
            ? typeResult.specialKeyPresses ?? max(confirmedKeyPresses - confirmedCharacters, 0)
            : 0
        let confirmedTypedText = effectConfirmed
            ? Self.literalTypedText(from: actions, requestedText: self.resolvedText)
            : nil
        let result = TypeCommandResult(
            requestedText: self.resolvedText,
            typedText: confirmedTypedText,
            keyPresses: confirmedKeyPresses,
            totalCharacters: confirmedCharacters,
            literalCharactersTyped: confirmedCharacters,
            specialKeyPresses: specialKeys,
            actions: actions.map(Self.actionSummary),
            executionTime: Date().timeIntervalSince(startTime),
            wordsPerMinute: self.resolvedProfile == .human ? self.resolvedWordsPerMinute : nil,
            profile: self.resolvedProfile.rawValue,
            deliveryMode: targetProcessIdentifier == nil ? KeyboardDeliveryMode.foreground.rawValue :
                KeyboardDeliveryMode.background.rawValue,
            targetPID: targetProcessIdentifier.map(Int.init),
            targetWindowID: targetWindowID
        )

        output(result, outcome: input.outcome, targetIdentity: input.targetIdentity) {
            if let outcome = input.outcome {
                print(ActionOutcomeHumanRenderer.statusLine(for: outcome, operation: "Typing"))
            } else {
                print("✅ Typing completed")
            }
            if let typed = confirmedTypedText {
                print("⌨️  Typed: \"\(typed)\"")
            }
            if specialKeys > 0 {
                print("🔑 Special keys: \(specialKeys)")
            }
            if let targetProcessIdentifier {
                print("🎯 Mode: background to PID \(targetProcessIdentifier)")
            }
            if let targetWindowID {
                print("🪟 Window: \(targetWindowID)")
            }
            print("📊 Total characters: \(confirmedCharacters)")
            switch self.resolvedProfile {
            case .human:
                print("🏃‍♀️ Human cadence: \(self.resolvedWordsPerMinute) WPM")
            case .linear:
                print("⚙️  Fixed delay: \(self.delay.roundedMilliseconds)ms between keys")
            }
            print("⏱️  Completed in \(String(format: "%.2f", Date().timeIntervalSince(startTime)))s")
        }
    }

    private static func actionSummary(_ action: TypeAction) -> TypeCommandActionSummary {
        switch action {
        case let .text(text):
            TypeCommandActionSummary(kind: "text", value: text)
        case let .key(key):
            TypeCommandActionSummary(kind: "key", value: key.rawValue)
        case .clear:
            TypeCommandActionSummary(kind: "clear", value: nil)
        }
    }

    private static func literalTypedText(from actions: [TypeAction], requestedText: String?) -> String? {
        guard requestedText != nil else { return nil }
        var literal = ""
        for action in actions {
            switch action {
            case let .text(text):
                literal.append(text)
            case .clear:
                continue
            case .key:
                return nil
            }
        }
        return literal
    }

    private static func delivery(for target: UIAutomationTarget) -> DesktopActionOutcome.Delivery {
        if target.exactWindow != nil {
            return .init(mechanism: .windowTargetedEvents, mode: .background)
        }
        return target.processIdentifier == nil
            ? .init(mechanism: .globalEvents, mode: .foreground)
            : .init(mechanism: .processTargetedEvents, mode: .background)
    }

    private func invalidateAfterFailedMutation(_ failure: DesktopActionFailure) async {
        guard failure.outcome.dispatchState.mutationDispatched else { return }
        await InteractionObservationInvalidator.invalidateAfterMutation(
            targets: self.resolvedRuntime.interactionMutationTargets,
            logger: self.logger,
            reason: "type failure"
        )
    }
}

private struct TypeCommandRenderInput {
    let typeResult: TypeResult
    let outcome: DesktopActionOutcome?
    let typingOutcome: DesktopActionOutcome?
    let targetIdentity: DesktopTargetIdentity?
}

@MainActor
extension TypeCommand: CommanderBindableCommand {
    mutating func applyCommanderValues(_ values: CommanderBindableValues) throws {
        self.text = try values.decodeOptionalPositional(0, label: "text")
        // Commander labels options by property name, so prefer that label and fall back to the
        // custom long name for safety.
        self.textOption = values.singleOption("textOption") ?? values.singleOption("text")
        self.snapshot = values.singleOption("snapshot")
        self.at = values.singleOption("at")
        self.coordinateSpaceOption = values.singleOption("coordinateSpaceOption")
        if let delay: CLIDuration = try values.decodeOption("delay", as: CLIDuration.self) {
            self.delay = delay
        }
        if let wpm: Int = try values.decodeOption("wordsPerMinute", as: Int.self) ?? values.decodeOption(
            "wpm",
            as: Int.self
        ) {
            self.wordsPerMinute = wpm
        }
        if let profile = values.singleOption("profileOption") ?? values.singleOption("profile") {
            self.profileOption = profile
        }
        self.clear = values.flag("clear")
        self.acceptDispatched = values.flag("acceptDispatched")
        self.target = try values.makeInteractionTargetOptions()
        self.focusOptions = try values.makeFocusOptions(includeBackgroundDelivery: true)
    }
}

// MARK: - Conformances

extension TypeCommand: PreRuntimeValidatingCommand {
    func validateBeforeRuntime() throws {
        var command = self
        try command.validate()
        _ = try command.buildActions()
        try KeyboardDeliverySupport.validateBackgroundTargetRequirement(
            target: self.target,
            snapshotId: self.snapshot,
            foreground: self.focusOptions.foreground
        )
    }
}

@MainActor
extension TypeCommand: ParsableCommand {
    nonisolated(unsafe) static var commandDescription: CommandDescription {
        MainActorCommandDescription.describe {
            CommandDescription(
                commandName: "type",
                abstract: "Type text into a targeted app process or the foreground focus",
                discussion: """
                    The 'type' command enters text using Accessibility or keyboard delivery
                    into a targeted app or snapshot process. Background delivery is the default
                    and requires a process target.
                    Use --foreground for intentional global input. By default, success requires a
                    confirmed receiver change. --accept-dispatched also accepts unverified dispatch;
                    it remains retry-unsafe and requires a fresh observation.

                    EXAMPLES:
                      peekaboo type "Hello World" --snapshot "$SNAPSHOT_ID" --clear
                      peekaboo type "text" --snapshot "$SNAPSHOT_ID" --clear

                    DISPATCH-ONLY EXAMPLES (NON-SUCCESS UNTIL FRESH OBSERVATION):
                      peekaboo type "user@example.com" --foreground
                      peekaboo type "text" --app TextEdit --delay 50ms
                      peekaboo type "text" --app TextEdit --wpm 150
                      peekaboo type "Line 1\nLine 2" --app TextEdit

                    KEY PRESSES:
                      Chain `type` with `press` for Return, Tab, Escape, Delete, or chords.
                      An exact-window snapshot plus --clear and literal text can confirm through
                      private non-secure AX value readback. Other shapes require fresh observation.

                    ESCAPE SEQUENCES:
                      Supported escape sequences in text:
                      \\n  - Newline/return
                      \\t  - Tab
                      \\b  - Backspace/delete
                      \\e  - Escape
                      \\\\  - Literal backslash

                    FOCUS MANAGEMENT:
                      Provide --app, --pid, or a snapshot for background delivery.
                      Exact window selectors and fresh snapshots stay pinned through native
                      dispatch. App/PID-only background typing is accepted only when the process
                      has at most one eligible window; otherwise add a window selector or snapshot.
                      Without a target, --foreground is required for intentional global input.

                    TYPING CADENCE:
                    Linear typing is the default and uses --delay (0ms by default).
                    Use --profile human or --wpm (80-220) for realistic cadence.
                """,

                showHelpOnEmptyInvocation: true
            )
        }
    }
}

extension TypeCommand: AsyncRuntimeCommand {}
