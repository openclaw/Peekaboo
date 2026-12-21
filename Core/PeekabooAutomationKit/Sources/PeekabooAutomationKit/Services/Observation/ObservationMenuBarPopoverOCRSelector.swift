import CoreGraphics
import Foundation
import PeekabooFoundation

public struct ObservationMenuBarPopoverOCRMatch: Sendable {
    public let captureResult: CaptureResult
    public let bounds: CGRect
    public let windowID: CGWindowID?

    public init(captureResult: CaptureResult, bounds: CGRect, windowID: CGWindowID? = nil) {
        self.captureResult = captureResult
        self.bounds = bounds
        self.windowID = windowID
    }
}

@MainActor
public struct ObservationMenuBarPopoverOCRSelector {
    private let screenCapture: any ScreenCaptureServiceProtocol
    private let screens: [ScreenInfo]
    private let ocrRecognizer: any OCRRecognizing
    private let visualizerMode: CaptureVisualizerMode
    private let scale: CaptureScalePreference

    public init(
        screenCapture: any ScreenCaptureServiceProtocol,
        screens: [ScreenInfo],
        ocrRecognizer: any OCRRecognizing = OCRService(),
        visualizerMode: CaptureVisualizerMode = .none,
        scale: CaptureScalePreference = .logical1x)
    {
        self.screenCapture = screenCapture
        self.screens = screens
        self.ocrRecognizer = ocrRecognizer
        self.visualizerMode = visualizerMode
        self.scale = scale
    }

    public func matchCandidate(
        _ candidate: ObservationMenuBarPopoverCandidate,
        hints: [String]) async throws -> ObservationMenuBarPopoverOCRMatch?
    {
        try await self.matchCandidate(
            windowID: candidate.windowID,
            bounds: candidate.bounds,
            hints: hints)
    }

    public func matchCandidate(
        windowID: CGWindowID,
        bounds: CGRect,
        hints: [String]) async throws -> ObservationMenuBarPopoverOCRMatch?
    {
        let capture = try await self.screenCapture.captureWindow(
            windowID: windowID,
            visualizerMode: self.visualizerMode,
            scale: self.scale)
        return try await self.match(capture: capture, bounds: bounds, windowID: windowID, hints: hints)
    }

    public func matchArea(
        preferredX: CGFloat,
        hints: [String]) async throws -> ObservationMenuBarPopoverOCRMatch?
    {
        guard let rect = Self.popoverCaptureRect(preferredX: preferredX, screens: self.screens) else {
            return nil
        }
        let capture = try await self.screenCapture.captureArea(
            rect,
            visualizerMode: self.visualizerMode,
            scale: self.scale)
        return try await self.match(capture: capture, bounds: rect, windowID: nil, hints: hints)
    }

    public func matchFrame(
        _ frame: CGRect,
        hints: [String],
        padding: CGFloat = 8) async throws -> ObservationMenuBarPopoverOCRMatch?
    {
        guard let primary = self.screens.first(where: \.isPrimary) ?? self.screens.first else { return nil }
        let appKitFrame = GlobalScreenCoordinateGeometry.appKitRect(
            fromGlobalDisplay: frame,
            primaryScreenFrame: primary.frame)
        guard let screen = ObservationMenuBarWindowCatalog.screenContaining(bounds: appKitFrame, screens: self.screens),
              let clipped = Self.clamp(appKitFrame.insetBy(dx: -padding, dy: -padding), to: [screen]),
              !clipped.isEmpty
        else { return nil }
        let clamped = GlobalScreenCoordinateGeometry.globalDisplayRect(
            fromAppKit: clipped,
            primaryScreenFrame: primary.frame)
        let capture = try await self.screenCapture.captureArea(
            clamped,
            visualizerMode: self.visualizerMode,
            scale: self.scale)
        return try await self.match(capture: capture, bounds: clamped, windowID: nil, hints: hints)
    }

    static func popoverCaptureRect(
        preferredX: CGFloat,
        clickY: CGFloat? = nil,
        screens: [ScreenInfo]) -> CGRect?
    {
        guard let primary = screens.first(where: \.isPrimary) ?? screens.first else { return nil }
        let screen: ScreenInfo?
        if let clickY {
            let location = CGPoint(x: preferredX, y: clickY)
            screen = screens.first {
                GlobalScreenCoordinateGeometry.globalDisplayRect(
                    fromAppKit: $0.frame,
                    primaryScreenFrame: primary.frame).contains(location)
            }
        } else {
            screen = self.screenForMenuBarX(preferredX, screens: screens)
        }
        guard let screen, let area = self.popoverAreaRect(preferredX: preferredX, screen: screen) else { return nil }
        return GlobalScreenCoordinateGeometry.globalDisplayRect(fromAppKit: area, primaryScreenFrame: primary.frame)
    }

    public static func popoverAreaRect(preferredX: CGFloat, screens: [ScreenInfo]) -> CGRect? {
        guard let screen = self.screenForMenuBarX(preferredX, screens: screens) else { return nil }
        return self.popoverAreaRect(preferredX: preferredX, screen: screen)
    }

    private static func popoverAreaRect(preferredX: CGFloat, screen: ScreenInfo) -> CGRect? {
        let bar = ObservationTargetResolver.menuBarBounds(for: screen)
        let width = min(420, bar.width)
        let height = min(700, screen.frame.height - bar.height)
        guard width > 0, height > 0 else { return nil }
        return CGRect(
            x: max(bar.minX, min(preferredX - width / 2, bar.maxX - width)),
            y: bar.minY - height,
            width: width,
            height: height)
    }

    public static func clamp(_ rect: CGRect, to screens: [ScreenInfo]) -> CGRect? {
        guard !screens.isEmpty else { return nil }
        for screen in screens where screen.frame.intersects(rect) {
            return rect.intersection(screen.frame)
        }
        return rect
    }

    private func match(
        capture: CaptureResult,
        bounds: CGRect,
        windowID: CGWindowID?,
        hints: [String]) async throws -> ObservationMenuBarPopoverOCRMatch?
    {
        let ocr = try await self.ocrRecognizer.recognizeText(
            in: capture.imageData,
            timeoutSeconds: OCRService.defaultTimeoutSeconds)
        guard ocr.isComplete else {
            throw OCRServiceError.incomplete(ocr.warnings.joined(separator: "; "))
        }
        guard ObservationOCRMapper.matches(ocr, hints: Self.normalizedHints(hints)) else {
            return nil
        }
        return ObservationMenuBarPopoverOCRMatch(
            captureResult: capture,
            bounds: bounds,
            windowID: windowID)
    }

    private static func screenForMenuBarX(_ x: CGFloat, screens: [ScreenInfo]) -> ScreenInfo? {
        if let screen = screens.first(where: { $0.frame.minX <= x && x <= $0.frame.maxX }) {
            return screen
        }
        return screens.first(where: \.isPrimary) ?? screens.first
    }

    private static func normalizedHints(_ hints: [String]) -> [String] {
        hints
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
