import Commander
import CoreGraphics
import Foundation
import PeekabooCore
import PeekabooFoundation

/// Moves the mouse cursor to specific coordinates or UI elements.
@available(macOS 14.0, *)
@MainActor
struct MoveCommand: ActionOutputFormattable, ErrorHandlingCommand, OutputFormattable, InjectedRuntimeBackedCommand {
    @Option(
        help: "x,y — target-relative when --app/--window-* given; global otherwise (use --global for explicit global)"
    )
    var at: String?

    @Option(help: "Opaque element ID copied from current see output")
    var on: String?

    @OptionGroup var target: InteractionTargetOptions
    @OptionGroup var focusOptions: FocusCommandOptions

    @Flag(help: "Treat --at as global screen coordinates even when target options are supplied")
    var global = false

    @Flag(help: "Use natural smooth movement (equivalent to --profile human)")
    var smooth = false

    @Option(help: "Movement duration (bare values are milliseconds; enables natural movement)")
    var duration: CLIDuration?

    @Option(help: "Number of movement samples (automatic for human, default: 20 for linear)")
    var steps: Int?

    @Option(help: "Movement profile: human or linear (default: human for animated moves, otherwise linear)")
    var profile: String?

    @Option(help: "Snapshot ID for element resolution, or 'latest'")
    var snapshot: String?
    @RuntimeStorage var runtime: CommandRuntime?

    mutating func validate() throws {
        try self.target.validate()
        let targetCount = [
            self.at == nil ? 0 : 1,
            self.on == nil ? 0 : 1,
        ].reduce(0, +)

        guard targetCount >= 1 else {
            throw ValidationError("Specify --at or --on")
        }

        guard targetCount == 1 else {
            throw ValidationError("Specify exactly one target: --at or --on")
        }
        guard self.focusOptions.foreground else {
            throw PreDispatchActionError(
                message: "move changes the physical cursor and requires explicit consent.",
                code: .VALIDATION_ERROR,
                hint: "Use --foreground to provide explicit consent.",
                reason: .foregroundConsentRequired
            )
        }

        // Validate coordinates format if provided
        if let coordString = self.at {
            let parts = coordString.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2,
                  let x = Double(parts[0]), x.isFinite,
                  let y = Double(parts[1]), y.isFinite
            else {
                throw ValidationError("Invalid coordinates format. Use: x,y")
            }
        }

        if let profileName = self.profile?.lowercased(),
           CursorMovementProfileSelection(rawValue: profileName) == nil {
            throw ValidationError("Invalid profile '\(profileName)'. Use 'linear' or 'human'.")
        }

        if let steps, steps < 1 {
            throw ValidationError("--steps must be at least 1")
        }
    }

    @MainActor
    mutating func run(using runtime: CommandRuntime) async throws {
        self.runtime = runtime
        let startTime = Date()
        self.logger.setJsonOutputMode(self.jsonOutput)
        let focusSequence = CommandActionSequenceAccumulator()
        let mutationMark = PreDispatchMutationMark(tracker: runtime.interactionMutationTracker)

        do {
            try self.validate()
            let targetResolution = try await self.resolveTarget(recording: focusSequence, mark: mutationMark)
            let resolvedTarget = targetResolution.target
            let focusResult = targetResolution.focusResult
            try focusSequence.record(focusResult, operation: "Cursor move setup focus")
            let targetLocation = resolvedTarget.location
            let targetDescription = resolvedTarget.description

            let currentLocation = self.services.automation.currentMouseLocation() ?? .zero
            let distance = hypot(
                targetLocation.x - currentLocation.x,
                targetLocation.y - currentLocation.y
            )

            let movement = self.resolveMovementParameters(
                profileSelection: self.selectedProfile,
                distance: distance
            )

            // Perform the movement
            self.resolvedRuntime.beginInteractionMutation()
            let pointerAction = try await AutomationServiceBridge.moveMouse(
                automation: self.services.automation,
                to: targetLocation,
                duration: movement.duration,
                steps: movement.steps,
                profile: movement.profile
            )
            mutationMark.commit()
            let actionResult = try withPreservedActionResultOnFailure(
                pointerAction,
                targetIdentity: pointerAction.targetIdentity,
                operation: "Cursor move"
            ) {
                try AutomationServiceBridge.composeGlobalPointerResult(
                    setupFocus: focusResult,
                    pointerAction: pointerAction,
                    operation: "Cursor move",
                    route: commandActionRoute(for: self.services)
                )
            }
            AutomationEventLogger.log(
                .cursor,
                "move target=\(targetDescription) duration=\(movement.duration)ms steps=\(movement.steps) "
                    + "profile=\(movement.profileName)"
            )

            try withPreservedActionResultOnFailure(
                actionResult,
                targetIdentity: actionResult.targetIdentity,
                operation: "Cursor move"
            ) {
                try Task.checkCancellation()
                let result = MoveResult(
                    targetLocation: targetLocation,
                    targetDescription: targetDescription,
                    fromLocation: currentLocation,
                    distance: distance,
                    duration: movement.duration,
                    smooth: movement.smooth,
                    profile: movement.profileName,
                    targetPoint: resolvedTarget.diagnostics,
                    executionTime: Date().timeIntervalSince(startTime)
                )
                output(
                    result,
                    outcome: actionResult.outcome,
                    targetIdentity: actionResult.targetIdentity
                ) {
                    if let outcome = actionResult.outcome {
                        print(ActionOutcomeHumanRenderer.statusLine(for: outcome, operation: "Cursor move"))
                    } else {
                        print("✅ Mouse moved successfully")
                    }
                    print("🎯 Target: \(targetDescription)")
                    print("📍 Location: (\(Int(targetLocation.x)), \(Int(targetLocation.y)))")
                    print("📏 Distance: \(Int(distance)) pixels")
                    print("🧭 Profile: \(movement.profileName.capitalized)")
                    if movement.smooth {
                        print("🎬 Animation: \(movement.duration)ms with \(movement.steps) steps")
                    }
                    print("⏱️  Completed in \(String(format: "%.2f", Date().timeIntervalSince(startTime)))s")
                }
            }

        } catch {
            let reported = focusSequence.preservingSetupBeforeRefusal(
                error,
                fallbackRoute: commandActionRoute(for: self.services),
                action: "Cursor move"
            )
            mutationMark.withdraw(refusedBy: reported)
            self.handleError(reported)
            throw ExitCode.failure
        }
    }

