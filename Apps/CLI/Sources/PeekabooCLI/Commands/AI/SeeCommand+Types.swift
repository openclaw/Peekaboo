import CoreGraphics
import Foundation
import PeekabooCore
import PeekabooFoundation

enum SeeCommandPreparationContext {
    @TaskLocal static var didCapture: (@Sendable () -> Void)?
}

struct SeeExecutionReceipt: Equatable, Sendable {
    static let none = SeeExecutionReceipt(outcome: nil, targetReceipt: nil)

    let outcome: DesktopActionOutcome?
    let targetReceipt: DesktopActionTargetReceipt?

    init(
        outcome: DesktopActionOutcome?,
        targetReceipt: DesktopActionTargetReceipt?
    ) {
        self.outcome = outcome
        self.targetReceipt = targetReceipt
    }

    init(
        _ result: UIAutomationActionResult<some Any>,
        fallbackTargetReceipt: DesktopActionTargetReceipt? = nil
    ) {
        let targetReceipt: DesktopActionTargetReceipt? =
            if let targetIdentity = result.targetIdentity {
                targetIdentity.actionTargetReceipt
            } else {
                fallbackTargetReceipt
            }
        self.init(
            outcome: result.outcome,
            targetReceipt: targetReceipt
        )
    }

    static func validated(
        _ result: UIAutomationActionResult<ElementDetectionResult>,
        operation: String,
        requiresOutcome: Bool,
        requiresTarget: Bool
    ) throws -> Self {
        try ObservationActionResultSemantics.requirePublishableOutcome(
            result.outcome,
            targetIdentity: result.targetIdentity,
            operation: operation,
            requiresOutcome: requiresOutcome
        )
        let target = try ObservationActionResultSemantics.coalescedTarget(
            actionTarget: result.targetIdentity,
            payload: result.payload,
            outcome: result.outcome,
            operation: operation,
            requiresTarget: requiresTarget
        )
        return Self(
            outcome: result.outcome,
            targetReceipt: target?.actionTargetReceipt
        )
    }

    static func validated(
        _ result: UIAutomationActionResult<DesktopObservationResult>,
        operation: String,
        requiresOutcome: Bool,
        requiresTarget: Bool
    ) throws -> Self {
        try ObservationActionResultSemantics.requirePublishableOutcome(
            result.outcome,
            targetIdentity: result.targetIdentity,
            operation: operation,
            requiresOutcome: requiresOutcome
        )
        let target = try ObservationActionResultSemantics.coalescedTarget(
            actionTarget: result.targetIdentity,
            payload: result.payload,
            outcome: result.outcome,
            operation: operation,
            requiresTarget: requiresTarget
        )
        return Self(
            outcome: result.outcome,
            targetReceipt: target?.actionTargetReceipt
        )
    }

    static func combining(_ receipts: [Self]) -> Self {
        guard let first = receipts.first else { return .none }
        guard receipts.count > 1 else { return first }

        let outcome = DesktopActionSequenceAccumulator.completedBatch(
            outcomes: receipts.map(\.outcome),
            succeededCount: receipts.count,
            attemptedCount: receipts.count
        )
        var sequence = UIAutomationActionResultSequenceAccumulator()
        for receipt in receipts {
            sequence.record(
                outcome: receipt.outcome,
                targetReceipt: receipt.targetReceipt,
                attribution: .operationTarget,
                defaultDispatchedUnitCount: .one
            )
        }
        let resolution = sequence.resolution
        return Self(outcome: outcome, targetReceipt: resolution.targetReceipt)
    }

    func requirePublishableOutcome(operation: String, requiresOutcome: Bool) throws {
        try ObservationActionResultSemantics.requirePublishableOutcome(
            self.outcome,
            targetReceipt: self.targetReceipt,
            operation: operation,
            requiresOutcome: requiresOutcome
        )
    }

    func preservingFailure(
        _ error: any Error,
        operation: String
    ) -> any Error {
        guard let outcome = self.outcome else { return error }
        if let failure = error as? DesktopActionFailure {
            var sequence = UIAutomationActionResultSequenceAccumulator()
            sequence.record(
                outcome: outcome,
                targetReceipt: self.targetReceipt,
                attribution: .operationTarget
            )
            return sequence.failure(
                combining: failure,
                operation: operation,
                message: failure.message,
                hint: failure.hint ?? "Observe the target before deciding whether to retry \(operation).",
                causeDescription: failure.causeDescription
            )
        }

        return postResultProcessingError(
            error,
            outcome: outcome,
            targetReceipt: self.targetReceipt,
            operation: operation,
            message: "\(operation) failed after its conditional desktop mutation result was returned.",
            hint: "Observe the target before deciding whether to retry \(operation)."
        )
    }
}

