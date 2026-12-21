import Algorithms
import Foundation
import MCP
import PeekabooAutomation
import TachikomaMCP

enum WindowDetail: String, CaseIterable {
    case ids
    case bounds
    case offScreen = "off_screen"
}

struct WindowListFormatter {
    let output: UnifiedToolOutput<ServiceWindowListData>
    let identifier: String
    let details: Set<WindowDetail>

    private var windows: [ServiceWindowInfo] {
        self.output.data.windows
    }

    private var appInfo: ServiceApplicationInfo? {
        self.output.data.targetApplication
    }

    func response() -> ToolResponse {
        var lines = [self.header()]
        lines += self.output.metadata.warnings.map { "\(AgentDisplayTokens.Status.warning) \($0)" }
        if !self.windows.isEmpty || self.output.summary.status == .success {
            lines.append("")
            lines.append(contentsOf: self.windowLines())
        }
        let app = self.appInfo?.name ?? self.identifier
        let baseMeta: Value = .object([
            "window_count": .int(self.windows.count),
            "app": .string(app),
            "windows": .array(self.windows.map(Self.windowMetadata)),
            "inventory_status": .string(self.output.summary.status.rawValue),
            "warnings": .array(self.output.metadata.warnings.map(Value.string)),
        ])
        let summary = ToolEventSummary(
            targetApp: app,
            actionDescription: "List Windows",
            notes: "\(self.windows.count) windows")
        let meta = ToolEventSummary.merge(summary: summary, into: baseMeta)
        let text = lines.joined(separator: "\n")
        return self.output.summary.status == .failed ? .error(text, meta: meta) : .text(text, meta: meta)
    }

    private func header() -> String {
        let count = "\(self.windows.count) \(self.windows.count == 1 ? "window" : "windows")"
        let headline = switch self.output.summary.status {
        case .success: "\(AgentDisplayTokens.Status.success) Found \(count)"
        case .partial: "\(AgentDisplayTokens.Status.warning) Partial inventory: \(count) returned"
        case .failed: "\(AgentDisplayTokens.Status.failure) Failed to list windows"
        }
        guard let info = self.appInfo else { return "\(headline) for \(self.identifier)" }
        var line = "\(headline) for \(info.name)"
        if let bundleID = info.bundleIdentifier, !bundleID.isEmpty {
            line += " (\(bundleID))"
        }
        return line + " - PID: \(info.processIdentifier)"
    }

    private func windowLines() -> [String] {
        guard !self.windows.isEmpty else {
            return ["No windows found"]
        }

        var lines = ["Windows:"]
        for (index, window) in self.windows.indexed() {
            var entry = "\(index + 1). \"\(window.title)\""
            let detailText = self.detailDescription(for: window)
            if !detailText.isEmpty {
                entry += " \(detailText)"
            }
            lines.append(entry)
        }
        return lines
    }

    private func detailDescription(for window: ServiceWindowInfo) -> String {
        var parts: [String] = []
        if self.details.contains(.ids), window.windowID != 0 {
            parts.append("ID: \(window.windowID)")
        }
        if self.details.contains(.offScreen) {
            let visible = window.isOnScreen && !window.isMinimized && !window.isOffScreen
            parts.append(visible ? "ON-SCREEN" : "OFF-SCREEN")
        }
        if self.details.contains(.bounds) {
            let bounds = window.bounds
            let text = "Bounds: \(Int(bounds.origin.x)), \(Int(bounds.origin.y)) " +
                "\(Int(bounds.width))×\(Int(bounds.height))"
            parts.append(text)
        }
        parts.append("Observation: \(self.observationDescription(for: window))")
        guard !parts.isEmpty else { return "" }
        return "[" + parts.joined(separator: ", ") + "]"
    }

    private func observationDescription(for window: ServiceWindowInfo) -> String {
        switch window.observationCapability {
        case .combinedEligible:
            "combined_eligible"
        case let .pixelsOnly(reason):
            "pixels_only (\(reason.rawValue); \(self.imageGuidance(for: window)))"
        case let .unknown(reason):
            "unknown (\(reason.rawValue); refresh inventory before choosing an observation mode)"
        case nil:
            "unknown"
        }
    }

    private func imageGuidance(for window: ServiceWindowInfo) -> String {
        guard window.windowID > 0, UInt32(exactly: window.windowID) != nil else {
            return "refresh inventory for an exact window ID"
        }
        let owner = window.mutationIdentity?.ownerProcessIdentifier ?? self.appInfo?.processIdentifier
        if let owner, owner > 0 {
            return #"use image with {"window_id":\#(window.windowID),"app_target":"PID:\#(owner)"}"#
        }
        return #"use image with {"window_id":\#(window.windowID)}"#
    }

    private static func windowMetadata(_ window: ServiceWindowInfo) -> Value {
        .object([
            "window_id": .int(window.windowID),
            "observation_capability": window.observationCapability.map {
                .string($0.mode.rawValue)
            } ?? .null,
            "observation_capability_reason": window.observationCapability?.reason.map {
                .string($0.rawValue)
            } ?? .null,
        ])
    }
}