    private func resolveTarget(
        recording focusSequence: CommandActionSequenceAccumulator,
        mark: PreDispatchMutationMark
    ) async throws -> MoveExecutionTargetResolution {
        if let coordString = self.at {
            let focusResult = try await self.focusForCoordinateTarget(mark: mark)
            let parts = coordString.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let x = Double(parts[0])!
            let y = Double(parts[1])!
            let inputPoint = CGPoint(x: x, y: y)
            let resolution = try await withPreservedActionResultOnFailure(
                focusResult,
                targetIdentity: focusResult.targetIdentity,
                operation: "Cursor move setup focus"
            ) {
                try await InteractionCoordinateResolver.resolveClickCoordinates(
                    inputPoint,
                    target: self.target,
                    services: self.services,
                    forceGlobal: self.global
                )
            }
            let location = resolution.screenPoint
            return MoveExecutionTargetResolution(
                target: MoveTargetResolution(
                    location: location,
                    description: "Coordinates (\(Int(x)), \(Int(y)))",
                    diagnostics: InteractionTargetPointResolver.coordinate(
                        location,
                        source: .coordinates
                    ).diagnostics
                ),
                focusResult: focusResult
            )
        }

        if let elementId = on {
            return try await self.resolveElementTarget(elementId: elementId, recording: focusSequence, mark: mark)
        }

        throw ValidationError("Specify --at or --on")
    }

    private func focusForCoordinateTarget(
        mark: PreDispatchMutationMark
    ) async throws -> UIAutomationActionResult<Void> {
        self.resolvedRuntime.beginInteractionMutation()
        return try await self.setupFocus(snapshotId: nil, mark: mark)
    }

    private func setupFocus(
        snapshotId: String?,
        mark: PreDispatchMutationMark
    ) async throws -> UIAutomationActionResult<Void> {
        guard let focus = try await ensureConfirmedForegroundFocus(
            snapshotId: snapshotId,
            target: self.target,
            options: self.focusOptions,
            services: self.services,
            operation: "Cursor move setup focus"
        ) else { return UIAutomationActionResult(payload: (), outcome: nil) }
        mark.commit(after: focus)
        return focus
    }

    private func resolveElementTarget(
        elementId: String,
        recording focusSequence: CommandActionSequenceAccumulator,
        mark: PreDispatchMutationMark
    ) async throws -> MoveExecutionTargetResolution {
        var observation = await InteractionObservationContext.resolve(
            explicitSnapshot: self.snapshot,
            fallbackToLatest: true,
            snapshots: self.services.snapshots
        )
        try await observation.validateIfExplicit(using: self.services.snapshots)
        observation = try await InteractionObservationRefresher.refreshForMissingElementsIfNeeded(
            observation,
            elementIds: [elementId],
            target: self.target,
            services: self.services,
            logger: self.logger,
            recordingIn: focusSequence,
            beforeRefresh: { startedAt in
                mark.beginRefresh(at: startedAt)
            }
        )
        mark.endRefresh()
        self.resolvedRuntime.beginInteractionMutation()
        let focusResult = try await self.setupFocus(
            snapshotId: observation.focusSnapshotId(for: self.target),
            mark: mark
        )

        let detectionResult = try await observation.requireDetectionResult(using: self.services.snapshots)
        guard let element = detectionResult.elements.findById(elementId) else {
            throw PeekabooError.elementNotFound("Element with ID '\(elementId)' not found")
        }

        let resolution = try await InteractionTargetPointResolver.elementCenterResolution(
            element: element,
            elementId: elementId,
            snapshotId: observation.snapshotId,
            snapshots: self.services.snapshots
        )
        return MoveExecutionTargetResolution(
            target: MoveTargetResolution(
                location: resolution.point,
                description: self.formatElementInfo(element),
                diagnostics: resolution.diagnostics
            ),
            focusResult: focusResult
        )
    }

    private func formatElementInfo(_ element: DetectedElement) -> String {
        let roleDescription = element.type.rawValue.replacingOccurrences(of: "_", with: " ").capitalized
        let label = element.label ?? element.value ?? element.id
        return "\(roleDescription): \(label)"
    }
}

extension MoveCommand: PreRuntimeValidatingCommand {
    func validateBeforeRuntime() throws {
        var command = self
        try command.validate()
    }
}