@MainActor
extension SeeCommand {
    /// The failure to report for an observation that failed, after settling its mutation scope. A refusal that proves
    /// nothing was dispatched, with no step reporting a dispatch, leaves every published snapshot standing. Anything
    /// else invalidates them.
    func settledFailure(
        _ error: any Error,
        receipt: SeeExecutionReceipt,
        progress: DesktopObservationActionProgressReceipt?,
        settling mutation: SeeFailedMutation?
    ) async -> any Error {
        let projected = self.failurePreservingConditionalTimeout(error, progress: progress)
        let reported = receipt.preservingFailure(projected, operation: "see result publication")
        guard let mutation else { return reported }
        if InteractionMutationTracker.provesNothingWasDispatched(reported),
           progress?.outcome.dispatchState.mutationDispatched != true {
            _ = await mutation.coordinator.cancelMutation(mutation.scope)
            mutation.mark.withdraw(refusedBy: reported)
        } else {
            let failed = mutation.scope.completed(at: Date(), preserving: nil)
            _ = await mutation.coordinator.completeMutation(failed, succeeded: false)
        }
        return reported
    }

    func failurePreservingConditionalTimeout(
        _ error: any Error,
        progress: DesktopObservationActionProgressReceipt?
    ) -> any Error {
        guard let captureError = error as? CaptureError,
              case .detectionTimedOut = captureError,
              self.webFocus || self.menubar
        else { return error }

        if progress == nil, self.webFocus, !self.menubar {
            return error
        }
        if let progress, !progress.outcome.dispatchState.mutationDispatched {
            return error
        }

        let outcome = progress?.outcome
        let route = outcome?.route ??
            (self.resolvedRuntime.selectedRemoteSocketPath == nil ? .local : .bridge)
        let failure = DesktopActionFailure.indeterminate(
            route: route,
            delivery: outcome?.delivery ?? .init(mechanism: .capturePipeline, mode: .background),
            evidence: .completionUnknown,
            unitCount: outcome?.dispatchState.unitCount ?? .one,
            message: "See timed out after its conditional desktop mutation may have been dispatched.",
            hint: "Observe the exact target before deciding whether to retry see.",
            causeDescription: error.localizedDescription
        )
        .attributed(to: progress?.targetReceipt)
        return failure.selectingLeaves(progress?.selectedLeafEvidence)
    }
}

/// The mutation scope of a failed observation, with what settles it.
@MainActor
struct SeeFailedMutation {
    let scope: MCPToolSnapshotMutationScope
    let coordinator: any MCPToolSnapshotMutationCoordinating
    let mark: PreDispatchMutationMark
}

struct SeeObservationActionResult: Sendable {
    let observation: DesktopObservationResult
    let receipt: SeeExecutionReceipt
}

struct CaptureContext {
    let captureResult: CaptureResult
    let captureBounds: CGRect?
    let prefersOCR: Bool
    let ocrMethod: String?
    let windowIdOverride: Int?
}

struct MenuBarPopoverCapture {
    let captureResult: CaptureResult
    let windowBounds: CGRect
    let windowId: Int?
}

struct CaptureAndDetectionResult {
    let snapshotId: String
    let screenshotPath: String
    let screenshotData: Data?
    let annotatedPath: String?
    let annotatedData: Data?
    let elements: DetectedElements
    let metadata: DetectionMetadata
    let observation: SeeObservationDiagnostics?
    let coordinateContext: CaptureCoordinateContext?
    let receipt: SeeExecutionReceipt
}

struct SnapshotPaths {
    let raw: String
    let annotated: String
    let map: String
}

struct SeeCommandRenderContext {
    let snapshotId: String
    let screenshotPath: String
    let screenshotData: Data?
    let annotatedPath: String?
    let annotatedData: Data?
    let metadata: DetectionMetadata
    let elements: DetectedElements
    let coordinateContext: CaptureCoordinateContext?
    let analysis: SeeAnalysisData?
    let executionTime: TimeInterval
    let observation: SeeObservationDiagnostics?
    let menuBar: MenuBarSummary?
    let receipt: SeeExecutionReceipt

