import Commander
import CoreGraphics
import Foundation
import PeekabooCore
import PeekabooFoundation

@available(macOS 14.0, *)
@MainActor
struct MoveCommand: ActionOutputFormattable, ErrorHandlingCommand, OutputFormattable, InjectedRuntimeBackedCommand {
    var at: String?
    var on: String?
    @OptionGroup var target: InteractionTargetOptions
    @OptionGroup var focusOptions: FocusCommandOptions

    var global = false
    var smooth = false

    var duration: CLIDuration?
    var steps: Int?
    var profile: String?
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

        if let coordString = self.at {
            guard let point = CoordinatePair.parse(coordString) else {
                throw ValidationError("Invalid coordinates format. Use: x,y")
            }
            guard Self.fitsTruncatingInt(Double(point.x)),
                  Self.fitsTruncatingInt(Double(point.y))
            else {
                throw ValidationError("Invalid coordinates. Both x and y must fit in a 64-bit integer.")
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

        do {
            try self.validate()
            let targetResolution = try await self.resolveTarget()
            let resolvedTarget = targetResolution.target
            let focusResult = targetResolution.focusResult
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

            self.resolvedRuntime.beginInteractionMutation()
            let pointerAction = try await AutomationServiceBridge.moveMouse(
                automation: self.services.automation,
                to: targetLocation,
                duration: movement.duration,
                steps: movement.steps,
                profile: movement.profile
            )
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
                    let formattedLocationX = Self.formatTruncatingInt(Double(targetLocation.x))
                    let formattedLocationY = Self.formatTruncatingInt(Double(targetLocation.y))
                    print("📍 Location: (\(formattedLocationX), \(formattedLocationY))")
                    print("📏 Distance: \(Self.formatTruncatingInt(distance)) pixels")
                    print("🧭 Profile: \(movement.profileName.capitalized)")
                    if movement.smooth {
                        print("🎬 Animation: \(movement.duration)ms with \(movement.steps) steps")
                    }
                    print("⏱️  Completed in \(String(format: "%.2f", Date().timeIntervalSince(startTime)))s")
                }
            }

        } catch {
            self.handleError(error)
            throw ExitCode.failure
        }
    }

    private func resolveTarget() async throws -> MoveExecutionTargetResolution {
        if let coordString = self.at {
            let focusResult = try await self.focusForCoordinateTarget()
            guard let inputPoint = CoordinatePair.parse(coordString) else {
                throw ValidationError("Invalid coordinates format. Use: x,y")
            }
            let x = inputPoint.x
            let y = inputPoint.y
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
            let formattedX = Self.formatTruncatingInt(Double(x))
            let formattedY = Self.formatTruncatingInt(Double(y))
            return MoveExecutionTargetResolution(
                target: MoveTargetResolution(
                    location: location,
                    description: "Coordinates (\(formattedX), \(formattedY))",
                    diagnostics: InteractionTargetPointResolver.coordinate(
                        location,
                        source: .coordinates
                    ).diagnostics
                ),
                focusResult: focusResult
            )
        }

        if let elementId = on {
            return try await self.resolveElementTarget(elementId: elementId)
        }

        throw ValidationError("Specify --at or --on")
    }

    private func focusForCoordinateTarget() async throws -> UIAutomationActionResult<Void> {
        self.resolvedRuntime.beginInteractionMutation()
        return try await ensureConfirmedForegroundFocus(
            snapshotId: nil,
            target: self.target,
            options: self.focusOptions,
            services: self.services,
            operation: "Cursor move setup focus"
        ) ?? UIAutomationActionResult(payload: (), outcome: nil)
    }

    private func resolveElementTarget(elementId: String) async throws -> MoveExecutionTargetResolution {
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
            beforeRefresh: { startedAt in
                self.resolvedRuntime.beginInteractionMutation(at: startedAt)
            }
        )
        self.resolvedRuntime.beginInteractionMutation()
        let focusResult = try await ensureConfirmedForegroundFocus(
            snapshotId: observation.focusSnapshotId(for: self.target),
            target: self.target,
            options: self.focusOptions,
            services: self.services,
            operation: "Cursor move setup focus"
        ) ?? UIAutomationActionResult(payload: (), outcome: nil)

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

    private static func fitsTruncatingInt(_ value: Double) -> Bool {
        value >= Double(Int.min) && value < Double(Int.max)
    }

    private static func formatTruncatingInt(_ value: Double) -> String {
        guard self.fitsTruncatingInt(value) else {
            return String(value)
        }
        return String(Int(value))
    }
}

extension MoveCommand: PreRuntimeValidatingCommand {
    func validateBeforeRuntime() throws {
        var command = self
        try command.validate()
    }
}
