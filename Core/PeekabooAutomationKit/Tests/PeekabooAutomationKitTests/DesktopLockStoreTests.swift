import CryptoKit
import Darwin
import Foundation
import os.lock
import Testing
@testable import PeekabooAutomationKit

/// Every test owns a temporary coordination root. Two store instances or two session values stand in for
/// independent server processes, and time only moves when a test or an injected sleep moves it.
@Suite(.serialized)
struct DesktopLockStoreTests {
    // MARK: - Grant, TTL, renewal, release

    @Test
    func `default acquire grants without waiting and another session is busy with the time remaining`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }

        let grant = try await fixture.grant(.first, ttlSeconds: 60)
        #expect(grant.remaining == .seconds(60))
        fixture.clock.advance(.seconds(20))

        let second = try await fixture.store().acquireDesktopLock(session: .second, ttlSeconds: 60)
        #expect(second == .busy(.heldByAnotherSession(remaining: .seconds(40))))
        #expect(fixture.clock.sleepCount == 0)
    }

    @Test
    func `acquiring an owned lease reports it as already held and keeps the generation`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let grant = try await fixture.grant(.first, ttlSeconds: 60)

        let again = try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 300, waitSeconds: 30)

        #expect(again == .alreadyHeld(remaining: .seconds(60)))
        #expect(try await fixture.store().desktopLockStatus(session: .first)
            == .heldBySelf(generation: grant.generation, remaining: .seconds(60), token: grant.token))
    }

    @Test(arguments: [1, 300])
    func `TTL accepts both bounds and expires exactly`(ttlSeconds: Int) async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        _ = try await fixture.grant(.first, ttlSeconds: ttlSeconds)

        fixture.clock.advance(.seconds(ttlSeconds) - .nanoseconds(1))
        #expect(try await fixture.store().desktopLockStatus(session: .second)
            == .heldByOther(remaining: .nanoseconds(1)))
        fixture.clock.advance(.nanoseconds(1))
        #expect(try await fixture.store().desktopLockStatus(session: .second) == .free)
    }

    @Test(arguments: [0, 301, -1, Int.max])
    func `TTL outside the bounds is rejected before any state is written`(ttlSeconds: Int) async throws {
        let fixture = Fixture()
        defer { fixture.remove() }

        await #expect(throws: DesktopLockError.invalidTTL(seconds: ttlSeconds)) {
            _ = try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: ttlSeconds)
        }
        await #expect(throws: DesktopLockError.invalidTTL(seconds: ttlSeconds)) {
            _ = try await fixture.store().renewDesktopLock(
                session: .first,
                token: DesktopLockToken(rawValue: "unused"),
                ttlSeconds: ttlSeconds)
        }
        #expect(!fixture.recordExists)
    }

    @Test(arguments: [-1, 31, Int.max])
    func `wait outside the bounds is rejected before any state is written`(waitSeconds: Int) async throws {
        let fixture = Fixture()
        defer { fixture.remove() }

        await #expect(throws: DesktopLockError.invalidWait(seconds: waitSeconds)) {
            _ = try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 1, waitSeconds: waitSeconds)
        }
        #expect(!fixture.recordExists)
    }

    @Test
    func `renew sets expiry from renewal time, may shorten, and keeps token and generation`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let grant = try await fixture.grant(.first, ttlSeconds: 100)
        fixture.clock.advance(.seconds(90))

        let extended = try await fixture.store().renewDesktopLock(session: .first, token: grant.token, ttlSeconds: 300)
        #expect(extended.remaining == .seconds(300))
        #expect(extended.generation == grant.generation)
        #expect(extended.token == grant.token)

        let shortened = try await fixture.store().renewDesktopLock(session: .first, token: grant.token, ttlSeconds: 2)
        #expect(shortened.remaining == .seconds(2))
        fixture.clock.advance(.seconds(2))
        await #expect(throws: DesktopLockError.notOwner) {
            _ = try await fixture.store().renewDesktopLock(session: .first, token: grant.token, ttlSeconds: 100)
        }
        #expect(try await fixture.store().desktopLockStatus(session: .first) == .free)
    }

    @Test
    func `release ends the lease early and the token is then dead`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let grant = try await fixture.grant(.first, ttlSeconds: 100)

        try await fixture.store().releaseDesktopLock(session: .first, token: grant.token)

        #expect(!fixture.recordExists)
        #expect(try await fixture.store().desktopLockStatus(session: .first) == .free)
        await #expect(throws: DesktopLockError.notOwner) {
            try await fixture.store().releaseDesktopLock(session: .first, token: grant.token)
        }
    }

    // MARK: - Ownership

    @Test
    func `forged token, foreign session, and stale process generation are refused identically`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let grant = try await fixture.grant(.first, ttlSeconds: 100)
        let before = try fixture.recordData()
        let attempts: [(DesktopLockSession, DesktopLockToken)] = [
            (.first, DesktopLockToken(rawValue: String(repeating: "0", count: 64))),
            (.first, DesktopLockToken(rawValue: "")),
            (.second, grant.token),
            (.restartedFirst, grant.token),
        ]

        for (session, token) in attempts {
            await #expect(throws: DesktopLockError.notOwner) {
                try await fixture.store().releaseDesktopLock(session: session, token: token)
            }
            await #expect(throws: DesktopLockError.notOwner) {
                _ = try await fixture.store().renewDesktopLock(session: session, token: token, ttlSeconds: 300)
            }
        }
        #expect(try fixture.recordData() == before)
    }

    @Test
    func `expired owner cannot renew or release its successor`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let old = try await fixture.grant(.first, ttlSeconds: 1)
        fixture.clock.advance(.seconds(1))
        let successor = try await fixture.grant(.second, ttlSeconds: 100)
        #expect(successor.generation != old.generation)
        #expect(successor.token != old.token)

        for session in [DesktopLockSession.first, .second] {
            await #expect(throws: DesktopLockError.notOwner) {
                try await fixture.store().releaseDesktopLock(session: session, token: old.token)
            }
        }
        #expect(try await fixture.store().desktopLockStatus(session: .first)
            == .heldByOther(remaining: .seconds(100)))
    }

    @Test
    func `status recovers a lost grant in the same process only`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let grant = try await fixture.grant(.first, ttlSeconds: 100)

        #expect(try await fixture.store().desktopLockStatus(session: .first)
            == .heldBySelf(generation: grant.generation, remaining: .seconds(100), token: grant.token))
        for other in [DesktopLockSession.second, .restartedFirst] {
            #expect(try await fixture.store().desktopLockStatus(session: other)
                == .heldByOther(remaining: .seconds(100)))
        }
        #expect(try await fixture.store().desktopLockStatus(session: nil)
            == .heldByOther(remaining: .seconds(100)))
    }

    @Test
    func `only the token digest reaches disk and descriptions are redacted`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let grant = try await fixture.grant(.first, ttlSeconds: 100)
        let status = try await fixture.store().desktopLockStatus(session: .first)
        let raw = grant.token.rawValue

        #expect(raw.count == 64)
        let isHex = raw.allSatisfy(\.isHexDigit)
        #expect(isHex)
        let record = try #require(String(data: fixture.recordData(), encoding: .utf8))
        #expect(!record.contains(raw))
        let digest = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(record.contains(digest))
        for text in [
            String(describing: grant), String(reflecting: grant), String(describing: status),
            String(reflecting: status), "\(grant.token)",
        ] {
            #expect(!text.contains(raw))
            #expect(!text.contains(digest))
        }
        var dumped = ""
        dump(status, to: &dumped)
        #expect(!dumped.contains(raw))
        #expect(try fixture.permissions(of: fixture.recordURL) == 0o600)
        #expect(try fixture.permissions(of: fixture.root) == 0o700)
    }

    // MARK: - Drain

    @Test
    func `zero wait reports draining while an admitted mutation is pending`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let mutation = try fixture.store().beginMutation()

        #expect(try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 60) == .busy(.draining))
        #expect(!fixture.recordExists)
        #expect(fixture.clock.sleepCount == 0)

        try fixture.store().completeMutation(mutation)
        _ = try await fixture.grant(.first, ttlSeconds: 60)
    }

    @Test
    func `waiting acquire is granted after the drain and the TTL starts at the grant`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let mutation = try fixture.store().beginMutation()
        fixture.clock.onSleep { [fixture] count in
            if count == 100 {
                try fixture.store().cancelMutation(mutation)
            }
        }

        let result = try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 1, waitSeconds: 30)

        let grant = try Fixture.requireGrant(result)
        #expect(grant.remaining == .seconds(1))
        #expect(fixture.clock.elapsed >= .seconds(1))
        #expect(try await fixture.store().desktopLockStatus(session: .second)
            == .heldByOther(remaining: .seconds(1)))
    }

    @Test
    func `a completion that fails to publish keeps draining until its owner process is gone`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let ownerGeneration = OSAllocatedUnfairLock<UInt64>(initialState: 7)
        let store = fixture.store(processStartIdentity: { _ in ownerGeneration.withLock { $0 } })
        let mutation = try store.beginMutation()
        try fixture.setPermissions(0o500, of: fixture.pendingDirectory)
        defer { try? fixture.setPermissions(0o700, of: fixture.pendingDirectory) }
        #expect(throws: (any Error).self) { try store.completeMutation(mutation) }

        let timedOut = try await store.acquireDesktopLock(session: .first, ttlSeconds: 60, waitSeconds: 2)
        #expect(timedOut == .timedOut(.draining))

        try fixture.setPermissions(0o700, of: fixture.pendingDirectory)
        ownerGeneration.withLock { $0 = 8 }
        _ = try await Fixture.requireGrant(store.acquireDesktopLock(session: .first, ttlSeconds: 60))
    }

    @Test
    func `a published completion drains even when its record cannot be removed`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let store = fixture.store(pendingRecordRemover: { _ in throw CocoaError(.fileWriteNoPermission) })
        let mutation = try store.beginMutation()
        try store.completeMutation(mutation)

        _ = try await Fixture.requireGrant(store.acquireDesktopLock(session: .first, ttlSeconds: 60))
    }

    @Test
    func `an unreadable pending directory is unavailable rather than drained`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        try fixture.store().cancelMutation(fixture.store().beginMutation())
        try fixture.setPermissions(0o000, of: fixture.pendingDirectory)
        defer { try? fixture.setPermissions(0o700, of: fixture.pendingDirectory) }

        await Fixture.expectUnavailable {
            _ = try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 60, waitSeconds: 5)
        }
        #expect(!fixture.recordExists)
    }

    // MARK: - Waiting

    @Test
    func `positive wait times out at its deadline and is distinct from busy`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        _ = try await fixture.grant(.first, ttlSeconds: 100)

        let result = try await fixture.store().acquireDesktopLock(session: .second, ttlSeconds: 60, waitSeconds: 5)

        #expect(result == .timedOut(.heldByAnotherSession(remaining: .seconds(95))))
        #expect(fixture.clock.elapsed == .seconds(5))
        #expect(fixture.clock.sleepCount > 1)
    }

    @Test
    func `owner renewals never move a waiter deadline`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let grant = try await fixture.grant(.first, ttlSeconds: 10)
        fixture.clock.onSleep { [fixture] _ in
            _ = try await fixture.store().renewDesktopLock(session: .first, token: grant.token, ttlSeconds: 10)
        }

        let result = try await fixture.store().acquireDesktopLock(session: .second, ttlSeconds: 60, waitSeconds: 30)

        guard case .timedOut(.heldByAnotherSession) = result else {
            Issue.record("Expected a timeout, got \(result)")
            return
        }
        #expect(fixture.clock.elapsed == .seconds(30))
    }

    @Test
    func `release wakes a waiter`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let grant = try await fixture.grant(.first, ttlSeconds: 300)
        fixture.clock.onSleep { [fixture] count in
            if count == 3 {
                try await fixture.store().releaseDesktopLock(session: .first, token: grant.token)
            }
        }

        let result = try await fixture.store().acquireDesktopLock(session: .second, ttlSeconds: 60, waitSeconds: 30)

        #expect(try Fixture.requireGrant(result).remaining == .seconds(60))
        #expect(fixture.clock.sleepCount == 3)
    }

    @Test
    func `expiry wakes a waiter at the expiry instant`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        _ = try await fixture.grant(.first, ttlSeconds: 2)
        fixture.clock.advance(.milliseconds(7))

        let result = try await fixture.store().acquireDesktopLock(session: .second, ttlSeconds: 60, waitSeconds: 30)

        _ = try Fixture.requireGrant(result)
        #expect(fixture.clock.elapsed == .seconds(2))
    }

    @Test
    func `a waiter that wakes past its deadline takes nothing even from a free desktop`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        _ = try await fixture.grant(.first, ttlSeconds: 10)
        fixture.clock.onSleep { [fixture] _ in
            fixture.clock.advance(.seconds(600))
        }

        let result = try await fixture.store().acquireDesktopLock(session: .second, ttlSeconds: 60, waitSeconds: 5)

        guard case .timedOut(.heldByAnotherSession) = result else {
            Issue.record("Expected a timeout, got \(result)")
            return
        }
        #expect(try await fixture.store().desktopLockStatus(session: .second) == .free)
    }

    @Test(arguments: [Duration.zero, .milliseconds(100)])
    func `a waiter blocked on the file lock near its deadline times out within what is left`(left: Duration)
        async throws
    {
        let fixture = Fixture()
        defer { fixture.remove() }
        _ = try await fixture.grant(.first, ttlSeconds: 100)
        let holder = OSAllocatedUnfairLock<Int32?>(initialState: nil)
        defer { _ = holder.withLock { $0 }.map { close($0) } }
        // After one 50 ms poll of the held lease, leave `left` on the deadline and contend the file lock.
        fixture.clock.onSleep { [fixture] _ in
            fixture.clock.advance(.milliseconds(950) - left)
            let descriptor = try fixture.holdFileLock()
            holder.withLock { $0 = descriptor }
        }
        let started = ContinuousClock.now

        let result = try await fixture.store().acquireDesktopLock(session: .second, ttlSeconds: 60, waitSeconds: 1)

        #expect(result == .timedOut(.heldByAnotherSession(remaining: .seconds(100))))
        // Real time spent on the file lock, which may not exceed `left` by anything near a second.
        #expect(ContinuousClock.now - started < .milliseconds(800))
    }

    @Test
    func `a waiter that never samples the lease is unavailable rather than timed out`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let holder = try fixture.holdFileLock()
        defer { close(holder) }

        await Fixture.expectUnavailable {
            _ = try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 60, waitSeconds: 1)
        }
        #expect(!fixture.recordExists)
    }

    @Test(.timeLimit(.minutes(1)))
    func `a deadline passed on the continuous clock ends a wait for a still contended file lock`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let holder = try fixture.holdFileLock()
        defer { close(holder) }
        let started = ContinuousClock.now
        // As across sleep: the continuous clock passes the deadline while the waiter's uptime barely moves.
        let wake = Task { [fixture] in
            try await Task.sleep(for: .milliseconds(100))
            fixture.clock.advance(.seconds(31))
        }

        await Fixture.expectUnavailable {
            _ = try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 60, waitSeconds: 30)
        }

        try await wake.value
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(!fixture.recordExists)
    }

    @Test(.timeLimit(.minutes(1)))
    func `cancellation ends a wait for a contended file lock before its deadline`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let holder = try fixture.holdFileLock()
        defer { close(holder) }
        let request = Task {
            try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 60, waitSeconds: 30)
        }
        try await Task.sleep(for: .milliseconds(100))

        request.cancel()

        await #expect(throws: CancellationError.self) { _ = try await request.value }
        #expect(!fixture.recordExists)
    }

    @Test
    func `zero wait still rides out a brief file lock`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let holder = try fixture.holdFileLock()
        let release = Task {
            defer { close(holder) }
            try await Task.sleep(for: .milliseconds(100))
        }

        _ = try await fixture.grant(.first, ttlSeconds: 60)
        try await release.value
    }

    @Test(arguments: [true, false])
    func `pruning that overruns the deadline inside the file lock grants nothing`(sampledBusy: Bool) async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        // The completer cannot remove its resolved record, so the acquirer prunes it, slowly.
        let completer = fixture.store(pendingRecordRemover: { _ in throw CocoaError(.fileWriteNoPermission) })
        let acquirer = fixture.store(pendingRecordRemover: { url in
            fixture.clock.advance(.seconds(600))
            try FileManager.default.removeItem(at: url)
        })
        let mutation = try completer.beginMutation()
        let acquire = { try await acquirer.acquireDesktopLock(session: .first, ttlSeconds: 60, waitSeconds: 5) }

        if sampledBusy {
            fixture.clock.onSleep { _ in try completer.completeMutation(mutation) }
            let result = try await acquire()
            #expect(result == .timedOut(.draining))
        } else {
            try completer.completeMutation(mutation)
            await Fixture.expectUnavailable { _ = try await acquire() }
        }

        #expect(fixture.clock.elapsed >= .seconds(600))
        #expect(!fixture.recordExists)
    }

    @Test
    func `simultaneous acquires on a free desktop have exactly one winner`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }

        let results = try await Self.race(count: 12, fixture: fixture, waitSeconds: 0)

        #expect(results.compactMap(\.grant).count == 1)
        #expect(results.count(where: { $0 == .busy(.heldByAnotherSession(remaining: .seconds(300))) }) == 11)
    }

    @Test
    func `several waiters on one expiring lease have exactly one winner`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        _ = try await fixture.grant(.first, ttlSeconds: 1)
        // All waiters advance one fake clock. Hold the first polls until each has sampled the lease, or the others
        // can run fake time past the deadline of a waiter that is still queued for the real file lock.
        fixture.clock.onSleep { [fixture] _ in
            while fixture.clock.sleepCount < 6 {
                try await Task.sleep(for: .milliseconds(1))
            }
        }

        let results = try await Self.race(count: 6, fixture: fixture, waitSeconds: 5)

        #expect(results.compactMap(\.grant).count == 1)
        #expect(results.count(where: \.isHeldTimeout) == 5)
    }

    // MARK: - Cancellation

    @Test
    func `an already cancelled acquire takes nothing`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let request = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 60)
        }

        await #expect(throws: CancellationError.self) { _ = try await request.value }
        #expect(!fixture.recordExists)
    }

    @Test
    func `cancellation between evaluation and commit takes nothing`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        // The first two reads precede the file lock; the third stamps the expiry, immediately before the commit.
        let reads = OSAllocatedUnfairLock(initialState: 0)
        fixture.clock.onRead {
            if reads.withLock({ $0 += 1; return $0 }) > 2 {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }

        let request = Task {
            try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 60)
        }

        await #expect(throws: CancellationError.self) { _ = try await request.value }
        #expect(!fixture.recordExists)
    }

    @Test
    func `a cancelled waiter does not claim the lease released at that moment`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let grant = try await fixture.grant(.first, ttlSeconds: 100)
        fixture.clock.onSleep { [fixture] _ in
            try await fixture.store().releaseDesktopLock(session: .first, token: grant.token)
            withUnsafeCurrentTask { $0?.cancel() }
        }

        let request = Task {
            try await fixture.store().acquireDesktopLock(session: .second, ttlSeconds: 60, waitSeconds: 30)
        }

        await #expect(throws: CancellationError.self) { _ = try await request.value }
        #expect(!fixture.recordExists)
    }

    @Test
    func `cancellation racing a grant either takes nothing or leaves it recoverable`() async throws {
        for _ in 0..<40 {
            let fixture = Fixture()
            defer { fixture.remove() }
            let request = Task {
                try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 60)
            }
            request.cancel()

            let outcome = await request.result
            let status = try await fixture.store().desktopLockStatus(session: .first)
            switch outcome {
            case let .success(result):
                let grant = try Fixture.requireGrant(result)
                #expect(status == .heldBySelf(
                    generation: grant.generation,
                    remaining: .seconds(60),
                    token: grant.token))
            case let .failure(error):
                #expect(error is CancellationError)
                #expect(status == .free)
            }
        }
    }

    // MARK: - Mutation admission

    @Test
    func `foreign and unauthenticated mutations are refused without a pending record`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        _ = try await fixture.grant(.first, ttlSeconds: 100)
        let refusal = DesktopLockError.heldByAnotherSession(remaining: .seconds(100))

        for session in [DesktopLockSession.second, .restartedFirst, nil] {
            await #expect(throws: refusal) {
                _ = try await fixture.store().desktopLockAdmission(session: session)
            }
        }
        // The default admission identity is the calling process, which does not own this lease.
        #expect(throws: refusal) { _ = try fixture.store().beginMutation() }
        await #expect(throws: refusal) { _ = try await fixture.store().beginMutationCancellable() }
        #expect(try fixture.pendingCount() == 0)
    }

    @Test
    func `a mutation queued before a foreign grant is refused at the barrier`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let queued = try await fixture.store().desktopLockAdmission(session: .second)
        let unauthenticated = try await fixture.store().desktopLockAdmission(session: nil)
        _ = try await fixture.grant(.first, ttlSeconds: 100)

        for admission in [queued, unauthenticated] {
            await #expect(throws: DesktopLockError.heldByAnotherSession(remaining: .seconds(100))) {
                _ = try await fixture.store().beginMutationCancellable(lockAdmission: admission)
            }
        }
        #expect(try fixture.pendingCount() == 0)
    }

    @Test
    func `the owner is admitted across renewal and after its lease ends`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let grant = try await fixture.grant(.first, ttlSeconds: 100)
        let queued = try await fixture.store().desktopLockAdmission(session: .first)

        _ = try await fixture.store().renewDesktopLock(session: .first, token: grant.token, ttlSeconds: 5)
        let renewed = try await fixture.store().beginMutationCancellable(lockAdmission: queued)
        try fixture.store().completeMutation(renewed)

        try await fixture.store().releaseDesktopLock(session: .first, token: grant.token)
        let unleased = try await fixture.store().beginMutationCancellable(lockAdmission: queued)
        try fixture.store().completeMutation(unleased)
        #expect(try fixture.pendingCount() == 0)
    }

    @Test
    func `a queued owner call cannot move to a different lease generation`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let beforeAnyLease = try await fixture.store().desktopLockAdmission(session: .first)
        let first = try await fixture.grant(.first, ttlSeconds: 100)
        let duringFirst = try await fixture.store().desktopLockAdmission(session: .first)
        await #expect(throws: DesktopLockError.leaseChanged) {
            _ = try await fixture.store().beginMutationCancellable(lockAdmission: beforeAnyLease)
        }

        try await fixture.store().releaseDesktopLock(session: .first, token: first.token)
        _ = try await fixture.grant(.first, ttlSeconds: 100)
        await #expect(throws: DesktopLockError.leaseChanged) {
            _ = try await fixture.store().beginMutationCancellable(lockAdmission: duringFirst)
        }
        #expect(try fixture.pendingCount() == 0)
    }

    @Test
    func `the owning process is admitted by default`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let current = try #require(DesktopLockSession.currentProcess())
        _ = try await fixture.grant(current, ttlSeconds: 100)

        let mutation = try await fixture.store().beginMutationCancellable()

        try fixture.store().completeMutation(mutation)
    }

    @Test
    func `racing grant and foreign admission never both succeed`() async throws {
        for _ in 0..<60 {
            let fixture = Fixture()
            defer { fixture.remove() }

            async let acquisition = fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 60)
            async let admission = Self.admits(fixture.store())
            let (result, admitted) = try await (acquisition, admission)

            if admitted {
                #expect(result == .busy(.draining))
                #expect(try fixture.pendingCount() == 1)
            } else {
                #expect(result.grant != nil)
                #expect(try fixture.pendingCount() == 0)
            }
        }
    }

    // MARK: - Boot session and clock

    @Test
    func `a lease from a previous boot is free and replaceable`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let old = try await fixture.grant(.first, ttlSeconds: 300)
        fixture.clock.reboot(as: "boot-B")

        #expect(try await fixture.store().desktopLockStatus(session: .first) == .free)
        await #expect(throws: DesktopLockError.notOwner) {
            _ = try await fixture.store().renewDesktopLock(session: .first, token: old.token, ttlSeconds: 300)
        }
        let mutation = try fixture.store().beginMutation()
        try fixture.store().completeMutation(mutation)
        _ = try await fixture.grant(.second, ttlSeconds: 1)
    }

    @Test(arguments: [true, false])
    func `a lease record is never bypassed without boot identity and clock`(loseBootIdentity: Bool) async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        _ = try await fixture.grant(.first, ttlSeconds: 300)
        let before = try fixture.recordData()
        if loseBootIdentity {
            fixture.clock.reboot(as: nil)
        } else {
            fixture.clock.stop()
        }

        await Fixture.expectUnavailable { _ = try await fixture.store().desktopLockStatus(session: .second) }
        await Fixture.expectUnavailable {
            _ = try await fixture.store().acquireDesktopLock(session: .second, ttlSeconds: 1, waitSeconds: 5)
        }
        await Fixture.expectUnavailable { _ = try await fixture.store().beginMutationCancellable() }
        #expect(try fixture.pendingCount() == 0)
        #expect(try fixture.recordData() == before)
    }

    @Test
    func `a missing record is ordinary even without boot identity and clock`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        fixture.clock.reboot(as: nil)
        fixture.clock.stop()

        #expect(try await fixture.store().desktopLockStatus(session: .first) == .free)
        _ = try await fixture.store().desktopLockAdmission(session: nil)
        let mutation = try await fixture.store().beginMutationCancellable()
        try fixture.store().completeMutation(mutation)
    }

    @Test
    func `system boot identity is a stable UUID and the clock is raw monotonic time`() throws {
        let environment = DesktopLockEnvironment.system
        let boot = try #require(environment.bootSessionIdentifier())
        #expect(UUID(uuidString: boot) != nil)
        #expect(environment.bootSessionIdentifier() == boot)

        // CLOCK_UPTIME_RAW is the same counter minus time asleep, so a sleep-inclusive clock never trails it.
        let awake = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let before = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        let sample = try #require(environment.continuousNanoseconds())
        let after = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        #expect(sample >= awake)
        #expect(sample >= before)
        #expect(sample <= after)
    }

    @Test
    func `the production environment grants and expires a real lease`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let store = DesktopMutationWatermarkStore(directoryURL: fixture.root)
        let session = try #require(DesktopLockSession.currentProcess())

        let grant = try await Fixture.requireGrant(store.acquireDesktopLock(session: session, ttlSeconds: 1))
        #expect(grant.remaining == .seconds(1))
        let waited = try await store.acquireDesktopLock(session: .second, ttlSeconds: 1, waitSeconds: 10)

        _ = try Fixture.requireGrant(waited)
    }

    // MARK: - Unreadable and unavailable records

    @Test(arguments: [
        "not-json",
        "",
        #"{"version":"2","bootSessionIdentifier":"boot-A","expiresAtNanoseconds":1}"#,
        #"{"version":0,"bootSessionIdentifier":"boot-A","expiresAtNanoseconds":1}"#,
        #"{"version":1,"bootSessionIdentifier":"boot-A"}"#,
        #"{"version":1,"bootSessionIdentifier":"boot-A","expiresAtNanoseconds":18446744073709551615}"#,
    ])
    func `an undecodable record is held without an owner for one maximum TTL`(contents: String) async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        try fixture.writeRecord(Data(contents.utf8))

        await #expect(throws: DesktopLockError.unreadableRecord(remaining: .seconds(300))) {
            _ = try await fixture.store().beginMutationCancellable()
        }
        fixture.clock.advance(.seconds(100))
        let remaining = Duration.seconds(200)
        await #expect(throws: DesktopLockError.unreadableRecord(remaining: remaining)) {
            _ = try await fixture.store().desktopLockStatus(session: .first)
        }
        await #expect(throws: DesktopLockError.unreadableRecord(remaining: remaining)) {
            try await fixture.store().releaseDesktopLock(session: .first, token: DesktopLockToken(rawValue: "x"))
        }
        #expect(try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 60)
            == .busy(.unreadableRecord(remaining: remaining)))
        #expect(try fixture.pendingCount() == 0)

        fixture.clock.advance(remaining)
        let mutation = try fixture.store().beginMutation()
        try fixture.store().completeMutation(mutation)
        _ = try await fixture.grant(.first, ttlSeconds: 60)
    }

    @Test
    func `a waiter outlasting an undecodable record is granted when the hold ends`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        try fixture.writeRecord(Data("not-json".utf8))
        _ = try? await fixture.store().desktopLockStatus(session: .first)
        fixture.clock.advance(.seconds(290))

        let result = try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 60, waitSeconds: 30)

        _ = try Fixture.requireGrant(result)
        #expect(fixture.clock.elapsed == .seconds(300))
    }

    @Test(arguments: UnsafeRecord.allCases)
    private func `a record that cannot be read safely stays untouched and unavailable`(kind: UnsafeRecord)
        async throws
    {
        let fixture = Fixture()
        defer { fixture.remove() }
        try fixture.writeRecord(Data("not-json".utf8))
        let target = fixture.root.appendingPathComponent("elsewhere")
        switch kind {
        case .directory:
            try FileManager.default.removeItem(at: fixture.recordURL)
            try FileManager.default.createDirectory(at: fixture.recordURL, withIntermediateDirectories: false)
        case .symbolicLink:
            try FileManager.default.moveItem(at: fixture.recordURL, to: target)
            try FileManager.default.createSymbolicLink(at: fixture.recordURL, withDestinationURL: target)
        case .noReadPermission:
            try fixture.setPermissions(0o000, of: fixture.recordURL)
        }

        await Fixture.expectUnavailable { _ = try await fixture.store().desktopLockStatus(session: .first) }
        await Fixture.expectUnavailable {
            _ = try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 1, waitSeconds: 5)
        }
        await Fixture.expectUnavailable { _ = try fixture.store().beginMutation() }
        #expect(try fixture.pendingCount() == 0)
        fixture.clock.advance(.seconds(3600))
        await Fixture.expectUnavailable { _ = try await fixture.store().beginMutationCancellable() }

        var info = stat()
        #expect(lstat(fixture.recordURL.path, &info) == 0)
        if kind == .symbolicLink {
            #expect(try Data(contentsOf: target) == Data("not-json".utf8))
        }
    }

    @Test
    func `a release that cannot remove the record leaves the lease held`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let grant = try await fixture.grant(.first, ttlSeconds: 100)
        #expect(chflags(fixture.recordURL.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { _ = chflags(fixture.recordURL.path, 0) }

        await Fixture.expectUnavailable {
            try await fixture.store().releaseDesktopLock(session: .first, token: grant.token)
        }
        await Fixture.expectUnavailable {
            _ = try await fixture.store().renewDesktopLock(session: .first, token: grant.token, ttlSeconds: 1)
        }
        #expect(try await fixture.store().desktopLockStatus(session: .first)
            == .heldBySelf(generation: grant.generation, remaining: .seconds(100), token: grant.token))
    }

    // MARK: - Unlocked path

    @Test
    func `unleased mutations and reads create no lease state`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }

        #expect(try await fixture.store().desktopLockStatus(session: .first) == .free)
        let admission = try await fixture.store().desktopLockAdmission(session: .first)
        let mutation = try await fixture.store().beginMutationCancellable(lockAdmission: admission)
        try fixture.store().completeMutation(mutation)

        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).sorted() == [
            "desktop-mutation-pending",
            "desktop-mutation-targets.json",
            "desktop-mutation-watermark.json",
            "desktop-mutation-watermark.lock",
        ])
    }

    /// Mostly a compile-time guard: a parameter added to either method would break callers that hold it as a value.
    @Test
    func `barrier methods keep their lease unaware signatures`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let store = fixture.store()
        let begin: (Date, DesktopOperationScope) throws -> DesktopMutationWatermarkStore.PendingMutation =
            store.beginMutation(at:target:)
        let beginCancellable: (Date, DesktopOperationScope, UInt64) async throws
            -> DesktopMutationWatermarkStore.PendingMutation = store.beginMutationCancellable

        try store.cancelMutation(begin(Date(), .global))
        try await store.cancelMutation(beginCancellable(Date(), .global, 0))
    }

    @Test
    func `an unleased barrier reads the owner process identity once`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let store = fixture.store(processStartIdentity: { processIdentifier in
            reads.withLock { $0 += 1 }
            return SystemIdentityResolver.processStartIdentity(processIdentifier)
        })

        _ = try await store.beginMutationCancellable()

        #expect(reads.withLock { $0 } == 1)
    }

    // MARK: - Helpers

    private static func race(count: Int, fixture: Fixture, waitSeconds: Int) async throws -> [DesktopLockAcquisition] {
        try await withThrowingTaskGroup(of: DesktopLockAcquisition.self) { group in
            for index in 0..<count {
                group.addTask {
                    try await fixture.store().acquireDesktopLock(
                        session: DesktopLockSession(processIdentifier: pid_t(5000 + index), processStartIdentity: 1),
                        ttlSeconds: 300,
                        waitSeconds: waitSeconds)
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
    }

    /// Admits as the current process, which owns no lease in these tests.
    private static func admits(_ store: DesktopMutationWatermarkStore) async throws -> Bool {
        do {
            _ = try await store.beginMutationCancellable()
            return true
        } catch DesktopLockError.heldByAnotherSession {
            return false
        }
    }
}

extension DesktopLockStoreTests {
    // MARK: - Renewal across a pause

    @Test
    func `a renewal that outlives the lease between its clock readings does not revive it`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let grant = try await fixture.grant(.first, ttlSeconds: 10)
        fixture.clock.advance(.seconds(9))
        // The ownership check reads a live lease; the host then sleeps past its expiry before the new one is set.
        let reads = OSAllocatedUnfairLock(initialState: 0)
        fixture.clock.onRead {
            if reads.withLock({ $0 += 1; return $0 }) == 2 {
                fixture.clock.advance(.seconds(2))
            }
        }

        await #expect(throws: DesktopLockError.notOwner) {
            _ = try await fixture.store().renewDesktopLock(session: .first, token: grant.token, ttlSeconds: 60)
        }

        fixture.clock.onRead {}
        #expect(try await fixture.store().desktopLockStatus(session: .first) == .free)
    }
}

