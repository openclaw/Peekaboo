import Foundation
import PeekabooBridge
import PeekabooCore
import PeekabooFoundation

@MainActor
final class InteractionMutationTracker {
    /// Commands that take a barrier of their own use this store, so one runtime has one coordination directory.
    let desktopMutationWatermarkStore: DesktopMutationWatermarkStore
    /// This process generation, as the desktop lease knows it.
    private let desktopLockSession: DesktopLockSession?
    /// A remote-selected command also invalidates this user's local snapshots through a manager from here.
    let makeLocalSnapshotManager: () -> any SnapshotManagerProtocol
    private var pendingDesktopMutation: DesktopMutationWatermarkStore.PendingMutation?
    private var pendingConcurrentDesktopMutations: [UUID: DesktopMutationWatermarkStore.PendingMutation] = [:]
    private var concurrentMutationAcquisitionsInFlight: Set<UUID> = []
    private var durableMutationAcquisitionInFlight = false
    private var durableMutationLeaseCount = 0
    private(set) var mutationStartedAt: Date?
    private(set) var mutationSequence: UInt64 = 0
    private var successfulCompletionCutoff: Date?
    private var failedInvalidationCutoff: Date?
    private(set) var preservedSnapshotID: String?
    private(set) var preservedAt: Date?

    init(
        desktopMutationWatermarkStore: DesktopMutationWatermarkStore = DesktopMutationWatermarkStore(),
        desktopLockSession: DesktopLockSession? = .currentProcess(),
        makeLocalSnapshotManager: @escaping () -> any SnapshotManagerProtocol = {
            SnapshotManager(desktopMutationWatermarkStore: DesktopMutationWatermarkStore())
        }
    ) {
        self.desktopMutationWatermarkStore = desktopMutationWatermarkStore
        self.desktopLockSession = desktopLockSession
        self.makeLocalSnapshotManager = makeLocalSnapshotManager
    }

    /// Whether this process generation can be named as a lease owner.
    var identifiesDesktopLockSession: Bool {
        self.desktopLockSession != nil
    }

    /// Authority over the lease in the same store, and for the same session, that these barriers check.
    var desktopLockAuthority: MCPDesktopLockAuthority? {
        self.desktopLockSession.map {
            MCPDesktopLockAuthority(store: self.desktopMutationWatermarkStore, session: $0)
        }
    }

    func desktopLockAdmission() async throws -> DesktopLockAdmission {
        try await self.desktopMutationWatermarkStore.desktopLockAdmission(session: self.desktopLockSession)
    }

    /// For a call whose barrier the executing host takes. Pass `nil` for a call without an earlier observation.
    /// `blockingEveryGrant` is for a host that checks no lease, so grants to any session must wait for its reply.
    func holdDesktopLockAdmission(
        _ admission: DesktopLockAdmission?,
        blockingEveryGrant: Bool = false
    ) async throws -> DesktopLockDispatchHold {
        if let admission {
            return try await self.desktopMutationWatermarkStore.holdDesktopLockAdmission(
                admission,
                blockingEveryGrant: blockingEveryGrant
            )
        }
        let observed = try await self.desktopLockAdmission()
        return try await self.desktopMutationWatermarkStore.holdDesktopLockAdmission(
            observed,
            blockingEveryGrant: blockingEveryGrant
        )
    }

    func endDesktopLockDispatchHold(_ hold: DesktopLockDispatchHold) {
        self.desktopMutationWatermarkStore.endDesktopLockDispatchHold(hold)
    }

    private func installBarrier(
        at startedAt: Date,
        lockAdmission: DesktopLockAdmission?
    ) async throws -> DesktopMutationWatermarkStore.PendingMutation {
        guard let lockAdmission else {
            // Without an earlier observation the calling process is checked against the lease at the barrier.
            return try await self.desktopMutationWatermarkStore.beginMutationCancellable(at: startedAt)
        }
        return try await self.desktopMutationWatermarkStore.beginMutationCancellable(
            at: startedAt,
            lockAdmission: lockAdmission
        )
    }

    var hasFailedInvalidationAttempt: Bool {
        self.failedInvalidationCutoff != nil
    }

    var hasPendingDurableMutation: Bool {
        self.pendingDesktopMutation != nil
            || self.durableMutationAcquisitionInFlight
            || !self.pendingConcurrentDesktopMutations.isEmpty
            || !self.concurrentMutationAcquisitionsInFlight.isEmpty
    }

    @discardableResult
    func begin(
        at cutoff: Date = Date(),
        preservingSnapshotsCreatedAfterBoundary: Bool = false
    ) -> Date {
        if self.mutationSequence < UInt64.max {
            self.mutationSequence += 1
        }
        if let failedInvalidationCutoff, cutoff > failedInvalidationCutoff {
            self.failedInvalidationCutoff = nil
        }
        if self.mutationStartedAt == nil {
            self.mutationStartedAt = cutoff
        }
        if preservingSnapshotsCreatedAfterBoundary {
            self.successfulCompletionCutoff = max(self.successfulCompletionCutoff ?? cutoff, cutoff)
        } else {
            self.successfulCompletionCutoff = nil
        }
        self.preservedSnapshotID = nil
        self.preservedAt = nil
        return self.mutationStartedAt ?? cutoff
    }

