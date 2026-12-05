import Foundation
import PeekabooFoundation
import Testing
@_spi(Bridge) @testable import PeekabooAutomationKit

/// Store behavior that only routed callers use. Every test owns a temporary coordination root.
@Suite(.serialized)
struct DesktopLockRouteStoreTests {
    private static let first = DesktopLockSession(processIdentifier: 4001, processStartIdentity: 11)
    private static let second = DesktopLockSession(processIdentifier: 4002, processStartIdentity: 22)

    @Test
    func `a held dispatch admission keeps only its own session from being granted until it ends`() async throws {
        let root = TemporaryRoot()
        defer { root.remove() }
        let store = root.store()
        let admission = try await store.desktopLockAdmission(session: Self.first)

        let hold = try await store.holdDesktopLockAdmission(admission)

        #expect(try await store.acquireDesktopLock(session: Self.first, ttlSeconds: 60) == .busy(.draining))
        #expect(root.pendingCount == 0)
        // Another session is not delayed: the executing host refuses the held call past a foreign grant.
        let foreign = try #require(try await store.acquireDesktopLock(session: Self.second, ttlSeconds: 60).grant)
        try await store.releaseDesktopLock(session: Self.second, token: foreign.token)

        store.endDesktopLockDispatchHold(hold)
        #expect(try await store.acquireDesktopLock(session: Self.first, ttlSeconds: 60).grant != nil)
    }

    @Test(arguments: [true, false])
    func `a dispatch admission is not held once the lease differs from the one observed`(sameSession: Bool)
        async throws
    {
        let root = TemporaryRoot()
        defer { root.remove() }
        let store = root.store()
        let admission = try await store.desktopLockAdmission(session: Self.first)
        let holder = sameSession ? Self.first : Self.second
        let grant = try #require(try await store.acquireDesktopLock(session: holder, ttlSeconds: 60).grant)

        do {
            _ = try await store.holdDesktopLockAdmission(admission)
            Issue.record("Expected the stale admission to be refused")
        } catch let error as DesktopLockError {
            #expect(error.lockStateName == (sameSession ? "lease_changed" : "held_by_other"))
        }

        try await store.releaseDesktopLock(session: holder, token: grant.token)
        #expect(try await store.acquireDesktopLock(session: Self.first, ttlSeconds: 60).grant != nil)
    }

    @Test
    func `held pointer terminal cleanup passes a foreign lease and still drains later grants`() async throws {
        let root = TemporaryRoot()
        defer { root.remove() }
        let store = root.store()
        let grant = try #require(try await store.acquireDesktopLock(session: Self.first, ttlSeconds: 60).grant)
        await #expect(throws: DesktopLockError.self) {
            _ = try await store.beginMutationCancellable()
        }

        let cleanup = try await store.beginHeldPointerTerminalCleanup()

        #expect(root.pendingCount == 1)
        try await store.releaseDesktopLock(session: Self.first, token: grant.token)
        #expect(try await store.acquireDesktopLock(session: Self.second, ttlSeconds: 60) == .busy(.draining))
        try store.completeMutation(cleanup)
        #expect(try await store.acquireDesktopLock(session: Self.second, ttlSeconds: 60).grant != nil)
    }

    @Test
    func `only the default per user coordination root counts as shared`() {
        let root = TemporaryRoot()
        defer { root.remove() }

        #expect(DesktopMutationWatermarkStore().usesSharedCoordinationDirectory)
        #expect(!root.store().usesSharedCoordinationDirectory)
    }

    @Test
    func `a lease change refusal tells the owner to send the call again`() {
        // Only the session that holds the new lease is refused this way, so waiting for a free desktop is wrong.
        let changed = DesktopLockError.leaseChanged.preDispatchRefusal(route: .local)
        let held = DesktopLockError.heldByAnotherSession(remaining: .seconds(5)).preDispatchRefusal(route: .local)

        #expect(changed.hint == "This session holds the desktop lock now. Send the call again.")
        #expect(held.hint?.contains("the desktop is free") == true)
    }

    @Test
    func `a refusal is a retry safe pre dispatch failure with a stable code`() {
        let errors: [(DesktopLockError, String)] = [
            (.heldByAnotherSession(remaining: .seconds(40)), "held_by_other"),
            (.leaseChanged, "lease_changed"),
            (.unreadableRecord(remaining: .seconds(5)), "unreadable"),
            (.unavailable(reason: "fixture"), "unavailable"),
        ]
        for (error, state) in errors {
            let failure = error.preDispatchRefusal(route: .bridge)

            #expect(failure.outcome.state == .refused)
            #expect(failure.outcome.dispatchState == .none)
            #expect(failure.outcome.retrySafety == .safe)
            #expect(failure.outcome.refusalReason == .targetUnavailable)
            #expect(failure.outcome.route == .bridge)
            #expect(DesktopLockError.refusalState(causeDescription: failure.causeDescription) == state)
        }
        #expect(DesktopLockError.refusalState(causeDescription: "unrelated") == nil)
        #expect(DesktopLockError.refusalState(causeDescription: nil) == nil)
    }
}

extension DesktopLockAcquisition {
    fileprivate var grant: DesktopLockGrant? {
        guard case let .granted(grant) = self else { return nil }
        return grant
    }
}

private struct TemporaryRoot {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("peekaboo-lock-route-\(UUID().uuidString)", isDirectory: true)

    func store() -> DesktopMutationWatermarkStore {
        DesktopMutationWatermarkStore(directoryURL: self.url)
    }

    var pendingCount: Int {
        let pending = self.url.appendingPathComponent("desktop-mutation-pending", isDirectory: true)
        return (try? FileManager.default.contentsOfDirectory(atPath: pending.path).count) ?? 0
    }

    func remove() {
        try? FileManager.default.removeItem(at: self.url)
    }
}
