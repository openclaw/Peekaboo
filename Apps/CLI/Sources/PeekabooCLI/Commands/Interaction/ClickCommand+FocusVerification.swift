import Foundation
import PeekabooCore
import PeekabooFoundation

struct FrontmostApplicationIdentity: Equatable {
    let name: String?
    let bundleIdentifier: String?
    let processIdentifier: Int32?

    init(
        name: String? = nil,
        bundleIdentifier: String? = nil,
        processIdentifier: Int32? = nil
    ) {
        self.name = name?.nilIfEmpty
        self.bundleIdentifier = bundleIdentifier?.nilIfEmpty
        self.processIdentifier = processIdentifier
    }

    init(application: ServiceApplicationInfo?) {
        self.init(
            name: application?.name,
            bundleIdentifier: application?.bundleIdentifier,
            processIdentifier: application?.processIdentifier
        )
    }

    var displayDescription: String {
        var components: [String] = []
        if let name = self.name {
            components.append("'\(name)'")
        }
        if let bundleIdentifier = self.bundleIdentifier {
            components.append(bundleIdentifier)
        }
        if let processIdentifier = self.processIdentifier {
            components.append("PID \(processIdentifier)")
        }
        if components.isEmpty {
            return "unknown application"
        }
        return components.joined(separator: " ")
    }
}

struct FocusedWindowIdentity: Equatable {
    let windowID: Int?
    let title: String?

    init(
        windowID: Int? = nil,
        title: String? = nil
    ) {
        self.windowID = windowID
        self.title = title?.nilIfEmpty
    }

    init(window: ServiceWindowInfo?) {
        self.init(
            windowID: window?.windowID,
            title: window?.title
        )
    }

    var displayDescription: String {
        var components: [String] = []
        if let title = self.title {
            components.append("'\(title)'")
        }
        if let windowID = self.windowID {
            components.append("window \(windowID)")
        }
        if components.isEmpty {
            return "unknown window"
        }
        return components.joined(separator: " ")
    }
}

enum CoordinateClickFocusVerifier {
    static func mismatchMessage(
        targetApp: String?,
        targetPID: Int32?,
        frontmost: FrontmostApplicationIdentity,
        targetWindowID: Int? = nil,
        targetWindowTitle: String? = nil,
        focusedWindow: FocusedWindowIdentity? = nil,
        lookupFailure: String? = nil
    ) -> String? {
        if let targetWindowID, lookupFailure != nil || focusedWindow?.windowID != targetWindowID {
            let targetDescription = self.targetDescription(
                targetApp: targetApp,
                targetPID: targetPID,
                targetWindowID: targetWindowID,
                targetWindowTitle: targetWindowTitle
            )
            let focusedWindowDescription = lookupFailure.map { "lookup failed: \($0)" }
                ?? focusedWindow?.displayDescription ?? "unknown window"
            let frontmostDescription = frontmost.displayDescription

            return """
            \(targetDescription) is not focused before the click. Focused window: \(
                focusedWindowDescription
            ). Currently frontmost: \(frontmostDescription).
            Check the target window and its focus before clicking again.
            """
        }

        let applicationMatches = if let targetPID {
            frontmost.processIdentifier == targetPID
        } else if let targetApp {
            self.matches(targetApp: targetApp, frontmost: frontmost)
        } else {
            true
        }
        guard !applicationMatches else {
            return nil
        }

        let targetDescription = self.targetDescription(targetApp: targetApp, targetPID: targetPID)
        let frontmostDescription = frontmost.displayDescription

        return """
        \(targetDescription) is not frontmost before the click. Currently frontmost: \(frontmostDescription).
        Check the target application and its focus before clicking again.
        """
    }

    private static func targetDescription(
        targetApp: String?,
        targetPID: Int32?,
        targetWindowID: Int? = nil,
        targetWindowTitle: String? = nil
    ) -> String {
        if let targetWindowID {
            if let targetWindowTitle {
                return "Target window \(targetWindowID) '\(targetWindowTitle)'"
            }
            return "Target window \(targetWindowID)"
        }
        if let targetPID {
            return "Target PID \(targetPID)"
        }
        if let targetApp {
            return "Target app '\(targetApp)'"
        }
        return "Target application"
    }

    private static func matches(targetApp: String, frontmost: FrontmostApplicationIdentity) -> Bool {
        let trimmedTarget = targetApp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else {
            return false
        }

        if let pid = self.parsePID(trimmedTarget) {
            return frontmost.processIdentifier == pid
        }

        if let bundleIdentifier = frontmost.bundleIdentifier,
           bundleIdentifier.caseInsensitiveCompare(trimmedTarget) == .orderedSame {
            return true
        }

        if let name = frontmost.name,
           name.caseInsensitiveCompare(trimmedTarget) == .orderedSame {
            return true
        }

        return false
    }

    private static func parsePID(_ identifier: String) -> Int32? {
        guard identifier.hasPrefix("PID:") else {
            return nil
        }
        return Int32(identifier.dropFirst(4))
    }
}

@available(macOS 14.0, *)
@MainActor
extension ClickCommand {
    func verifyForegroundClickFocus(
        targetApp: String?,
        targetPID: Int32?,
        selectedPID: Int32? = nil,
        targetWindowID: Int?,
        targetWindowTitle: String?
    ) async throws {
        guard targetApp != nil || targetPID != nil || selectedPID != nil || targetWindowID != nil else { return }
        let frontmostInfo = try await FocusFailurePolicy.optional {
            try await self.services.applications.getFrontmostApplication()
        }
        let frontmost = FrontmostApplicationIdentity(application: frontmostInfo)
        if let selectedPID, frontmost.processIdentifier != selectedPID {
            throw PeekabooError.clickFailed(
                "Selected PID \(selectedPID) is not frontmost. Currently frontmost: \(frontmost.displayDescription)."
            )
        }
        var focusedWindow: FocusedWindowIdentity?
        var lookupFailure: String?
        if targetWindowID != nil {
            do {
                focusedWindow = try await FocusedWindowIdentity(window: self.services.windows.getFocusedWindow())
            } catch {
                try FocusFailurePolicy.rethrowCancellation(error)
                lookupFailure = error.localizedDescription
            }
        }
        if let message = CoordinateClickFocusVerifier.mismatchMessage(
            targetApp: targetApp,
            targetPID: targetPID,
            frontmost: frontmost,
            targetWindowID: targetWindowID,
            targetWindowTitle: targetWindowTitle,
            focusedWindow: focusedWindow,
            lookupFailure: lookupFailure
        ) {
            self.outputLogger.warn(message)
            throw PeekabooError.clickFailed(message)
        }
        try Task.checkCancellation()
    }
}

extension String {
    fileprivate var nilIfEmpty: String? {
        self.isEmpty ? nil : self
    }
}