    func preserveFreshObservation(
        snapshotId: String,
        startedAt: Date,
        preservedAt: Date,
        preservationAllowed: Bool = true
    ) {
        guard self.mutationStartedAt != nil else { return }
        guard preservationAllowed else {
            self.successfulCompletionCutoff = nil
            self.preservedSnapshotID = nil
            self.preservedAt = nil
            return
        }
        self.successfulCompletionCutoff = max(self.successfulCompletionCutoff ?? startedAt, startedAt)
        self.preservedSnapshotID = snapshotId
        self.preservedAt = preservedAt
    }

    @discardableResult
    func beginDurableMutation(
        at startedAt: Date = Date(),
        lockAdmission: DesktopLockAdmission? = nil
    ) async throws -> Bool {
        guard self.pendingDesktopMutation == nil else { return false }
        guard !self.durableMutationAcquisitionInFlight else {
            throw PeekabooError.operationError(message: "A previous local desktop mutation barrier is still pending")
        }
        self.durableMutationAcquisitionInFlight = true
        defer { self.durableMutationAcquisitionInFlight = false }
        self.pendingDesktopMutation = try await self.installBarrier(at: startedAt, lockAdmission: lockAdmission)
        self.durableMutationLeaseCount = 1
        return true
    }

    func retainDurableMutationLease(at startedAt: Date = Date()) async throws {
        if self.pendingDesktopMutation != nil {
            self.durableMutationLeaseCount += 1
            return
        }
        guard !self.durableMutationAcquisitionInFlight else {
            throw PeekabooError.operationError(
                message: "A previous local desktop mutation barrier is still pending"
            )
        }
        self.durableMutationAcquisitionInFlight = true
        defer { self.durableMutationAcquisitionInFlight = false }
        self.pendingDesktopMutation = try await self.desktopMutationWatermarkStore.beginMutationCancellable(
            at: startedAt
        )
        self.durableMutationLeaseCount = 1
    }

    func beginConcurrentDurableMutation(
        id: UUID,
        at startedAt: Date = Date(),
        lockAdmission: DesktopLockAdmission? = nil
    ) async throws {
        guard self.pendingConcurrentDesktopMutations[id] == nil,
              self.concurrentMutationAcquisitionsInFlight.insert(id).inserted
        else {
            throw PeekabooError.operationError(message: "Concurrent desktop mutation was prepared more than once")
        }
        defer { self.concurrentMutationAcquisitionsInFlight.remove(id) }
        self.pendingConcurrentDesktopMutations[id] = try await self.installBarrier(
            at: startedAt,
            lockAdmission: lockAdmission
        )
    }

    func completeConcurrentDurableMutation(
        id: UUID,
        through cutoff: Date
    ) throws -> DesktopMutationWatermarkStore.MutationCompletion? {
        guard let mutation = self.pendingConcurrentDesktopMutations[id] else { return nil }
        let completion = try self.desktopMutationWatermarkStore.completeMutation(mutation, through: cutoff)
        self.pendingConcurrentDesktopMutations.removeValue(forKey: id)
        return completion
    }

    func cancelConcurrentDurableMutation(id: UUID) throws {
        guard let mutation = self.pendingConcurrentDesktopMutations[id] else { return }
        try self.desktopMutationWatermarkStore.cancelMutation(mutation)
        self.pendingConcurrentDesktopMutations.removeValue(forKey: id)
    }

    func completeDurableMutation(
        through cutoff: Date
    ) throws -> DesktopMutationWatermarkStore.MutationCompletion? {
        guard let pendingDesktopMutation else { return nil }
        if self.durableMutationLeaseCount > 1 {
            self.durableMutationLeaseCount -= 1
            return nil
        }
        let completion = try self.desktopMutationWatermarkStore.completeMutation(
            pendingDesktopMutation,
            through: cutoff
        )
        self.pendingDesktopMutation = nil
        self.durableMutationLeaseCount = 0
        return completion
    }

    func cancelDurableMutation() throws {
        guard let pendingDesktopMutation else { return }
        if self.durableMutationLeaseCount > 1 {
            self.durableMutationLeaseCount -= 1
            return
        }
        try self.desktopMutationWatermarkStore.cancelMutation(pendingDesktopMutation)
        self.pendingDesktopMutation = nil
        self.durableMutationLeaseCount = 0
    }

    func withPendingDurableMutationVisible<T>(
        createdByCurrentCommand: Bool,
        operation: () async throws -> T
    ) async rethrows -> T {
        guard createdByCurrentCommand, let pendingDesktopMutation else {
            return try await operation()
        }
        return try await DesktopMutationWatermarkStore.withPendingMutationVisible(
            pendingDesktopMutation,
            operation: operation
        )
    }

