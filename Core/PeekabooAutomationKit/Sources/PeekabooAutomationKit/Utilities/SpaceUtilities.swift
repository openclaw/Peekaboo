// Private CGS calls need NSApplication initialized on the main thread.
// Window Space queries require Screen Recording; manipulation requires Accessibility.
import AppKit
@preconcurrency import CoreFoundation
import Foundation
import PeekabooFoundation

// MARK: - Space Management Service

@MainActor
public final class SpaceManagementService {
    private var _connection: CGSConnectionID?
    private let feedbackClient: any AutomationFeedbackClient

    private var connection: CGSConnectionID {
        if self._connection == nil {
            _ = NSApplication.shared

            self._connection = _CGSDefaultConnection()

            if self._connection == 0 {
                print("WARNING: Failed to get CGS connection")
            }
        }
        return self._connection!
    }

    public init(feedbackClient: any AutomationFeedbackClient = NoopAutomationFeedbackClient()) {
        self.feedbackClient = feedbackClient
        Task { @MainActor in
            self.feedbackClient.connect()
        }
    }

    // MARK: - Space Information

    /// Get information about all Spaces
    public func getAllSpaces() -> [SpaceInfo] {
        guard self.connection != 0 else {
            print("ERROR: Invalid CGS connection")
            return []
        }

        guard let spacesRef = CGSCopySpaces(connection, kCGSAllSpacesMask) else {
            print("ERROR: CGSCopySpaces returned nil")
            return []
        }

        let ids = (spacesRef as NSArray).compactMap(Self.spaceID(from:))
        return self.displayMapping(connection: self.connection).spaces(for: ids, metadata: self.spaceMetadata)
    }

    /// Get information about all Spaces organized by display
    public func getAllSpacesByDisplay() -> [CGDirectDisplayID: [SpaceInfo]] {
        guard self.connection != 0 else {
            print("ERROR: Invalid CGS connection")
            return [:]
        }

        return self.displayMapping(connection: self.connection).spacesByDisplay
    }

    /// Get the current active Space
    public func getCurrentSpace() -> SpaceInfo? {
        guard self.connection != 0 else {
            print("ERROR: Invalid CGS connection")
            return nil
        }

        let mapping = self.displayMapping(connection: self.connection)
        guard mapping.activeSpace != 0 else { return nil }
        return mapping.spaces(for: [mapping.activeSpace], metadata: self.spaceMetadata).first
    }

    /// Get Spaces that contain a specific window
    public func getSpacesForWindow(windowID: CGWindowID) -> [SpaceInfo] {
        guard self.connection != 0 else {
            print("ERROR: Invalid CGS connection")
            return []
        }

        let ids = self.spaceIDsForWindow(windowID)
        guard !ids.isEmpty else { return [] }
        return self.displayMapping(connection: self.connection).spaces(for: ids, metadata: self.spaceMetadata)
    }

    private func spaceIDsForWindow(_ windowID: CGWindowID) -> [CGSSpaceID] {
        guard self.connection != 0,
              let records = CGSCopySpacesForWindows(self.connection, kCGSAllSpacesMask, [windowID] as CFArray)
        else { return [] }
        return (records as NSArray).compactMap(Self.spaceID(from:))
    }

    private func destinationExists(_ id: CGSSpaceID) -> Bool {
        guard self.connection != 0,
              let records = CGSCopySpaces(self.connection, kCGSAllSpacesMask) else { return false }
        return (records as NSArray).contains { Self.spaceID(from: $0) == id }
    }

    nonisolated static func spaceID(from record: Any) -> CGSSpaceID? {
        let value: NSNumber? = if let fields = record as? [String: Any] {
            fields["ManagedSpaceID"] as? NSNumber ?? fields["id64"] as? NSNumber ?? fields["id"] as? NSNumber
        } else {
            record as? NSNumber
        }
        guard let value, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        return CGSSpaceID(exactly: value)
    }

    private func spaceMetadata(_ id: CGSSpaceID) -> (type: Int, name: String?, ownerPIDs: [Int]) {
        (
            CGSSpaceGetType(self.connection, id),
            CGSSpaceCopyName(self.connection, id) as String?,
            CGSSpaceCopyOwners(self.connection, id) as? [Int] ?? [])
    }

    // MARK: - Space Switching

    private static let switchDelivery = DesktopActionOutcome.Delivery(
        mechanism: .nativeFramework,
        mode: .foreground)

    /// Switch to a specific Space and return the canonical native dispatch outcome.
    public func switchToSpaceResult(_ spaceID: CGSSpaceID) async throws -> DesktopActionResult<Void> {
        let mapping = self.displayMapping(connection: self.connection)
        let route = try mapping.route(for: spaceID)
        if mapping.isActive(spaceID) {
            return DesktopActionResult(outcome: .confirmedNoChange())
        }

        try Task.checkCancellation()
        CGSManagedDisplaySetCurrentSpace(self.connection, route.identifier as CFString, spaceID)

        do {
            try await Task.sleep(for: .milliseconds(300))
        } catch {
            throw DesktopActionFailure.indeterminate(
                delivery: Self.switchDelivery,
                evidence: .completionUnknown,
                unitCount: .one,
                message: "Space switch was dispatched, but post-dispatch settling failed.",
                hint: "Observe the active Space before retrying; replaying may switch away from the intended desktop.",
                causeDescription: error.localizedDescription)
        }

        return DesktopActionResult(
            outcome: .dispatchedUnverified(
                delivery: Self.switchDelivery,
                evidence: .deliveryAccepted,
                unitCount: .one))
    }