extension DesktopLockStoreTests {
    // MARK: - Records written by a newer version

    /// The injected clock starts at 1 000 s, so this expiry is 120 s ahead. The second argument makes the record
    /// longer than any record of this version.
    @Test(arguments: [0, 8000])
    func `a newer record with a credible expiry is honored without being rewritten`(extraBytes: Int) async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let contents = Fixture.newerRecord(expiresAtNanoseconds: "1120000000000", extraBytes: extraBytes)
        try fixture.writeRecord(contents)
        let remaining = Duration.seconds(120)

        await #expect(throws: DesktopLockError.unreadableRecord(remaining: remaining)) {
            _ = try await fixture.store().beginMutationCancellable()
        }
        await #expect(throws: DesktopLockError.unreadableRecord(remaining: remaining)) {
            _ = try await fixture.store().desktopLockStatus(session: .first)
        }
        await #expect(throws: DesktopLockError.unreadableRecord(remaining: remaining)) {
            try await fixture.store().releaseDesktopLock(session: .first, token: DesktopLockToken(rawValue: "x"))
        }
        #expect(try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 60)
            == .busy(.unreadableRecord(remaining: remaining)))
        #expect(try fixture.recordData() == contents)
        #expect(try fixture.pendingCount() == 0)

        fixture.clock.advance(remaining)
        #expect(try await fixture.store().desktopLockStatus(session: .first) == .free)
        let mutation = try await fixture.store().beginMutationCancellable()
        try fixture.store().completeMutation(mutation)
        #expect(try fixture.recordData() == contents)
        _ = try await fixture.grant(.first, ttlSeconds: 60)
    }

    @Test(arguments: [
        #"{"version":2,"bootSessionIdentifier":"boot-before","expiresAtNanoseconds":1120000000000}"#,
        #"{"version":2,"bootSessionIdentifier":"boot-A","expiresAtNanoseconds":1}"#,
    ])
    func `a newer record from an earlier boot or past its expiry is free and left in place`(
        contents: String) async throws
    {
        let fixture = Fixture()
        defer { fixture.remove() }
        try fixture.writeRecord(Data(contents.utf8))

        #expect(try await fixture.store().desktopLockStatus(session: .first) == .free)
        let mutation = try await fixture.store().beginMutationCancellable()
        try fixture.store().completeMutation(mutation)

        #expect(try fixture.recordData() == Data(contents.utf8))
    }

    @Test(arguments: [
        Data(#"{"version":2}"#.utf8),
        Data(#"{"version":3,"bootSessionIdentifier":"boot-A"}"#.utf8),
        Fixture.newerRecord(expiresAtNanoseconds: #""later""#),
        Fixture.newerRecord(expiresAtNanoseconds: "18446744073709551615"),
        Fixture.newerRecord(expiresAtNanoseconds: "1120000000000", extraBytes: 70000),
    ])
    func `a newer record that cannot be interpreted safely fails closed and untouched`(contents: Data) async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        try fixture.writeRecord(contents)

        await Fixture.expectUnavailable { _ = try await fixture.store().desktopLockStatus(session: .first) }
        await Fixture.expectUnavailable {
            _ = try await fixture.store().acquireDesktopLock(session: .first, ttlSeconds: 1, waitSeconds: 5)
        }
        await Fixture.expectUnavailable {
            try await fixture.store().releaseDesktopLock(session: .first, token: DesktopLockToken(rawValue: "x"))
        }
        fixture.clock.advance(.seconds(3600))
        await Fixture.expectUnavailable { _ = try await fixture.store().beginMutationCancellable() }

        #expect(try fixture.recordData() == contents)
        #expect(try fixture.pendingCount() == 0)
    }

    @Test
    func `an unavailable newer record says how to recover`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        try fixture.writeRecord(Data(#"{"version":2}"#.utf8))

        do {
            _ = try await fixture.store().desktopLockStatus(session: .first)
            Issue.record("Expected unavailable lease state")
        } catch let DesktopLockError.unavailable(reason) {
            #expect(reason.contains("newer Peekaboo"))
            #expect(reason.contains("desktop-lock.json"))
        }
    }

    @Test
    func `a newer expiry beyond the longest hold is honored once it comes within bounds`() async throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let contents = Fixture.newerRecord(expiresAtNanoseconds: "1400000000000")
        try fixture.writeRecord(contents)

        await Fixture.expectUnavailable { _ = try await fixture.store().beginMutationCancellable() }
        fixture.clock.advance(.seconds(150))
        await #expect(throws: DesktopLockError.unreadableRecord(remaining: .seconds(250))) {
            _ = try await fixture.store().beginMutationCancellable()
        }
        fixture.clock.advance(.seconds(250))
        let mutation = try await fixture.store().beginMutationCancellable()
        try fixture.store().completeMutation(mutation)

        #expect(try fixture.recordData() == contents)
    }
}