    func invalidationCutoff(commandCompletedAt completion: Date, succeeded: Bool) -> Date? {
        guard self.mutationStartedAt != nil else { return nil }
        if let failedInvalidationCutoff {
            return failedInvalidationCutoff
        }
        if succeeded, let successfulCompletionCutoff {
            return successfulCompletionCutoff
        }
        return completion
    }

    func markInvalidationFailed(through cutoff: Date) {
        guard let mutationStartedAt, mutationStartedAt <= cutoff else { return }
        self.failedInvalidationCutoff = min(self.failedInvalidationCutoff ?? cutoff, cutoff)
    }

    func markInvalidated(through cutoff: Date) {
        guard let mutationStartedAt, mutationStartedAt <= cutoff else { return }
        self.mutationStartedAt = nil
        self.successfulCompletionCutoff = nil
        self.failedInvalidationCutoff = nil
        self.preservedSnapshotID = nil
        self.preservedAt = nil
    }

    /// Whether `error` is a refusal that proves its request dispatched nothing and is safe to retry.
    static func provesNothingWasDispatched(_ error: any Error) -> Bool {
        let metadata = actionErrorEnvelopeMetadata(for: error, isActionCommand: true)
        guard let outcome = metadata.outcome else { return false }
        return outcome.state == .refused && outcome.dispatchState == .none && outcome.retrySafety == .safe
            && metadata.retrySafe == true && metadata.mutationDispatched == false
    }

    func cancelUncommittedMutation(sequence: UInt64) {
        guard self.mutationSequence == sequence else { return }
        self.mutationStartedAt = nil
        self.successfulCompletionCutoff = nil
        self.failedInvalidationCutoff = nil
        self.preservedSnapshotID = nil
        self.preservedAt = nil
    }
}

/// The mutation mark one command makes ahead of its input. A refusal that proves nothing was dispatched takes it
/// back, so that command invalidates nobody's snapshots. An earlier owner's mark, a step that may already have changed
/// the desktop, and a failed or preserved boundary all keep it.
@MainActor
final class PreDispatchMutationMark {
    private let tracker: InteractionMutationTracker
    /// What the command's earlier steps, observation refreshes among them, reported they did.
    private let steps: CommandActionSequenceAccumulator?
    private let hadPriorMark: Bool
    private var isCommitted = false

    init(tracker: InteractionMutationTracker, steps: CommandActionSequenceAccumulator? = nil) {
        self.tracker = tracker
        self.steps = steps
        self.hadPriorMark = tracker.mutationStartedAt != nil
    }

    /// Call once a step that may have changed the desktop has run.
    func commit() {
        self.isCommitted = true
    }

    /// Call after a setup focus ran. Only a result that proves it dispatched nothing leaves the mark withdrawable.
    func commit(after setupFocus: UIAutomationActionResult<Void>) {
        if setupFocus.outcome?.dispatchState.mutationDispatched != false {
            self.commit()
        }
    }

    /// `beforeRefresh` of an observation refresh, which may change the desktop. What it did is judged by its report.
    func beginRefresh(at startedAt: Date) {
        self.tracker.begin(at: startedAt)
    }

    /// Call with the failure the command is about to report.
    func withdraw(refusedBy error: any Error) {
        guard !self.isCommitted,
              self.steps?.mutationDisposition.mutationDispatched != true,
              !self.hadPriorMark,
              self.tracker.mutationStartedAt != nil,
              !self.tracker.hasFailedInvalidationAttempt,
              self.tracker.preservedSnapshotID == nil,
              self.tracker.preservedAt == nil,
              InteractionMutationTracker.provesNothingWasDispatched(error)
        else { return }
        self.tracker.cancelUncommittedMutation(sequence: self.tracker.mutationSequence)
    }
}

@MainActor
extension InteractionObservationContext {
    @discardableResult
    func invalidateAfterMutation(
        using snapshots: any SnapshotManagerProtocol,
        through cutoff: Date = Date()
    ) async throws -> String? {
        guard source == .latest, let snapshotId else {
            return nil
        }

        guard try await snapshots.invalidateImplicitLatestSnapshot(through: cutoff) != nil else {
            return nil
        }
        return snapshotId
    }

    static func invalidateLatestSnapshot(
        using snapshots: any SnapshotManagerProtocol,
        through cutoff: Date = Date(),
        preserving snapshotId: String? = nil,
        preservedAt: Date? = nil
    ) async throws -> String? {
        try await snapshots.invalidateImplicitLatestSnapshot(
            through: cutoff,
            preserving: snapshotId,
            preservedAt: preservedAt
        )
    }
}

