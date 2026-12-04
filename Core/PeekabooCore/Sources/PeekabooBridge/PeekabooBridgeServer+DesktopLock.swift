import os.log
@_spi(Bridge) import PeekabooAutomationKit
import PeekabooFoundation

/// What the desktop mutation barrier checks for one request, fixed when the request arrives.
enum PeekabooBridgeDesktopMutationAdmission {
    /// The peer's lease identity and the lease observed before the request queued for a lane.
    case lease(DesktopLockAdmission)
    /// The terminal half of a held pointer this host records for the authenticated peer.
    case heldPointerTerminalCleanup
}

@MainActor
extension PeekabooBridgeServer {
    /// Only a host checking the store every default process shares can enforce a lease its clients take.
    static func updateDesktopLockCapability(
        to capabilities: inout Set<String>,
        store: DesktopMutationWatermarkStore?)
    {
        if store?.usesSharedCoordinationDirectory == true {
            capabilities.insert(PeekabooBridgeHostCapability.desktopLockAdmission)
        } else {
            capabilities.remove(PeekabooBridgeHostCapability.desktopLockAdmission)
        }
    }

    /// Call before the request queues. Returns `nil` for a request the desktop lock does not cover: one that neither
    /// changes the desktop nor disconnects the shared browser connection.
    func desktopMutationAdmission(
        for plan: PeekabooBridgeOperationResultSemantics.PeekabooBridgeRequestPlan,
        peer: PeekabooBridgePeer?) async throws -> PeekabooBridgeDesktopMutationAdmission?
    {
        guard plan.result.completion.mutatesDesktop || plan.request.operation == .browserDisconnect,
              let desktopMutationWatermarkStore
        else { return nil }
        let session = self.desktopLockSession(for: peer)
        if self.finishesRecordedHeldPointer(plan.request, session: session) {
            return .heldPointerTerminalCleanup
        }
        do {
            let observed = try await desktopMutationWatermarkStore.desktopLockAdmission(session: session)
            return .lease(observed)
        } catch let error as DesktopLockError {
            throw error.preDispatchRefusal(route: .bridge)
        } catch is CancellationError {
            throw PeekabooBridgeOperationResultSemantics.canonicalFailure(
                .init(code: .timeout, message: "Bridge request was cancelled before dispatch"),
                plan: plan,
                stage: .preDispatch(.requestCancelled))
        }
    }

    /// Runs a request whose contract takes no mutation barrier. An explicit disconnect of the shared browser
    /// connection is the one such request with an admission: it changes no desktop state but takes the browser from
    /// every session, so it is refused past another session's lock and holds back a grant while it runs. Its record is
    /// withdrawn without publishing a snapshot boundary. Automatic and owner cleanup do not arrive as this request.
    func withNonMutatingRequestAdmission(
        _ admission: PeekabooBridgeDesktopMutationAdmission?,
        operation: () async throws -> PeekabooBridgeHandledResponse) async throws -> PeekabooBridgeHandledResponse
    {
        guard let admission, let desktopMutationWatermarkStore else { return try await operation() }
        let barrier = try await self.beginDesktopMutation(
            admission,
            scope: .global,
            store: desktopMutationWatermarkStore)
        defer {
            do {
                try desktopMutationWatermarkStore.cancelMutation(barrier)
            } catch {
                self.logger.error(
                    "Failed to withdraw a browser disconnect barrier: \(error.localizedDescription, privacy: .private)")
            }
        }
        return try await operation()
    }

    /// Records the mutation as admitted, rechecking the lease in the same step.
    func beginDesktopMutation(
        _ admission: PeekabooBridgeDesktopMutationAdmission?,
        scope: DesktopOperationScope,
        store: DesktopMutationWatermarkStore) async throws -> DesktopMutationWatermarkStore.PendingMutation
    {
        do {
            return switch admission {
            case let .lease(lockAdmission)?:
                try await store.beginMutationCancellable(target: scope, lockAdmission: lockAdmission)
            case .heldPointerTerminalCleanup?:
                try await store.beginHeldPointerTerminalCleanup(target: scope)
            case nil:
                // Without a captured peer admission only the host itself is checked, which never owns a lease.
                try await store.beginMutationCancellable(target: scope)
            }
        } catch let error as DesktopLockError {
            throw error.preDispatchRefusal(route: .bridge)
        } catch {
            throw PeekabooBridgeErrorEnvelope(
                code: .internalError,
                message: "Could not establish the desktop mutation barrier; operation was not executed",
                details: error.localizedDescription)
        }
    }

    /// The lease identity of an authenticated peer: the process generation read from its kernel audit token, still
    /// current now. Anything else, including values a caller merely claims, owns no lease.
    private func desktopLockSession(for peer: PeekabooBridgePeer?) -> DesktopLockSession? {
        guard let identity = peer?.liveIdentity,
              identity.processIdentifier > 0,
              self.processStartIdentityProvider(identity.processIdentifier) == identity.processStartIdentity
        else { return nil }
        return DesktopLockSession(
            processIdentifier: identity.processIdentifier,
            processStartIdentity: identity.processStartIdentity)
    }

    /// A hold can outlive the request that began it, so a lease may be granted before its mouse-up arrives. Only the
    /// release, revocation, or disconnect of a hold this host records for the same authenticated generation qualifies.
    private func finishesRecordedHeldPointer(
        _ request: PeekabooBridgeRequest,
        session: DesktopLockSession?) -> Bool
    {
        guard let session else { return false }
        func recorded(_ owner: ExactWindowHeldPointerOwner) -> PeekabooBridgeHeldPointerOwnerBinding? {
            guard let binding = self.heldPointerBridgeOwners[owner],
                  binding.peerIdentity.processIdentifier == session.processIdentifier,
                  binding.peerIdentity.processStartIdentity == session.processStartIdentity
            else { return nil }
            return binding
        }
        switch request {
        case let .releaseExactWindowHeldPointer(payload), let .revokeExactWindowHeldPointer(payload):
            return recorded(payload.owner)?.activeReceipt == payload.receipt
        case let .disconnectExactWindowHeldPointerOwner(payload):
            let binding = recorded(payload.owner)
            return binding?.activeReceipt != nil || binding?.pendingBeginTarget != nil
        default:
            return false
        }
    }
}
