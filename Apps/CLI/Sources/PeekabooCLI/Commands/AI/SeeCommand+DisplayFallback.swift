import CoreGraphics
import Foundation
import PeekabooAutomationKit
import PeekabooCore
import PeekabooFoundation

@available(macOS 14.0, *)
@MainActor
extension SeeCommand {
    /// For an explicit `--window-id` that ScreenCaptureKit cannot stream (non-shareable window),
    /// `--allow-display-fallback` rewrites the request into an ordinary area capture of the
    /// window's bounds. The result is labeled as an area capture; overlapping windows may be visible.
    mutating func applyDisplayFallbackIfNeeded() -> CGWindowID? {
        guard self.allowDisplayFallback,
              let windowId = self.windowId,
              let windowID = CGWindowID(exactly: windowId),
              let window = Self.windowServerWindow(windowID: windowID),
              window.sharingState == WindowSharingState.none,
              let bounds = window.bounds,
              bounds.width > 0,
              bounds.height > 0
        else {
            return nil
        }

        self.windowId = nil
        self.windowTitle = nil
        self.windowIndex = nil
        self.app = nil
        self.pid = nil
        self.roi = nil
        self.mode = .area
        self.region = "\(bounds.origin.x),\(bounds.origin.y),\(bounds.width),\(bounds.height)"
        return windowID
    }

    private static func windowServerWindow(
        windowID: CGWindowID) -> (sharingState: WindowSharingState?, bounds: CGRect?)?
    {
        guard let rows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]],
              let row = rows.first(where: {
                  ($0[kCGWindowNumber as String] as? Int).flatMap(CGWindowID.init(exactly:)) == windowID
              })
        else {
            return nil
        }

        let sharingState = (row[kCGWindowSharingState as String] as? Int)
            .flatMap(WindowSharingState.init(rawValue:))
        let bounds = (row[kCGWindowBounds as String] as? [String: Any])
            .flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
        return (sharingState, bounds)
    }
}