@MainActor
enum InteractionObservationInvalidator {
    struct MutationTargets {
        let snapshots: any SnapshotManagerProtocol
        let selectedRemoteSocketPath: String?
        let remoteSocketPaths: [String]
        let socketExists: (String) -> Bool
        let makeLocalSnapshotManager: () -> any SnapshotManagerProtocol
        let makeRemoteSnapshotManager: (String) async throws -> (any SnapshotManagerProtocol)?
        let mutationTracker: InteractionMutationTracker?

        init(
            snapshots: any SnapshotManagerProtocol,
            selectedRemoteSocketPath: String?,
            remoteSocketPaths: [String],
            socketExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
            makeLocalSnapshotManager: @escaping () -> any SnapshotManagerProtocol = {
                SnapshotManager(desktopMutationWatermarkStore: DesktopMutationWatermarkStore())
            },
            makeRemoteSnapshotManager: @escaping (String) async throws -> (any SnapshotManagerProtocol)? = {
                try await InteractionObservationInvalidator.makeRemoteSnapshotManager(socketPath: $0)
            },
            mutationTracker: InteractionMutationTracker? = nil
        ) {
            self.snapshots = snapshots
            self.selectedRemoteSocketPath = selectedRemoteSocketPath
            self.remoteSocketPaths = remoteSocketPaths
            self.socketExists = socketExists
            self.makeLocalSnapshotManager = makeLocalSnapshotManager
            self.makeRemoteSnapshotManager = makeRemoteSnapshotManager
            self.mutationTracker = mutationTracker
        }
    }

    @discardableResult
    static func invalidateAfterClickMutation(
        targets: MutationTargets,
        logger: Logger,
        reason: String,
        through cutoff: Date = Date()
    ) async -> Bool {
        await self.invalidateAfterMutation(
            targets: targets,
            logger: logger,
            reason: reason,
            through: cutoff
        )
    }

    @discardableResult
    static func invalidateAfterMutation(
        targets: MutationTargets,
        logger: Logger,
        reason: String,
        through cutoff: Date = Date(),
        preserving snapshotId: String? = nil,
        preservedAt: Date? = nil
    ) async -> Bool {
        let succeeded = await invalidateLatestSnapshotsAcrossKnownHosts(
            using: targets.snapshots,
            selectedRemoteSocketPath: targets.selectedRemoteSocketPath,
            remoteSocketPaths: targets.remoteSocketPaths,
            logger: logger,
            reason: reason,
            through: cutoff,
            preserving: snapshotId,
            preservedAt: preservedAt,
            logFailures: targets.mutationTracker?.mutationStartedAt == nil,
            socketExists: targets.socketExists,
            makeLocalSnapshotManager: targets.makeLocalSnapshotManager,
            makeRemoteSnapshotManager: targets.makeRemoteSnapshotManager
        )
        if succeeded {
            targets.mutationTracker?.markInvalidated(through: cutoff)
        } else {
            targets.mutationTracker?.markInvalidationFailed(through: cutoff)
        }
        return succeeded
    }

    @discardableResult
    static func invalidateLatestSnapshotsAcrossKnownHosts(
        using snapshots: any SnapshotManagerProtocol,
        selectedRemoteSocketPath: String?,
        remoteSocketPaths: [String],
        logger: Logger,
        reason: String,
        through cutoff: Date = Date(),
        preserving snapshotId: String? = nil,
        preservedAt: Date? = nil,
        logFailures: Bool = true,
        socketExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        makeLocalSnapshotManager: () -> any SnapshotManagerProtocol = {
            SnapshotManager(desktopMutationWatermarkStore: DesktopMutationWatermarkStore())
        },
        makeRemoteSnapshotManager: (String) async throws -> (any SnapshotManagerProtocol)? = {
            try await InteractionObservationInvalidator.makeRemoteSnapshotManager(socketPath: $0)
        }
    ) async -> Bool {
        var requiredManagers: [any SnapshotManagerProtocol] = [snapshots]
        let selectedPath = selectedRemoteSocketPath.map { NSString(string: $0).standardizingPath }
        if selectedPath != nil {
            requiredManagers.append(makeLocalSnapshotManager())
        }

        let requiredSucceeded = await self.invalidateLatestSnapshots(
            using: requiredManagers,
            logger: logger,
            reason: reason,
            through: cutoff,
            preserving: snapshotId,
            preservedAt: preservedAt,
            logFailures: logFailures
        )

        var alternateManagers: [(path: String, manager: any SnapshotManagerProtocol)] = []
        var seenPaths = Set<String>()
        for rawPath in remoteSocketPaths {
            let path = NSString(string: rawPath).standardizingPath
            guard !path.isEmpty,
                  path != selectedPath,
                  seenPaths.insert(path).inserted,
                  socketExists(path)
            else { continue }
            do {
                if let manager = try await makeRemoteSnapshotManager(path) {
                    alternateManagers.append((path: path, manager: manager))
                }
            } catch {
                if self.isStaleSocketProbeFailure(
                    error,
                    socketPath: path,
                    socketExists: socketExists
                ) {
                    logger.debug(
                        "Skipping stale snapshot invalidation endpoint at \(path) after \(reason)"
                    )
                    continue
                }
                if logFailures {
                    logger.warn(
                        "Skipping unavailable alternate snapshot endpoint at \(path) after \(reason): " +
                            error.localizedDescription
                    )
                } else {
                    logger.debug(
                        "Skipping unavailable alternate snapshot endpoint at \(path) after \(reason): " +
                            error.localizedDescription
                    )
                }
            }
        }

        for alternate in alternateManagers {
            let succeeded = await self.invalidateLatestSnapshot(
                using: alternate.manager,
                logger: logger,
                reason: reason,
                through: cutoff,
                preserving: snapshotId,
                preservedAt: preservedAt,
                logFailures: false
            )
            if !succeeded {
                logger.debug(
                    "Skipping unavailable alternate snapshot endpoint at \(alternate.path) after \(reason)"
                )
            }
        }
        return requiredSucceeded
    }