    var snapshotReusable: Bool {
        !self.metadata.isApplicationScopedAccessibilityFallback
    }

    var semanticScope: String {
        self.snapshotReusable ? "exact_or_requested" : "application_partial"
    }
}

struct SeeAnalysisData: Codable {
    let provider: String
    let model: String
    let text: String
}

struct SeeObservationDiagnostics: Codable {
    let spans: [SeeObservationSpan]
    let warnings: [String]
    let state_snapshot: SeeDesktopStateSnapshotSummary?
    let target: SeeObservationTargetDiagnostics?

    init(timings: ObservationTimings, diagnostics: DesktopObservationDiagnostics) {
        self.spans = timings.spans.map(SeeObservationSpan.init)
        self.warnings = diagnostics.warnings
        self.state_snapshot = diagnostics.stateSnapshot.map(SeeDesktopStateSnapshotSummary.init)
        self.target = diagnostics.target.map(SeeObservationTargetDiagnostics.init)
    }
}

struct SeeObservationTargetDiagnostics: Codable {
    let requested_kind: String
    let resolved_kind: String
    let source: String
    let hints: [String]
    let open_if_needed: Bool
    let click_hint: String?
    let window_id: Int?
    let bounds: CGRect?
    let capture_scale_hint: CGFloat?

    init(_ diagnostics: DesktopObservationTargetDiagnostics) {
        self.requested_kind = diagnostics.requestedKind
        self.resolved_kind = diagnostics.resolvedKind
        self.source = diagnostics.source
        self.hints = diagnostics.hints
        self.open_if_needed = diagnostics.openIfNeeded
        self.click_hint = diagnostics.clickHint
        self.window_id = diagnostics.windowID
        self.bounds = diagnostics.bounds
        self.capture_scale_hint = diagnostics.captureScaleHint
    }
}

struct SeeObservationSpan: Codable {
    let name: String
    let duration_ms: Double
    let metadata: [String: String]

    init(_ span: ObservationSpan) {
        self.name = span.name
        self.duration_ms = span.durationMS
        self.metadata = span.metadata
    }
}

struct SeeDesktopStateSnapshotSummary: Codable {
    let display_count: Int
    let running_application_count: Int
    let window_count: Int
    let frontmost_application_name: String?
    let frontmost_bundle_identifier: String?
    let frontmost_window_title: String?
    let frontmost_window_id: Int?

    init(_ summary: DesktopStateSnapshotSummary) {
        self.display_count = summary.displayCount
        self.running_application_count = summary.runningApplicationCount
        self.window_count = summary.windowCount
        self.frontmost_application_name = summary.frontmostApplication?.name
        self.frontmost_bundle_identifier = summary.frontmostApplication?.bundleIdentifier
        self.frontmost_window_title = summary.frontmostWindow?.title
        self.frontmost_window_id = summary.frontmostWindow?.windowID
    }
}

struct SeeTruncationSummary: Codable {
    let max_depth_reached: Bool
    let max_element_count_reached: Bool
    let max_children_per_node_reached: Bool
    let deadline_reached: Bool
    let incomplete_accessibility_read: Bool
    let warning: String

    init?(metadata: DetectionMetadata) {
        guard let truncationInfo = metadata.truncationInfo, truncationInfo.isTruncated else {
            return nil
        }
        self.max_depth_reached = truncationInfo.maxDepthReached
        self.max_element_count_reached = truncationInfo.maxElementCountReached
        self.max_children_per_node_reached = truncationInfo.maxChildrenPerNodeReached
        self.deadline_reached = truncationInfo.deadlineReached
        self.incomplete_accessibility_read = truncationInfo.incompleteAccessibilityRead
        self.warning = truncationInfo.remediationMessage(
            budget: metadata.windowContext?.traversalBudget,
            applicationScopedFallback: metadata.isApplicationScopedAccessibilityFallback
        )
    }
}

struct SeeResult: Codable {
    let snapshot_id: String?
    let snapshot_reusable: Bool
    let semantic_scope: String
    let mutation_targeting_available: Bool
    let screenshot_raw: String
    let screenshot_annotated: String
    let ui_map: String
    let application_name: String?
    let window_title: String?
    let focused_element: FocusedElementIdentity?
    let is_dialog: Bool
    let element_count: Int
    let interactable_count: Int
    let capture_mode: String
    let used_cache: Bool?
    let analysis: SeeAnalysisData?
    let execution_time: TimeInterval
    let ui_elements: [UIElementSummary]
    let truncation: SeeTruncationSummary?
    let menu_bar: MenuBarSummary?
    let observation: SeeObservationDiagnostics?
    let coordinate_context: CaptureCoordinateContext?

