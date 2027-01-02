import CoreGraphics
import Foundation
import PeekabooAutomationKit
import PeekabooCore
import PeekabooFoundation

@available(macOS 14.0, *)
@MainActor
extension SeeCommand {
    var isDisplayFallbackEligibleRequest: Bool {
        self.windowId != nil &&
            self.app == nil &&
            self.pid == nil &&
            self.windowTitle == nil &&
            self.windowIndex == nil &&
            self.roi == nil &&
            self.screenIndex == nil &&
            !self.menubar &&
            (self.mode == nil || self.mode == .window) &&
            (self.noElements || self.streamsImageToStdout) &&
            !self.tree &&
            !self.noScreenshot &&
            !self.annotate &&
            !self.ocr &&
            !self.fresh &&
            self.analyze == nil
    }

    static func acceptsDisplayFallbackWindow(
        _ window: SystemWindowIdentity,
        activeDisplayFrames: [CGRect]) -> Bool
    {
        window.sharingState == WindowSharingState.none &&
            window.isOnScreen &&
            window.bounds.width > 0 &&
            window.bounds.height > 0 &&
            activeDisplayFrames.contains { $0.contains(window.bounds) }
    }

    mutating func applyDisplayFallbackIfNeeded(
        resolveWindow: (CGWindowID) -> SystemWindowIdentity? = { SystemIdentityResolver.windowIdentity($0) },
        activeDisplayFrames: [CGRect]? = nil) -> CGWindowID?
    {
        guard self.allowDisplayFallback,
              self.isDisplayFallbackEligibleRequest,
              let windowId = self.windowId,
              let windowID = CGWindowID(exactly: windowId),
              let window = resolveWindow(windowID),
              Self.acceptsDisplayFallbackWindow(
                  window,
                  activeDisplayFrames: activeDisplayFrames ?? Self.activeDisplayFrames())
        else {
            return nil
        }

        self.windowId = nil
        self.mode = .area
        self.region = "\(window.bounds.origin.x),\(window.bounds.origin.y)," +
            "\(window.bounds.width),\(window.bounds.height)"
        return windowID
    }

    func displayFallbackRetryHint(for error: any Error) -> String? {
        guard !self.allowDisplayFallback,
              self.isDisplayFallbackEligibleRequest,
              let windowId = self.windowId,
              let windowID = CGWindowID(exactly: windowId),
              errorMessage(for: error).contains("kCGWindowSharingState = 0"),
              let window = SystemIdentityResolver.windowIdentity(windowID),
              Self.acceptsDisplayFallbackWindow(window, activeDisplayFrames: Self.activeDisplayFrames())
        else {
            return nil
        }
        return "re-run with --no-elements --allow-display-fallback to capture the screen area where the " +
            "window is shown; that area capture may include other apps' windows that overlap it"
    }

    private static func activeDisplayFrames() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return [] }
        return displays.map { CGDisplayBounds($0) }
    }
}