extension DesktopLockStoreTests {
    // MARK: - Holds that block every grant

    @Test(arguments: [true, false])
    func `a hold for an executor that checks no lease lasts until it ends or its process is gone`(ended: Bool)
        async throws
    {
        let fixture = Fixture()
        defer { fixture.remove() }
        let admission = try await fixture.store().desktopLockAdmission(session: .first)
        let hold = try await fixture.store().holdDesktopLockAdmission(admission, blockingEveryGrant: true)

        #expect(try await fixture.store().acquireDesktopLock(session: .second, ttlSeconds: 60) == .busy(.draining))
        let mutation = try await fixture.store().beginMutationCancellable()
        #expect(try fixture.store().completeMutation(mutation).allowsObservationPreservation)

        if ended {
            fixture.store().endDesktopLockDispatchHold(hold)
        }
        // Without an end, read the record where its process is gone.
        let store = ended
            ? fixture.store()
            : fixture.store(processStartIdentity: { _ in nil }, processExists: { _ in false })
        _ = try await Fixture.requireGrant(store.acquireDesktopLock(session: .second, ttlSeconds: 60))
    }

    @Test(arguments: HoldOwner.allCases)
    private func `a hold is dropped only once its process is confirmed gone or replaced`(owner: HoldOwner)
        async throws
    {
        let fixture = Fixture()
        defer { fixture.remove() }
        let admission = try await fixture.store().desktopLockAdmission(session: .first)
        _ = try await fixture.store().holdDesktopLockAdmission(admission, blockingEveryGrant: true)
        // The record names this process. The reader's injected view decides what became of it.
        let recorded = try #require(SystemIdentityResolver.processStartIdentity(getpid()))
        let reader = fixture.store(
            processStartIdentity: { _ in owner.currentIdentity(recorded: recorded) },
            processExists: { _ in owner != .exited })

        let attempt = try await reader.acquireDesktopLock(session: .second, ttlSeconds: 60)

        if owner.keepsTheHold {
            #expect(attempt == .busy(.draining))
        } else {
            _ = try Fixture.requireGrant(attempt)
        }
    }
}