    private static func isStaleSocketProbeFailure(
        _ error: any Error,
        socketPath: String,
        socketExists: (String) -> Bool
    ) -> Bool {
        guard socketExists(socketPath) else {
            return true
        }
        guard let posixError = error as? POSIXError else {
            return false
        }
        return switch posixError.code {
        case .ECONNREFUSED, .ENOENT, .ENOTSOCK:
            true
        default:
            false
        }
    }

    private static func makeRemoteSnapshotManager(
        socketPath: String
    ) async throws -> (any SnapshotManagerProtocol)? {
        let identity = PeekabooBridgeClientIdentity(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            teamIdentifier: nil,
            processIdentifier: getpid(),
            hostname: Host.current().name
        )
        let (client, handshake): (PeekabooBridgeClient, PeekabooBridgeHandshakeResponse) =
            try await self.retryBridgeTimeout { timeoutSec in
                let client = PeekabooBridgeClient(socketPath: socketPath, requestTimeoutSec: timeoutSec)
                let handshake = try await client.handshake(client: identity, requestedHost: nil)
                return (client, handshake)
            }
        guard BridgeCapabilityPolicy.supportsImplicitSnapshotInvalidation(for: handshake) else {
            return nil
        }
        return RemoteSnapshotManager(
            client: client,
            supportsImplicitLatestSnapshotInvalidation: true,
            supportsSnapshotMutationLeases: BridgeCapabilityPolicy.supportsSnapshotMutationLeases(for: handshake),
            desktopMutationWatermarkStore: DesktopMutationWatermarkStore()
        )
    }

    static func retryBridgeTimeout<T>(
        operation: (TimeInterval) async throws -> T
    ) async throws -> T {
        do {
            return try await operation(1)
        } catch {
            let isTimeout = (error as? POSIXError)?.code == .ETIMEDOUT ||
                (error as? PeekabooBridgeErrorEnvelope)?.code == .timeout
            guard isTimeout else { throw error }

            // A busy local host can accept the connection before its handler is scheduled.
            return try await operation(2)
        }
    }

    @discardableResult
    static func invalidateLatestSnapshots(
        using snapshotManagers: [any SnapshotManagerProtocol],
        logger: Logger,
        reason: String,
        through cutoff: Date = Date(),
        preserving snapshotId: String? = nil,
        preservedAt: Date? = nil,
        logFailures: Bool = true
    ) async -> Bool {
        var succeeded = true
        for snapshots in snapshotManagers {
            guard await self.invalidateLatestSnapshot(
                using: snapshots,
                logger: logger,
                reason: reason,
                through: cutoff,
                preserving: snapshotId,
                preservedAt: preservedAt,
                logFailures: logFailures
            ) else {
                succeeded = false
                continue
            }
        }
        return succeeded
    }

    static func invalidateAfterMutation(
        _ observation: InteractionObservationContext,
        snapshots: any SnapshotManagerProtocol,
        logger: Logger,
        reason: String,
        through cutoff: Date = Date()
    ) async {
        do {
            if let invalidatedSnapshotId = try await observation.invalidateAfterMutation(
                using: snapshots,
                through: cutoff
            ) {
                logger.debug(
                    "Invalidated implicit latest snapshot '\(invalidatedSnapshotId)' after \(reason)"
                )
            }
        } catch {
            logger.warn(
                "Failed to invalidate implicit latest snapshot after \(reason): \(error.localizedDescription)"
            )
        }
    }

    static func invalidateAfterMutationOrLatest(
        _ observation: InteractionObservationContext,
        snapshots: any SnapshotManagerProtocol,
        logger: Logger,
        reason: String,
        through cutoff: Date = Date()
    ) async {
        switch observation.source {
        case .explicit:
            return
        case .latest:
            await self.invalidateAfterMutation(
                observation,
                snapshots: snapshots,
                logger: logger,
                reason: reason,
                through: cutoff
            )
        case .none:
            await self.invalidateLatestSnapshot(
                using: snapshots,
                logger: logger,
                reason: reason,
                through: cutoff
            )
        }
    }

