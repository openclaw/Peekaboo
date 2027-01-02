import CoreGraphics
import Foundation
import PeekabooAutomationKit
import PeekabooCore
import PeekabooFoundation

@available(macOS 14.0, *)
@MainActor
extension SeeCommand {
    mutating func applyDisplayFallbackIfNeeded() -> CGWindowID? {
        guard self.allowDisplayFallback,
              self.windowId != nil,
              self.app == nil,
              self.pid == nil,
              self.windowTitle == nil,
              self.windowIndex == nil,
              self.roi == nil,
              self.screenIndex == nil,
              !self.menubar,
              self.mode == nil || self.mode == .window,
              self.noElements || self.streamsImageToStdout,
              !self.tree,
              !self.noScreenshot,
              !self.annotate,
              !self.ocr,
              !self.fresh,
              let windowId = self.windowId,
              let windowID = CGWindowID(exactly: windowId),
              let window = SystemIdentityResolver.windowIdentity(windowID),
              window.sharingState == WindowSharingState.none,
              window.bounds.width > 0,
              window.bounds.height > 0,
              Self.frameFitsSingleDisplay(window.bounds)
        else {
            return nil
        }

        self.windowId = nil
        self.mode = .area
        self.region = "\(window.bounds.origin.x),\(window.bounds.origin.y)," +
            "\(window.bounds.width),\(window.bounds.height)"
        return windowID
    }

    private static func frameFitsSingleDisplay(_ frame: CGRect) -> Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return false }
        return displays.contains { CGDisplayBounds($0).contains(frame) }
    }
}