private enum HoldOwner: CaseIterable, Sendable {
    case running, uninspectable, replaced, exited

    func currentIdentity(recorded: UInt64) -> UInt64? {
        switch self {
        case .running: recorded
        case .replaced: recorded + 1
        case .uninspectable, .exited: nil
        }
    }

    var keepsTheHold: Bool {
        self == .running || self == .uninspectable
    }
}

private enum UnsafeRecord: CaseIterable, Sendable {
    case directory
    case symbolicLink
    case noReadPermission
}

extension DesktopLockSession {
    fileprivate static let first = DesktopLockSession(processIdentifier: 4001, processStartIdentity: 11)
    fileprivate static let second = DesktopLockSession(processIdentifier: 4002, processStartIdentity: 22)
    /// The same numeric process identifier as `first`, reused by a later process.
    fileprivate static let restartedFirst = DesktopLockSession(processIdentifier: 4001, processStartIdentity: 12)
}

extension DesktopLockAcquisition {
    fileprivate var grant: DesktopLockGrant? {
        guard case let .granted(grant) = self else { return nil }
        return grant
    }

    fileprivate var isHeldTimeout: Bool {
        guard case .timedOut(.heldByAnotherSession) = self else { return false }
        return true
    }
}

private struct Fixture: Sendable {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("peekaboo-desktop-lock-\(UUID().uuidString)", isDirectory: true)
    let clock = FakeLockClock()