    @discardableResult
    static func invalidateLatestSnapshot(
        using snapshots: any SnapshotManagerProtocol,
        logger: Logger,
        reason: String,
        through cutoff: Date = Date(),
        preserving snapshotId: String? = nil,
        preservedAt: Date? = nil,
        logFailures: Bool = true
    ) async -> Bool {
        do {
            if let invalidatedSnapshotId = try await InteractionObservationContext.invalidateLatestSnapshot(
                using: snapshots,
                through: cutoff,
                preserving: snapshotId,
                preservedAt: preservedAt
            ) {
                logger.debug(
                    "Invalidated implicit latest snapshot '\(invalidatedSnapshotId)' after \(reason)"
                )
            }
            return true
        } catch {
            if logFailures {
                logger.warn(
                    "Failed to invalidate latest snapshot after \(reason): \(error.localizedDescription)"
                )
            }
            return false
        }
    }
}

@MainActor
extension CommandRuntime {
    func withCaptureFocusMutation(
        _ operation: () async throws -> Void
    ) async rethrows {
        let mark = PreDispatchMutationMark(tracker: self.interactionMutationTracker)
        self.beginInteractionMutation()
        do {
            try await operation()
        } catch {
            mark.withdraw(refusedBy: error)
            throw error
        }
        self.beginInteractionMutation(preservingSnapshotsCreatedAfterBoundary: true)
    }

    @discardableResult
    func beginInteractionMutation(
        at cutoff: Date = Date(),
        preservingSnapshotsCreatedAfterBoundary: Bool = false
    ) -> Date {
        interactionMutationTracker.begin(
            at: cutoff,
            preservingSnapshotsCreatedAfterBoundary: preservingSnapshotsCreatedAfterBoundary
        )
    }

    func preserveFreshObservation(
        snapshotId: String,
        startedAt: Date,
        preservedAt: Date,
        preservationAllowed: Bool = true
    ) {
        interactionMutationTracker.preserveFreshObservation(
            snapshotId: snapshotId,
            startedAt: startedAt,
            preservedAt: preservedAt,
            preservationAllowed: preservationAllowed
        )
    }

    var interactionMutationTargets: InteractionObservationInvalidator.MutationTargets {
        .init(
            snapshots: services.snapshots,
            selectedRemoteSocketPath: selectedRemoteSocketPath,
            remoteSocketPaths: snapshotInvalidationRemoteSocketPaths,
            makeLocalSnapshotManager: interactionMutationTracker.makeLocalSnapshotManager,
            mutationTracker: interactionMutationTracker
        )
    }

    var toolSnapshotMutationCoordinator: any MCPToolSnapshotMutationCoordinating {
        RuntimeMCPToolSnapshotMutationCoordinator(
            targets: .init(
                snapshots: services.snapshots,
                selectedRemoteSocketPath: selectedRemoteSocketPath,
                remoteSocketPaths: snapshotInvalidationRemoteSocketPaths,
                makeLocalSnapshotManager: interactionMutationTracker.makeLocalSnapshotManager
            ),
            logger: logger,
            mutationTracker: interactionMutationTracker,
            hostAdmitsDesktopLock: (services as? RemotePeekabooServices)?.supportsDesktopLockAdmission == true
        )
    }
}

@MainActor
private final class RuntimeMCPToolSnapshotMutationCoordinator: MCPToolSnapshotMutationCoordinating {
    private struct TrackingReceipt {
        let boundaryStartedAt: Date
    }

    private let targets: InteractionObservationInvalidator.MutationTargets
    private let logger: Logger
    private let mutationTracker: InteractionMutationTracker
    private let hasRemoteSelection: Bool
    private let hostAdmitsDesktopLock: Bool
    private var preparedLocalMutationIDs: Set<UUID> = []
    private var preparedConcurrentMutationIDs: Set<UUID> = []
    private var desktopLockDispatchHolds: [UUID: DesktopLockDispatchHold] = [:]
    private var completedPreparedMutationIDs: Set<UUID> = []
    private var trackingReceipts: [UUID: TrackingReceipt] = [:]
    private var latestPreparedSequenceByBoundary: [Date: UInt64] = [:]
    private var committedBoundaries: Set<Date> = []

    init(
        targets: InteractionObservationInvalidator.MutationTargets,
        logger: Logger,
        mutationTracker: InteractionMutationTracker,
        hostAdmitsDesktopLock: Bool
    ) {
        self.targets = targets
        self.logger = logger
        self.mutationTracker = mutationTracker
        self.hostAdmitsDesktopLock = hostAdmitsDesktopLock
        self.hasRemoteSelection = targets.selectedRemoteSocketPath != nil
    }

    func captureDesktopLockAdmission() async throws -> DesktopLockAdmission? {
        try await self.mutationTracker.desktopLockAdmission()
    }

