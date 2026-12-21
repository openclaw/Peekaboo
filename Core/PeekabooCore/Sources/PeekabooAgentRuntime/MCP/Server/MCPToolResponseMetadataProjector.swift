import Foundation
import MCP
import PeekabooAutomationKit
import PeekabooFoundation
import TachikomaMCP

enum MCPToolResponseMetadataProjector {
    static let actionOutcomeKeys: Set<String> = [
        "delivery_mechanism",
        "delivery_mode",
        "dispatch_state",
        "dispatched_unit_count",
        "effect",
        "escalation",
        "evidence",
        "mutation_dispatched",
        "refusal_reason",
        "requires_fresh_observation",
        "retry_safe",
        "retry_safety",
        "route",
        "state",
    ]

    static let requiredActionOutcomeKeys: Set<String> = [
        "dispatch_state",
        "effect",
        "escalation",
        "evidence",
        "mutation_dispatched",
        "requires_fresh_observation",
        "retry_safe",
        "retry_safety",
        "route",
        "state",
    ]

    private static let safetyKeys = Self.actionOutcomeKeys.union([
        "browser_execution",
        "error_code",
        "execution_policy",
        "snapshot_invalidation",
        "target_identity",
        "target_receipt",
    ])

    private static let clipboardCleanupStatusKey = "clipboard_cleanup_status"

    private static let providerReservedKeys = Self.safetyKeys.union([
        Self.clipboardCleanupStatusKey,
        "turn_boundary",
    ])

    private static let captureErrorKeys: Set<String> = [
        "decode_failures",
        "first_decode_error",
        "frames_dropped",
        "last_capture_error",
        "last_decode_error",
        "source",
    ]

    private static let captureSuccessKeys: Set<String> = [
        "contact",
        "contact_columns",
        "contact_rows",
        "contact_sampled_indexes",
        "contact_thumb_height",
        "contact_thumb_width",
        "diff_algorithm",
        "diff_scale",
        "frames",
        "metadata",
        "stats",
        "video_in",
        "video_out",
        "warnings",
    ]

    private static let permissionKeys: Set<String> = [
        "accessibility",
        "event_synthesizing",
        "event_synthesizing_limits",
        "permission_snapshot_available",
        "required_permissions_granted",
        "screen_recording",
    ]

    private static let observedElementTableKeys: Set<String> = [
        ObservedElementTableMetadata.key,
        "snapshot_id",
    ]

    private static let textSelectionKeys: Set<String> = [
        "matched_text_range",
        "selected_text_range",
        "selection_type",
        "target",
    ]

    static func externalFields(from value: Value?, toolName: String?) -> [String: Value] {
        guard case let .object(fields)? = value else { return [:] }
        var allowed = Self.safetyKeys
        allowed.insert("coordinate_context")
        if toolName == "capture" {
            allowed.formUnion(Self.captureErrorKeys)
            allowed.formUnion(Self.captureSuccessKeys)
        }
        if toolName == "permissions" {
            allowed.formUnion(Self.permissionKeys)
        }
        if toolName == "clipboard" {
            allowed.insert("clipboard_access")
        }
        if toolName == "select_text" {
            allowed.formUnion(Self.textSelectionKeys)
        }
        if toolName == "press" {
            allowed.insert("total_presses")
        }
        if toolName == "see" || toolName == "inspect_ui" {
            allowed.insert("focused_element")
            // The opt-in element table (`include_elements`) is observation data, not an action outcome or
            // policy claim: it lets a client act on element IDs without parsing the prose summary. The IDs
            // are only meaningful with their snapshot, so `snapshot_id` travels with the table and stays
            // internal when the table was not requested.
            if fields[ObservedElementTableMetadata.key] != nil {
                allowed.formUnion(Self.observedElementTableKeys)
            }
        }
        if toolName == "agent" {
            allowed.insert("recordedOutcomeNotice")
        }
        var projected = fields.filter { allowed.contains($0.key) }
        if toolName == "window" {
            projected.merge(Self.windowInventoryFields(fields)) { current, _ in current }
        }
        if toolName == "see" || toolName == "inspect_ui", case let .bool(usedCache)? = fields["used_cache"] {
            projected["used_cache"] = .bool(usedCache)
        }
        if toolName == "paste" {
            projected[Self.clipboardCleanupStatusKey] = self.clipboardCleanupStatus(from: fields)
        }
        return projected
    }

    private static func windowInventoryFields(_ fields: [String: Value]) -> [String: Value] {
        guard case let .array(rows)? = fields["windows"],
              rows.allSatisfy(Self.isWindowRow),
              case let .string(status)? = fields["inventory_status"],
              UnifiedToolOutput<ServiceWindowListData>.Summary.Status(rawValue: status) != nil,
              case let .array(warnings)? = fields["warnings"],
              warnings.allSatisfy({ $0.stringValue != nil })
        else { return [:] }

        return [
            "windows": .array(rows),
            "inventory_status": .string(status),
            "warnings": .array(warnings),
        ]
    }

    private static func isWindowRow(_ row: Value) -> Bool {
        guard case let .object(fields) = row, fields.count == 3,
              case let .int(id)? = fields["window_id"], UInt32(exactly: id) != nil,
              let capability = fields["observation_capability"],
              let reason = fields["observation_capability_reason"]
        else { return false }

        switch (capability, reason) {
        case (.null, .null), (.string("combined_eligible"), .null):
            return true
        case let (.string("pixels_only"), .string(value)):
            return WindowObservationCapability.PixelsOnlyReason(rawValue: value) != nil
        case let (.string("unknown"), .string(value)):
            return WindowObservationCapability.UnknownReason(rawValue: value) != nil
        default:
            return false
        }
    }

