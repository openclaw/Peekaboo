import CoreGraphics
import Foundation
import PeekabooCore
import PeekabooFoundation

@MainActor
struct MenuBarClickVerifier {
    let services: any PeekabooServiceProviding
    var now: @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }
    var sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0, clock: .suspending) }
    var popoverSnapshot: @MainActor ([ScreenInfo], pid_t?) -> ObservationMenuBarPopoverSnapshot = {
        ObservationMenuBarWindowCatalog.currentPopoverSnapshot(screens: $0, ownerPID: $1)
    }

    func captureFocusSnapshot() async throws -> MenuBarFocusSnapshot {
        let frontmost = try await self.services.applications.getFrontmostApplication()
        let focused = try await WindowServiceBridge.getFocusedWindow(windows: self.services.windows)

        return MenuBarFocusSnapshot(appPID: frontmost.processIdentifier, windowId: focused?.windowID)
    }

    func verifyClick(
        target: MenuBarVerifyTarget,
        preFocus: MenuBarFocusSnapshot?,
        clickLocation: CGPoint?,
        timeout: TimeInterval = 1.5
    ) async throws -> MenuBarClickVerification {
        try Task.checkCancellation()
        let resolution = try await self.resolveClick(
            target: target, preFocus: preFocus, clickLocation: clickLocation, timeout: timeout
        )
        if let ownerPID = target.ownerPID, let expected = target.ownerStartIdentity,
           SystemIdentityResolver.processStartIdentity(ownerPID) != expected {
            throw PeekabooError
                .operationError(message: "Menu bar verification failed: owner process changed or unavailable")
        }
        return MenuBarClickVerification(
            verified: true,
            method: resolution.reason.rawValue,
            windowId: resolution.windowId
        )
    }

    private func resolveClick(
        target: MenuBarVerifyTarget,
        preFocus: MenuBarFocusSnapshot?,
        clickLocation: CGPoint?,
        timeout: TimeInterval
    ) async throws -> MenuBarPopoverResolution {
        let preferredX = clickLocation?.x ?? target.preferredX
        let context = MenuBarPopoverResolverContext.build(
            appHint: target.title ?? target.ownerName,
            preferredOwnerName: target.ownerName,
            ownerPID: target.ownerPID,
            preferredX: preferredX,
            hints: [target.title, target.ownerName]
        )

        if let resolution = try await self.waitForPopoverResolution(
            target: target,
            context: context,
            timeout: timeout,
            allowOCR: false
        ) {
            return resolution
        }

        if let focusResolution = try await self.waitForFocusedWindowChange(
            target: target,
            preFocus: preFocus,
            timeout: timeout
        ) {
            return focusResolution
        }

        if let ownerWindowResolution = try await self.waitForOwnerWindow(
            target: target,
            timeout: timeout
        ) {
            return ownerWindowResolution
        }

        if let ownerPID = target.ownerPID, ownerPID > 0,
           let expectedTitle = target.title ?? target.ownerName, !expectedTitle.isEmpty,
           ProcessInfo.processInfo.environment["PEEKABOO_MENUBAR_AX_VERIFY"] == "1",
           try await self.waitForMenuExtraMenuOpen(expectedTitle: expectedTitle, ownerPID: ownerPID, timeout: timeout) {
            return MenuBarPopoverResolution(
                windowId: nil, bounds: nil, confidence: 1, reason: .axMenu, captureResult: nil
            )
        }

        let ocrEnabled = ProcessInfo.processInfo.environment["PEEKABOO_MENUBAR_OCR_VERIFY"] != "0"
        if ocrEnabled, !context.ocrHints.isEmpty,
           let resolution = try await self.waitForPopoverResolution(
               target: target, context: context, timeout: timeout, allowOCR: true
           ) {
            return resolution
        }

        throw PeekabooError.operationError(message: "Menu bar verification failed: popover not detected")
    }

    private func waitForFocusedWindowChange(
        target: MenuBarVerifyTarget,
        preFocus: MenuBarFocusSnapshot?,
        timeout: TimeInterval
    ) async throws -> MenuBarPopoverResolution? {
        let deadline = self.now().advanced(by: .seconds(timeout))
        while self.now() < deadline {
            try Task.checkCancellation()
            do {
                let frontmost = try await self.services.applications.getFrontmostApplication()
                if Self.frontmostMatchesTarget(
                    frontmost: frontmost,
                    ownerPID: target.ownerPID,
                    ownerName: target.ownerName,
                    bundleIdentifier: target.bundleIdentifier,
                    ownerStartIdentity: target.ownerStartIdentity
                ) {
                    let focused = try await WindowServiceBridge.getFocusedWindow(windows: self.services.windows)
                    if Self.focusDidChange(
                        preFocus: preFocus, frontmost: frontmost, focused: focused,
                        statusWindowID: target.statusWindowID
                    ) {
                        return MenuBarPopoverResolution(
                            windowId: focused?.windowID,
                            bounds: focused?.bounds,
                            confidence: 0.7,
                            reason: .focusedWindow,
                            captureResult: nil
                        )
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
            }
            try await self.sleep(.milliseconds(120))
        }

        return nil
    }

    static func focusDidChange(
        preFocus: MenuBarFocusSnapshot?,
        frontmost: ServiceApplicationInfo,
        focused: ServiceWindowInfo?,
        statusWindowID: Int?
    ) -> Bool {
        guard let preFocus else { return false }
        if let focused {
            guard focused.windowID > 0, focused.windowID != statusWindowID,
                  focused.isOnScreen, !focused.isOffScreen, !focused.isMinimized, focused.alpha >= 0.05
            else { return false }
            if let identity = focused.mutationIdentity,
               identity.windowID != focused.windowID || identity.processIdentity != frontmost.processIdentity {
                return false
            }
        }
        if preFocus.appPID != frontmost.processIdentifier {
            return true
        }
        guard let focused, let previousID = preFocus.windowId else { return false }
        return previousID > 0 && previousID != focused.windowID
    }

    static func frontmostMatchesTarget(
        frontmost: ServiceApplicationInfo,
        ownerPID: pid_t?,
        ownerName: String?,
        bundleIdentifier: String?,
        ownerStartIdentity: UInt64? = nil
    ) -> Bool {
        if let ownerPID {
            return ownerPID > 0 && frontmost.processIdentifier == ownerPID &&
                (ownerStartIdentity == nil || frontmost.processStartIdentity == ownerStartIdentity)
        }
        if let bundleIdentifier {
            return frontmost.bundleIdentifier == bundleIdentifier
        }
        guard let ownerName, !ownerName.isEmpty else { return false }
        return frontmost.name.caseInsensitiveCompare(ownerName) == .orderedSame
    }

    private func waitForMenuExtraMenuOpen(
        expectedTitle: String,
        ownerPID: pid_t,
        timeout: TimeInterval
    ) async throws -> Bool {
        let deadline = self.now().advanced(by: .seconds(timeout))
        while self.now() < deadline {
            try Task.checkCancellation()
            do {
                if try await MenuServiceBridge.isMenuExtraMenuOpen(
                    menu: self.services.menu,
                    title: expectedTitle,
                    ownerPID: ownerPID
                ) {
                    return true
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Verification is best-effort; retry transient accessibility failures.
            }
            try await self.sleep(.milliseconds(100))
        }
        return false
    }

    private func waitForOwnerWindow(
        target: MenuBarVerifyTarget,
        timeout: TimeInterval
    ) async throws -> MenuBarPopoverResolution? {
        guard let ownerPID = target.ownerPID, ownerPID > 0 else { return nil }
        let deadline = self.now().advanced(by: .seconds(timeout))
        while self.now() < deadline {
            try Task.checkCancellation()
            let windows = SystemIdentityResolver.windowIdentities(ownerProcessIdentifier: ownerPID)
            if let window = windows.first(where: { target.matchesOwnerWindow($0) }) {
                return MenuBarPopoverResolution(
                    windowId: Int(window.windowID),
                    bounds: window.bounds,
                    confidence: 0.6,
                    reason: .ownerWindow,
                    captureResult: nil
                )
            }
            try await self.sleep(.milliseconds(100))
        }
        return nil
    }

    private func waitForPopoverResolution(
        target: MenuBarVerifyTarget,
        context: MenuBarPopoverResolverContext,
        timeout: TimeInterval,
        allowOCR: Bool
    ) async throws -> MenuBarPopoverResolution? {
        let initialScreens = self.services.screens.listScreens()
        let captureTimeout = min(timeout / 2.0, 0.6)
        let ocrSelector = ObservationMenuBarPopoverOCRSelector(
            screenCapture: self.services.screenCapture,
            screens: initialScreens
        )

        let candidateOCR: MenuBarPopoverResolver.CandidateOCR? = if allowOCR {
            { candidate, _ in
                guard !context.ocrHints.isEmpty else { return nil }
                do {
                    guard let match = try await withTimeout(seconds: captureTimeout, operation: {
                        try await ocrSelector.matchCandidate(
                            windowID: CGWindowID(candidate.windowId),
                            bounds: candidate.bounds,
                            hints: context.ocrHints
                        )
                    }) else { return nil }
                    return MenuBarPopoverResolver.OCRMatch(
                        captureResult: match.captureResult,
                        bounds: match.bounds
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    return nil
                }
            }
        } else {
            nil
        }

        let allowAreaFallback = allowOCR && !target.hasOwner
        let areaOCR: MenuBarPopoverResolver.AreaOCR? = if allowAreaFallback {
            { preferredX, hints in
                do {
                    guard let match = try await ocrSelector.matchArea(
                        preferredX: preferredX,
                        hints: hints
                    ) else { return nil }
                    return MenuBarPopoverResolver.OCRMatch(
                        captureResult: match.captureResult,
                        bounds: match.bounds
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    return nil
                }
            }
        } else {
            nil
        }

        var firstPoll = true
        let deadline = self.now().advanced(by: .seconds(timeout))
        while self.now() < deadline {
            try Task.checkCancellation()
            let screens = firstPoll ? initialScreens : self.services.screens.listScreens()
            firstPoll = false
            let snapshot = self.popoverSnapshot(screens, context.ownerPID)

            let candidates = snapshot.candidates.filter { target.matchesPopover($0) }
            if candidates.isEmpty {
                try await self.sleep(.milliseconds(100))
                continue
            }

            let options = MenuBarPopoverResolver.ResolutionOptions(
                allowOCR: allowOCR,
                allowAreaFallback: allowAreaFallback,
                candidateOCR: candidateOCR,
                areaOCR: areaOCR
            )
            if let resolution = try await MenuBarPopoverResolver.resolve(
                candidates: candidates,
                windowInfoById: snapshot.windowInfoByID,
                context: context,
                options: options
            ), target.hasOwner || resolution.reason == .ocr || resolution.reason == .ocrArea {
                return resolution
            }

            try await self.sleep(.milliseconds(100))
        }

        return nil
    }
}