    func prepareMutation(_ scope: MCPToolSnapshotMutationScope) async throws {
        try await self.prepareMutation(scope, durableBarrier: .exclusive)
    }

    func reserveDesktopLock() async throws -> @MainActor @Sendable () -> Void {
        let hold = try await self.mutationTracker.holdDesktopLockAdmission(nil, blockingEveryGrant: true)
        let tracker = self.mutationTracker
        return { tracker.endDesktopLockDispatchHold(hold) }
    }

    func prepareConcurrentMutation(_ scope: MCPToolSnapshotMutationScope) async throws {
        try await self.prepareMutation(scope, durableBarrier: .concurrent)
    }

    private enum DurableBarrierMode {
        case exclusive
        case concurrent
    }

    private func prepareMutation(
        _ scope: MCPToolSnapshotMutationScope,
        durableBarrier: DurableBarrierMode
    ) async throws {
        guard scope.effect != .freshObservation else { return }
        // A request that cannot act takes no barrier, whose record a lease would refuse and which would hide the
        // lock holder's observations. Its snapshot accounting below is the same.
        if scope.requiresDesktopLock {
            try await self.takeBarrier(for: scope, durableBarrier: durableBarrier)
        }
        self.mutationTracker.begin(
            at: scope.startedAt,
            preservingSnapshotsCreatedAfterBoundary: scope.effect == .mutationProducingFreshObservation
        )
        let boundaryStartedAt = self.mutationTracker.mutationStartedAt ?? scope.startedAt
        self.latestPreparedSequenceByBoundary[boundaryStartedAt] = self.mutationTracker.mutationSequence
        self.trackingReceipts[scope.id] = TrackingReceipt(
            boundaryStartedAt: boundaryStartedAt
        )
    }

    private func takeBarrier(
        for scope: MCPToolSnapshotMutationScope,
        durableBarrier: DurableBarrierMode
    ) async throws {
        let needsCallerBarrier = !self.hasRemoteSelection || scope.effect != .mutationProducingFreshObservation
        if needsCallerBarrier {
            switch durableBarrier {
            case .exclusive:
                guard try await self.mutationTracker.beginDurableMutation(
                    at: scope.startedAt,
                    lockAdmission: scope.desktopLockAdmission
                ) else {
                    throw PeekabooError.operationError(
                        message: "A previous local desktop mutation barrier is still pending"
                    )
                }
                self.preparedLocalMutationIDs.insert(scope.id)
            case .concurrent:
                try await self.mutationTracker.beginConcurrentDurableMutation(
                    id: scope.id,
                    at: scope.startedAt,
                    lockAdmission: scope.desktopLockAdmission
                )
                self.preparedConcurrentMutationIDs.insert(scope.id)
            }
        } else {
            // The selected host takes this call's barrier. Until its response, this process gets no new lease that
            // the call could reach that barrier under. A host that checks no lease gets none granted to anyone; a
            // pending record here instead would make that host forbid preserving the observation it produces.
            self.desktopLockDispatchHolds[scope.id] = try await self.mutationTracker.holdDesktopLockAdmission(
                scope.desktopLockAdmission,
                blockingEveryGrant: !self.hostAdmitsDesktopLock
            )
        }
    }

    func completeMutationBarrier(
        _ scope: MCPToolSnapshotMutationScope
    ) throws -> MCPToolMutationBarrierCompletion? {
        let completion: DesktopMutationWatermarkStore.MutationCompletion?
        if self.preparedLocalMutationIDs.contains(scope.id) {
            completion = try self.mutationTracker.completeDurableMutation(
                through: scope.completedAt ?? Date()
            )
            self.preparedLocalMutationIDs.remove(scope.id)
        } else if self.preparedConcurrentMutationIDs.contains(scope.id) {
            completion = try self.mutationTracker.completeConcurrentDurableMutation(
                id: scope.id,
                through: scope.completedAt ?? Date()
            )
            self.preparedConcurrentMutationIDs.remove(scope.id)
        } else {
            return nil
        }
        self.completedPreparedMutationIDs.insert(scope.id)
        return completion.map {
            MCPToolMutationBarrierCompletion(
                cutoff: $0.cutoff,
                allowsObservationPreservation: $0.allowsObservationPreservation
            )
        }
    }