    var recordURL: URL {
        self.root.appendingPathComponent("desktop-lock.json")
    }

    var pendingDirectory: URL {
        self.root.appendingPathComponent("desktop-mutation-pending", isDirectory: true)
    }

    var recordExists: Bool {
        FileManager.default.fileExists(atPath: self.recordURL.path)
    }

    func store(
        processStartIdentity: @escaping @Sendable (pid_t) -> UInt64? = SystemIdentityResolver.processStartIdentity,
        processExists: @escaping @Sendable (pid_t) -> Bool = { DesktopMutationWatermarkStore.processExists($0) },
        pendingRecordRemover: @escaping @Sendable (URL) throws -> Void = {
            try FileManager.default.removeItem(at: $0)
        })
        -> DesktopMutationWatermarkStore
    {
        DesktopMutationWatermarkStore(
            directoryURL: self.root,
            lockEnvironment: self.clock.environment,
            processStartIdentityProvider: processStartIdentity,
            processExistsProvider: processExists,
            pendingRecordRemover: pendingRecordRemover)
    }

    /// Takes the coordination file lock as another process would. Closing the descriptor releases it.
    func holdFileLock() throws -> Int32 {
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        let path = self.root.appendingPathComponent("desktop-mutation-watermark.lock").path
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        try #require(descriptor >= 0)
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        return descriptor
    }