    /// Switch to a specific Space
    public func switchToSpace(_ spaceID: CGSSpaceID) async throws {
        guard spaceID != 0 else { throw SpaceError.spaceNotFound(spaceID) }
        _ = try await self.switchToSpaceResult(spaceID)
    }

    /// Switch to the Space containing a specific window
    public func switchToWindowSpace(windowID: CGWindowID) async throws {
        let spaces = self.getSpacesForWindow(windowID: windowID)

        guard let targetSpace = spaces.first else {
            throw SpaceError.windowNotInAnySpace(windowID)
        }

        if targetSpace.isActive {
            return
        }

        try await self.switchToSpace(targetSpace.id)
    }

    /// Switch to the Space containing one generation-pinned exact window.
    public func switchToWindowSpaceResult(
        windowID: CGWindowID,
        expectedIdentity: WindowMutationIdentity) async throws -> UIAutomationActionResult<Void>
    {
        let connection = self.connection
        return try await SpaceWindowMutationDispatcher.switchToWindowSpace(
            windowID: windowID,
            expectedIdentity: expectedIdentity,
            backend: .init(
                destinationExists: self.destinationExists,
                validateIdentity: SystemIdentityResolver.validateWindowMutationIdentity,
                spaceIDsForWindow: { self.spaceIDsForWindow(windowID) },
                displayMapping: { self.displayMapping(connection: connection) },
                setCurrentSpace: { identifier, destination in
                    CGSManagedDisplaySetCurrentSpace(connection, identifier as CFString, destination)
                },
                settle: {
                    try await Task.sleep(for: .milliseconds(300))
                }))
    }

    // MARK: - Window Information

    /// Get the window level (z-order) for a window
    public func getWindowLevel(windowID: CGWindowID) -> Int32? {
        guard self.connection != 0 else {
            print("ERROR: Invalid CGS connection")
            return nil
        }

        var level: CGWindowLevel = 0
        let error = CGSGetWindowLevel(connection, windowID, &level)

        if error != .success {
            return nil
        }

        return level
    }

    // MARK: - Window Movement

    /// Move a window to a specific Space
    public func moveWindowToSpace(windowID: CGWindowID, spaceID: CGSSpaceID) throws {
        let windowArray = [windowID] as CFArray
        let spaceArray = [spaceID] as CFArray

        let currentSpaces = self.getSpacesForWindow(windowID: windowID)

        if !currentSpaces.isEmpty {
            let currentSpaceIDs = currentSpaces.map(\.id) as CFArray
            CGSRemoveWindowsFromSpaces(self.connection, windowArray, currentSpaceIDs)
        }

        CGSAddWindowsToSpaces(self.connection, windowArray, spaceArray)
    }

    /// Move one generation-pinned exact window to a specific Space.
    ///
    /// The destination is established and verified before prior memberships are removed, then the
    /// final exact membership is verified before this method reports a confirmed change.
    public func moveWindowToSpaceResult(
        windowID: CGWindowID,
        expectedIdentity: WindowMutationIdentity,
        spaceID: CGSSpaceID) throws -> UIAutomationActionResult<Void>
    {
        let connection = self.connection
        let windowArray = [windowID] as CFArray
        let targetSpaceArray = [spaceID] as CFArray

        return try SpaceWindowMutationDispatcher.moveWindow(
            windowID: windowID,
            expectedIdentity: expectedIdentity,
            targetSpaceID: spaceID,
            backend: .init(
                destinationExists: self.destinationExists,
                validateIdentity: SystemIdentityResolver.validateWindowMutationIdentity,
                spaceIDsForWindow: { self.spaceIDsForWindow(windowID) },
                removeWindows: { sourceSpaceIDs in
                    CGSRemoveWindowsFromSpaces(connection, windowArray, sourceSpaceIDs as CFArray)
                },
                addWindow: { _ in
                    CGSAddWindowsToSpaces(connection, windowArray, targetSpaceArray)
                }))
    }

    /// Move a window to the current Space
    public func moveWindowToCurrentSpace(windowID: CGWindowID) throws {
        guard let currentSpace = getCurrentSpace() else {
            throw SpaceError.failedToGetCurrentSpace
        }

        try self.moveWindowToSpace(windowID: windowID, spaceID: currentSpace.id)
    }

    /// Move one generation-pinned exact window to the current Space.
    public func moveWindowToCurrentSpaceResult(
        windowID: CGWindowID,
        expectedIdentity: WindowMutationIdentity) throws -> UIAutomationActionResult<Void>
    {
        guard let currentSpace = getCurrentSpace() else {
            throw DesktopActionFailure.preDispatchRefusal(
                reason: .targetUnavailable,
                message: "Could not resolve the current Space before moving the window.",
                hint: "Refresh the Space inventory before retrying.")
        }

        return try self.moveWindowToSpaceResult(
            windowID: windowID,
            expectedIdentity: expectedIdentity,
            spaceID: currentSpace.id)
    }
}