    private enum CodingKeys: String, CodingKey {
        case snapshot_id
        case snapshot_reusable
        case semantic_scope
        case mutation_targeting_available
        case screenshot_raw
        case screenshot_annotated
        case ui_map
        case application_name
        case window_title
        case focused_element
        case is_dialog
        case element_count
        case interactable_count
        case capture_mode
        case used_cache
        case analysis
        case execution_time
        case ui_elements
        case truncation
        case menu_bar
        case observation
        case coordinate_context
    }

    init(
        snapshot_id: String?,
        snapshot_reusable: Bool = true,
        semantic_scope: String = "exact_or_requested",
        mutation_targeting_available: Bool = true,
        screenshot_raw: String,
        screenshot_annotated: String,
        ui_map: String,
        application_name: String?,
        window_title: String?,
        focused_element: FocusedElementIdentity? = nil,
        is_dialog: Bool,
        element_count: Int,
        interactable_count: Int,
        capture_mode: String,
        used_cache: Bool? = nil,
        analysis: SeeAnalysisData?,
        execution_time: TimeInterval,
        ui_elements: [UIElementSummary],
        menu_bar: MenuBarSummary?,
        truncation: SeeTruncationSummary? = nil,
        observation: SeeObservationDiagnostics? = nil,
        coordinate_context: CaptureCoordinateContext? = nil
    ) {
        self.snapshot_id = snapshot_id
        self.snapshot_reusable = snapshot_reusable
        self.semantic_scope = semantic_scope
        self.mutation_targeting_available = mutation_targeting_available
        self.screenshot_raw = screenshot_raw
        self.screenshot_annotated = screenshot_annotated
        self.ui_map = ui_map
        self.application_name = application_name
        self.window_title = window_title
        self.focused_element = focused_element
        self.is_dialog = is_dialog
        self.element_count = element_count
        self.interactable_count = interactable_count
        self.capture_mode = capture_mode
        self.used_cache = used_cache
        self.analysis = analysis
        self.execution_time = execution_time
        self.ui_elements = ui_elements
        self.truncation = truncation
        self.menu_bar = menu_bar
        self.observation = observation
        self.coordinate_context = coordinate_context
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let snapshot_id {
            try container.encode(snapshot_id, forKey: .snapshot_id)
        } else {
            try container.encodeNil(forKey: .snapshot_id)
        }
        try container.encode(self.snapshot_reusable, forKey: .snapshot_reusable)
        try container.encode(self.semantic_scope, forKey: .semantic_scope)
        try container.encode(self.mutation_targeting_available, forKey: .mutation_targeting_available)
        try container.encode(self.screenshot_raw, forKey: .screenshot_raw)
        try container.encode(self.screenshot_annotated, forKey: .screenshot_annotated)
        try container.encode(self.ui_map, forKey: .ui_map)
        try container.encodeIfPresent(self.application_name, forKey: .application_name)
        try container.encodeIfPresent(self.window_title, forKey: .window_title)
        try container.encodeIfPresent(self.focused_element, forKey: .focused_element)
        try container.encode(self.is_dialog, forKey: .is_dialog)
        try container.encode(self.element_count, forKey: .element_count)
        try container.encode(self.interactable_count, forKey: .interactable_count)
        try container.encode(self.capture_mode, forKey: .capture_mode)
        try container.encodeIfPresent(self.used_cache, forKey: .used_cache)
        try container.encodeIfPresent(self.analysis, forKey: .analysis)
        try container.encode(self.execution_time, forKey: .execution_time)
        try container.encode(self.ui_elements, forKey: .ui_elements)
        try container.encodeIfPresent(self.truncation, forKey: .truncation)
        try container.encodeIfPresent(self.menu_bar, forKey: .menu_bar)
        try container.encodeIfPresent(self.observation, forKey: .observation)
        try container.encodeIfPresent(self.coordinate_context, forKey: .coordinate_context)
    }
}

struct MenuBarSummary: Codable {
    let menus: [MenuSummary]

    struct MenuSummary: Codable {
        let title: String
        let item_count: Int
        let enabled: Bool
        let items: [MenuItemSummary]
    }

    struct MenuItemSummary: Codable {
        let title: String
        let enabled: Bool
        let keyboard_shortcut: String?
    }
}