    func grant(_ session: DesktopLockSession, ttlSeconds: Int) async throws -> DesktopLockGrant {
        try await Self.requireGrant(self.store().acquireDesktopLock(session: session, ttlSeconds: ttlSeconds))
    }

    static func requireGrant(_ result: DesktopLockAcquisition) throws -> DesktopLockGrant {
        try #require(result.grant, "Expected a grant, got \(result)")
    }

    static func expectUnavailable(
        sourceLocation: SourceLocation = #_sourceLocation,
        _ operation: () async throws -> Void) async
    {
        do {
            try await operation()
            Issue.record("Expected unavailable lease state", sourceLocation: sourceLocation)
        } catch DesktopLockError.unavailable {
            // Expected.
        } catch {
            Issue.record("Expected unavailable lease state, got \(error)", sourceLocation: sourceLocation)
        }
    }

    /// A same-boot record of a later version, with a field this version does not know.
    static func newerRecord(expiresAtNanoseconds: String, extraBytes: Int = 0) -> Data {
        let extra = String(repeating: "x", count: extraBytes)
        return Data((#"{"version":2,"bootSessionIdentifier":"boot-A","expiresAtNanoseconds":"# +
                expiresAtNanoseconds + #","holder":""# + extra + #""}"#).utf8)
    }

    func recordData() throws -> Data {
        try Data(contentsOf: self.recordURL)
    }

    func writeRecord(_ data: Data) throws {
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        try data.write(to: self.recordURL)
    }

    func pendingCount() throws -> Int {
        guard FileManager.default.fileExists(atPath: self.pendingDirectory.path) else { return 0 }
        return try FileManager.default.contentsOfDirectory(atPath: self.pendingDirectory.path).count
    }

    func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? Int)
    }

