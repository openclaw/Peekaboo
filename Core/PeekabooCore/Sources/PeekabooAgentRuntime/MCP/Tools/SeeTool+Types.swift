import Foundation
import MCP
import PeekabooAutomationKit
import PeekabooFoundation
import TachikomaMCP

struct SeeRequest {
    let appTarget: String?
    let windowIDValue: Value?
    let path: String?
    let captureEngine: CaptureEnginePreference
    let snapshotId: String?
    let annotate: Bool
    let ocr: Bool
    let webFocus: Bool
    let fresh: Bool
    let traversalBudget: AXTraversalBudget
    let roi: CaptureRegionOfInterest?
    let includeElements: Bool

    init(arguments: ToolArguments) throws {
        self.appTarget = arguments.getString("app_target")
        self.windowIDValue = arguments.getValue(for: "window_id")
        self.path = arguments.getString("path")
        self.captureEngine = try Self.captureEngine(arguments.getString("capture_engine"))
        self.snapshotId = arguments.getString("snapshot")
        self.annotate = arguments.getBool("annotate") ?? false
        self.ocr = arguments.getBool("ocr") ?? false
        self.webFocus = arguments.getBool("web_focus") ?? false
        self.fresh = try arguments.observationFreshness()
        self.includeElements = arguments.getBool(ObservedElementTableMetadata.argumentName) ?? false
        if let rawROI = arguments.getString("roi")?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawROI.isEmpty
        {
            guard self.windowIDValue != nil else {
                throw PeekabooError.invalidInput("roi requires an exact window_id")
            }
            guard self.snapshotId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else {
                throw PeekabooError.invalidInput("roi requires a fresh snapshot; omit snapshot")
            }
            self.roi = try CaptureRegionOfInterest.parse(rawROI)
        } else {
            self.roi = nil
        }
        self.traversalBudget = try arguments.observationTraversalBudget()
    }

    private static func captureEngine(_ rawValue: String?) throws -> CaptureEnginePreference {
        switch rawValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case nil, "", "auto":
            .auto
        case "modern":
            .modern
        case "classic":
            .legacy
        case let value?:
            throw PeekabooError.invalidInput(
                "Invalid capture_engine '\(value)'. Expected auto, modern, or classic.")
        }
    }
}

struct SeeResponseOutput {
    let screenshotPath: String
    let annotatedPath: String?
    let imageData: Data
    let includeElements: Bool
}

struct SeeCaptureArtifact {
    let observationPath: String
    let rawOutputPath: String
    let annotatedOutputPath: String
    private let cleanupDirectory: URL?

    init(requestedPath: String?) throws {
        let hasExplicitPath = requestedPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let defaultFileName = "peekaboo-observation-\(UUID().uuidString).png"
        let rawOutputURL = ObservationOutputPathResolver.resolve(
            path: hasExplicitPath ? requestedPath : nil,
            format: .png,
            defaultFileName: defaultFileName)

        self.rawOutputPath = rawOutputURL.path
        self.annotatedOutputPath = ObservationOutputWriter.annotatedScreenshotPath(
            forRawScreenshotPath: rawOutputURL.path)

        if hasExplicitPath {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("peekaboo-see-response-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            self.observationPath = directory.appendingPathComponent("capture.png").path
            self.cleanupDirectory = directory
        } else {
            self.observationPath = rawOutputURL.path
            self.cleanupDirectory = nil
        }
    }

    func publish(rawData: Data, annotatedData: Data?) throws -> (rawPath: String, annotatedPath: String?) {
        if self.cleanupDirectory != nil {
            let rawURL = URL(fileURLWithPath: self.rawOutputPath)
            try FileManager.default.createDirectory(
                at: rawURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try rawData.write(to: rawURL, options: .atomic)
            if let annotatedData {
                try annotatedData.write(
                    to: URL(fileURLWithPath: self.annotatedOutputPath),
                    options: .atomic)
            }
        }
        return (self.rawOutputPath, annotatedData == nil ? nil : self.annotatedOutputPath)
    }

    func cleanup() {
        guard let cleanupDirectory else { return }
        try? FileManager.default.removeItem(at: cleanupDirectory)
    }

    var observationAnnotatedPath: String {
        ObservationOutputWriter.annotatedScreenshotPath(forRawScreenshotPath: self.observationPath)
    }
}

@MainActor
struct SeeSummaryBuilder {
    let snapshot: UISnapshot
    let elements: [UIElement]
    let screenshotPath: String
    let truncationInfo: DetectionTruncationInfo?
    let traversalBudget: AXTraversalBudget?
    let selectionSummaries: [String]

    func build() async -> String {
        var lines = self.headerLines()
        await lines.append(contentsOf: self.metadataLines())
        let path = ObservationDisplayText.clipped(self.screenshotPath, maxCharacters: 1024)
        lines.append("Screenshot: \(path)")
        lines.append("Elements found: \(self.elements.count)")
        var selectionBytes = 2048
        for selection in self.selectionSummaries {
            selectionBytes -= selection.utf8.count + 1
            guard selectionBytes >= 0 else {
                lines.append("Additional text selections omitted from text output.")
                break
            }
            lines.append(selection)
        }
        lines.append(contentsOf: self.truncationWarningLines())

        let header = lines.joined(separator: "\n") + "\n\n"
        let footer = "\n\n" + SeeElementTextFormatter.interactionHint
        let remaining = SeeElementTextFormatter.maxSummaryBytes - header.utf8.count - footer.utf8.count
        let section = SeeElementTextFormatter.section(self.elements, byteBudget: remaining)
        return header + section.joined(separator: "\n") + footer
    }

    private func headerLines() -> [String] {
        [
            "📸 UI State Captured",
            "Snapshot ID: \(self.snapshot.id)",
        ]
    }

    private func metadataLines() async -> [String] {
        guard let metadata = await self.snapshot.screenshotMetadata else { return [] }
        var lines: [String] = []
        if let appInfo = metadata.applicationInfo {
            lines.append("Application: \(ObservationDisplayText.clipped(appInfo.name))")
        }
        if let windowInfo = metadata.windowInfo {
            lines.append("Window: \(ObservationDisplayText.clipped(windowInfo.title))")
        }
        return lines
    }

    private func truncationWarningLines() -> [String] {
        guard let truncationInfo, truncationInfo.isTruncated else { return [] }
        return ["", truncationInfo.automationToolRemediationMessage(budget: self.traversalBudget)]
    }
}