    static func agentFields(from value: Value?) -> [String: Value] {
        guard case let .object(fields)? = value else { return [:] }
        let allowed = Self.safetyKeys
            .union(Self.captureErrorKeys)
            .union(Self.permissionKeys)
        var projected = fields.filter { allowed.contains($0.key) }
        projected[Self.clipboardCleanupStatusKey] = self.clipboardCleanupStatus(from: fields)
        return projected
    }

    private static func clipboardCleanupStatus(from fields: [String: Value]) -> Value? {
        guard case let .string(rawValue)? = fields[clipboardCleanupStatusKey],
              let cleanup = ClipboardTemporaryCleanupStatus(rawValue: rawValue)
        else { return nil }
        switch cleanup {
        case .restored, .preservedNewerContents, .notNeeded:
            return .string(cleanup.rawValue)
        }
    }

    /// Keeps untrusted provider diagnostics available without allowing them to assert
    /// Peekaboo-owned action, target, policy, or turn-boundary semantics.
    static func providerFields(from value: Value?) -> [String: Value] {
        guard let value else { return [:] }
        let sanitized: Value
        if case let .object(fields) = value {
            let providerFields = fields.filter { !Self.providerReservedKeys.contains($0.key) }
            guard !providerFields.isEmpty else { return [:] }
            sanitized = .object(providerFields)
        } else {
            sanitized = value
        }
        return ["provider_meta": sanitized]
    }

    static func fields(
        for projection: DesktopActionOutcome.Projection) throws -> [String: Value]
    {
        guard case let .object(fields) = try Value(projection) else {
            throw ProjectionError.expectedObject
        }
        return fields
    }

    static func metadata(
        merging base: [String: Value] = [:],
        outcome: DesktopActionOutcome?) throws -> Value?
    {
        var fields = base
        if let outcome {
            for key in Self.actionOutcomeKeys {
                fields.removeValue(forKey: key)
            }
            try fields.merge(self.fields(for: outcome.projection)) { _, canonical in canonical }
        }
        return fields.isEmpty ? nil : .object(fields)
    }

    static func errorResponse(
        for failure: DesktopActionFailure,
        invalidatedSnapshotID: String?,
        additionalFields: [String: Value] = [:]) throws -> ToolResponse
    {
        var fields = additionalFields
        if failure.standardErrorCode == .applicationNotFound, fields["error_code"] == nil {
            fields["error_code"] = .string(StandardErrorCode.applicationNotFound.rawValue)
        }
        try fields.merge(self.fields(for: failure.outcome.projection)) { _, canonical in canonical }
        if let invalidatedSnapshotID {
            fields["invalidated_snapshot"] = .string(invalidatedSnapshotID)
        }
        if let targetReceipt = failure.targetReceipt {
            fields["target_receipt"] = try Value(targetReceipt)
        }

        return ToolResponse.error(
            self.message(for: failure),
            meta: .object(fields))
    }

    static func preDispatchRefusalResponse(
        message: String,
        reason: DesktopActionOutcome.RefusalReason,
        additionalFields: [String: Value] = [:]) -> ToolResponse
    {
        let failure = DesktopActionFailure.preDispatchRefusal(reason: reason, message: message)
        do {
            return try self.errorResponse(
                for: failure,
                invalidatedSnapshotID: nil,
                additionalFields: additionalFields)
        } catch {
            let metadata: Value? = additionalFields.isEmpty ? nil : .object(additionalFields)
            return ToolResponse.error(message, meta: metadata)
        }
    }

    private enum ProjectionError: Error {
        case expectedObject
    }

    enum ActionOutcomeResolution {
        case absent
        case valid(DesktopActionOutcome.Projection)
        case invalid

        var projection: DesktopActionOutcome.Projection? {
            guard case let .valid(projection) = self else { return nil }
            return projection
        }
    }

    static func actionOutcomeResolution(from value: Value?) -> ActionOutcomeResolution {
        guard case let .object(fields)? = value else {
            return .absent
        }
        let outcomeFields = fields.filter { Self.actionOutcomeKeys.contains($0.key) }
        guard Self.requiredActionOutcomeKeys.isSubset(of: Set(outcomeFields.keys)) else {
            return .absent
        }
        guard outcomeFields.values.allSatisfy(Self.isBoundedActionOutcomeField),
              let data = try? JSONEncoder().encode(Value.object(outcomeFields)),
              let projection = try? JSONDecoder().decode(DesktopActionOutcome.Projection.self, from: data)
        else {
            return .invalid
        }
        return .valid(projection)
    }

    private static func isBoundedActionOutcomeField(_ value: Value) -> Bool {
        switch value {
        case .null, .bool, .int:
            true
        case let .string(value):
            value.utf8.count <= 128
        case .array, .data, .double, .object:
            false
        }
    }

    private static func message(for failure: DesktopActionFailure) -> String {
        var components = [failure.message]
        for detail in [failure.causeDescription, failure.hint].compactMap(\.self)
            where !detail.isEmpty && !components.contains(detail)
        {
            components.append(detail)
        }
        return components.joined(separator: " ")
    }
}