    func setPermissions(_ permissions: Int, of url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    func remove() {
        try? FileManager.default.removeItem(at: self.root)
    }
}

/// Injected boot identity, sleep-inclusive clock, and delay. A sleep advances time by exactly its duration.
private final class FakeLockClock: Sendable {
    private struct State {
        var boot: String? = "boot-A"
        var nanoseconds: UInt64? = FakeLockClock.origin
        var sleepCount = 0
        var onSleep: (@Sendable (Int) async throws -> Void)?
        var onRead: (@Sendable () -> Void)?
    }

    private static let origin: UInt64 = 1_000_000_000_000
    private let state = OSAllocatedUnfairLock(initialState: State())

    var environment: DesktopLockEnvironment {
        DesktopLockEnvironment(
            bootSessionIdentifier: { self.state.withLock { $0.boot } },
            continuousNanoseconds: {
                self.state.withLock { $0.onRead }?()
                return self.state.withLock { $0.nanoseconds }
            },
            sleep: { duration in
                let (count, hook) = self.state.withLock { state in
                    state.nanoseconds = state.nanoseconds.map { $0 + Self.nanoseconds(duration) }
                    state.sleepCount += 1
                    return (state.sleepCount, state.onSleep)
                }
                try await hook?(count)
                // Unlike `Task.sleep`, this returns normally after cancellation, so the store's own checks are tested.
                await Task.yield()
            })
    }

    var sleepCount: Int {
        self.state.withLock { $0.sleepCount }
    }

    var elapsed: Duration {
        self.state.withLock { .nanoseconds(Int64(($0.nanoseconds ?? Self.origin) - Self.origin)) }
    }

    func advance(_ duration: Duration) {
        self.state.withLock { $0.nanoseconds = $0.nanoseconds.map { $0 + Self.nanoseconds(duration) } }
    }

    func reboot(as boot: String?) {
        self.state.withLock { $0.boot = boot }
    }

    func stop() {
        self.state.withLock { $0.nanoseconds = nil }
    }

    func onSleep(_ hook: @escaping @Sendable (Int) async throws -> Void) {
        self.state.withLock { $0.onSleep = hook }
    }

    func onRead(_ hook: @escaping @Sendable () -> Void) {
        self.state.withLock { $0.onRead = hook }
    }

    private static func nanoseconds(_ duration: Duration) -> UInt64 {
        let (seconds, attoseconds) = duration.components
        return UInt64(seconds) * 1_000_000_000 + UInt64(attoseconds / 1_000_000_000)
    }
}