    @discardableResult
    func completeMutation(_ scope: MCPToolSnapshotMutationScope, succeeded: Bool) async -> Bool {
        self.endDesktopLockDispatchHold(scope.id)
        if let receipt = self.trackingReceipts.removeValue(forKey: scope.id) {
            self.committedBoundaries.insert(receipt.boundaryStartedAt)
        }
        let completedPreparedMutation = self.completedPreparedMutationIDs.remove(scope.id) != nil
        // `see` must observe publication failure before rendering its fresh snapshot.
        let defersToOuterCommandBarrier = !self.hasRemoteSelection &&
            scope.effect == .mutationProducingFreshObservation &&
            scope.toolName != "see" &&
            !completedPreparedMutation &&
            self.mutationTracker.hasPendingDurableMutation
        if defersToOuterCommandBarrier {
            if succeeded,
               let preservedSnapshotID = scope.preservedSnapshotID,
               let completedAt = scope.completedAt {
                self.mutationTracker.preserveFreshObservation(
                    snapshotId: preservedSnapshotID,
                    startedAt: scope.confirmedMutationCompletedAt ?? scope.startedAt,
                    preservedAt: completedAt
                )
            }
            return true
        }

        let sharedWatermark = self.targets.snapshots.effectiveImplicitLatestInvalidationWatermark
        let wantsPreservation = succeeded &&
            scope.effect == .mutationProducingFreshObservation &&
            scope.preservedSnapshotID != nil
        let preservationBoundary = scope.confirmedMutationCompletedAt ?? scope.startedAt
        let publicationAllowed = !wantsPreservation ||
            ((scope.observationPreservationAllowed ?? true) &&
                (sharedWatermark.map { $0 <= preservationBoundary } ?? true))
        let effectiveSucceeded = succeeded && publicationAllowed
        let requestedCutoff = scope.invalidationCutoff(succeeded: effectiveSucceeded)
        let cutoff = max(requestedCutoff, sharedWatermark ?? requestedCutoff)
        let preservedSnapshotID = effectiveSucceeded ? scope.preservedSnapshotID : nil
        if let preservedSnapshotID, let completedAt = scope.completedAt {
            self.mutationTracker.preserveFreshObservation(
                snapshotId: preservedSnapshotID,
                startedAt: cutoff,
                preservedAt: completedAt
            )
        }
        let invalidated = await InteractionObservationInvalidator.invalidateAfterMutation(
            targets: self.targets,
            logger: self.logger,
            reason: "\(scope.toolName) tool execution",
            through: cutoff,
            preserving: preservedSnapshotID,
            preservedAt: preservedSnapshotID == nil ? nil : scope.completedAt
        )
        if !invalidated {
            let retried = await InteractionObservationInvalidator.invalidateAfterMutation(
                targets: self.targets,
                logger: self.logger,
                reason: "\(scope.toolName) tool execution retry",
                through: cutoff,
                preserving: preservedSnapshotID,
                preservedAt: preservedSnapshotID == nil ? nil : scope.completedAt
            )
            let result = retried && (!succeeded || effectiveSucceeded)
            self.pruneInactiveBoundaryState()
            return result
        }
        let result = !succeeded || effectiveSucceeded
        self.pruneInactiveBoundaryState()
        return result
    }

    func cancelMutation(_ scope: MCPToolSnapshotMutationScope) async -> Bool {
        self.endDesktopLockDispatchHold(scope.id)
        do {
            if self.preparedLocalMutationIDs.contains(scope.id) {
                try self.mutationTracker.cancelDurableMutation()
                self.preparedLocalMutationIDs.remove(scope.id)
            }
            if self.preparedConcurrentMutationIDs.contains(scope.id) {
                try self.mutationTracker.cancelConcurrentDurableMutation(id: scope.id)
                self.preparedConcurrentMutationIDs.remove(scope.id)
            }
        } catch {
            return false
        }
        self.completedPreparedMutationIDs.remove(scope.id)
        if let receipt = self.trackingReceipts.removeValue(forKey: scope.id) {
            let boundary = receipt.boundaryStartedAt
            let hasActiveScope = self.trackingReceipts.values.contains { $0.boundaryStartedAt == boundary }
            // This scope's durable lease was canceled above. Any lease still present belongs to an outer boundary and
            // must survive this leaf refusal.
            if !hasActiveScope,
               !self.committedBoundaries.contains(boundary),
               !self.mutationTracker.hasPendingDurableMutation,
               self.mutationTracker.mutationStartedAt == boundary,
               let latestSequence = self.latestPreparedSequenceByBoundary[boundary],
               self.mutationTracker.mutationSequence == latestSequence {
                self.mutationTracker.cancelUncommittedMutation(sequence: latestSequence)
            }
        }
        self.pruneInactiveBoundaryState()
        return true
    }

    private func endDesktopLockDispatchHold(_ id: UUID) {
        guard let hold = self.desktopLockDispatchHolds.removeValue(forKey: id) else { return }
        self.mutationTracker.endDesktopLockDispatchHold(hold)
    }

    private func pruneInactiveBoundaryState() {
        let activeBoundaries = Set(self.trackingReceipts.values.map(\.boundaryStartedAt))
        let currentBoundary = self.mutationTracker.mutationStartedAt
        self.latestPreparedSequenceByBoundary = self.latestPreparedSequenceByBoundary.filter { boundary, _ in
            activeBoundaries.contains(boundary) || boundary == currentBoundary
        }
        self.committedBoundaries = self.committedBoundaries.filter { boundary in
            activeBoundaries.contains(boundary) || boundary == currentBoundary
        }
    }
}
