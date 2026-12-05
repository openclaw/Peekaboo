import CryptoKit
import Darwin
import Foundation
import os.lock
import os.log
import PeekabooFoundation

/// Injectable boot identity, cross-process clock, and delay for lease state.
struct DesktopLockEnvironment: Sendable {
    var bootSessionIdentifier: @Sendable () -> String?
    /// Nanoseconds on a clock that every process of one boot shares and that keeps counting while the Mac sleeps.
    var continuousNanoseconds: @Sendable () -> UInt64?
    var sleep: @Sendable (Duration) async throws -> Void

    static let system = DesktopLockEnvironment(
        bootSessionIdentifier: { Self.kernelBootSessionIdentifier() },
        continuousNanoseconds: {
            // Darwin's CLOCK_MONOTONIC_RAW counts from boot, includes sleep, and ignores wall-clock steps and slewing.
            let nanoseconds = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
            return nanoseconds == 0 ? nil : nanoseconds
        },
        sleep: { try await Task.sleep(for: $0) })

    private static func kernelBootSessionIdentifier() -> String? {
        var buffer = [UInt8](repeating: 0, count: 64)
        var size = buffer.count
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        let identifier = String(bytes: buffer.prefix { $0 != 0 }, encoding: .utf8)
        return identifier.flatMap { $0.isEmpty ? nil : $0 }
    }
}

private struct DesktopLockRecord: Codable {
    struct Lease: Codable {
        let generation: UUID
        let ownerProcessIdentifier: Int32
        let ownerProcessStartIdentity: UInt64
        let tokenDigest: String

        func isOwned(by session: DesktopLockSession?) -> Bool {
            session == DesktopLockSession(
                processIdentifier: self.ownerProcessIdentifier,
                processStartIdentity: self.ownerProcessStartIdentity)
        }
    }

    static let currentVersion = 1

    let version: Int
    let bootSessionIdentifier: String
    var expiresAtNanoseconds: UInt64
    /// `nil` is the ownerless hold written over a record that could not be decoded.
    let lease: Lease?
}

/// Every record version keeps these fields, so a build can tell a newer record apart and honor its expiry without
/// understanding the rest.
private struct DesktopLockRecordVersion: Decodable {
    let version: Int
}

private struct DesktopLockRecordExpiry: Decodable {
    let bootSessionIdentifier: String
    let expiresAtNanoseconds: UInt64
}

/// A dispatch hold that every process must see, naming the process generation that keeps it.
private struct DesktopLockReservationRecord: Codable {
    let ownerProcessIdentifier: Int32
    let ownerProcessStartIdentity: UInt64
}

private struct DesktopLockDispatchHoldKey: Hashable, Sendable {
    let directory: String
    let processIdentifier: pid_t
    let processStartIdentity: UInt64
}

private enum DesktopLockState {
    case free
    case held(DesktopLockRecord, DesktopLockRecord.Lease, remaining: Duration)
    case unreadable(remaining: Duration)
}

private enum DesktopLockAttempt {
    case finished(DesktopLockAcquisition)
    case blocked(DesktopLockBusy, retryAfter: Duration)
    /// A waiter's deadline passed before a grant could be committed.
    case expired
}

/// Opt-in timed desktop lease, arbitrated by the same exclusive file lock as mutation admission.
///
/// Guarantees, for processes of one user that share a coordination directory and run a build containing this code:
/// - "Is another session's lease live" and "record this mutation as admitted" are one step. A refused admission writes
///   no pending record.
/// - A grant happens only while no lease is live, no admitted mutation, from any session, is still pending, the
///   requesting process holds no dispatch admission of its own, and no live process holds one that blocks every grant.
/// - A lease ends by release, by reboot, or by expiry at most 300 seconds after its last grant or renewal, measured on
///   a clock that includes sleep. Process exit does not end it, and nothing renews it automatically.
/// - Without a record file, mutations behave as before and no lease state is created.
///
/// Limits: this coordinates cooperating callers of the `beginMutation` family and is not a security boundary. Any
/// process of the same user can edit the directory, builds without this code ignore the record, and human or hardware
/// input is outside its reach. `advance(through:)` publishes a boundary after the fact and is not an admission.
extension DesktopMutationWatermarkStore {
    public static let desktopLockTTLSecondsRange = 1...300
    public static let desktopLockWaitSecondsRange = 0...30

    private static let desktopLockFileName = "desktop-lock.json"
    /// Beside the pending mutations, not among them, so a barrier that checks no lease still sees no other mutation.
    private static let desktopLockReservationDirectoryName = "desktop-lock-reservations"
    /// Far above any record of this version, leaving a later version room to add fields.
    private static let maximumDesktopLockRecordBytes = 65536
    private static let desktopLockPollInterval: Duration = .milliseconds(50)
    /// Real-time allowance for the brief file lock itself on an acquire that does not wait for the lease.
    private static let desktopLockFileLockGrace: Duration = .seconds(1)
    private static let maximumDesktopLockHold: Duration = .seconds(desktopLockTTLSecondsRange.upperBound)
    /// Dispatches this process still has to deliver to a barrier that checks the lease itself. They need no
    /// cross-process state: only this process can be granted a lease as itself.
    private static let dispatchHolds =
        OSAllocatedUnfairLock(initialState: [UUID: DesktopLockDispatchHoldKey]())
    /// Plaintext tokens issued by this process, by coordination directory. Never persisted.
    private static let issuedDesktopLockTokens = OSAllocatedUnfairLock(initialState: [String: String]())

    private var desktopLockURL: URL {
        self.directoryURL.appendingPathComponent(Self.desktopLockFileName, isDirectory: false)
    }

    /// Requests the lease for `session`, which must be trusted (see `DesktopLockSession`).
    ///
    /// With `waitSeconds` 0 an unavailable desktop returns `.busy` without waiting for a holder or a pending mutation.
    /// A positive wait polls until a deadline fixed at arrival, which also bounds its waits for the file lock; renewals
    /// do not move it, waiters have no ordering, and nothing is granted after it. It then returns `.timedOut` with the
    /// last busy reason, or throws `unavailable` if it never saw one. The TTL starts at the grant. Cancellation before
    /// the grant is committed takes nothing; a committed grant is returned and stays recoverable through
    /// `desktopLockStatus`.
    ///
    /// The caller must not hold a pending mutation of its own while waiting, because that mutation blocks the grant.
    public func acquireDesktopLock(
        session: DesktopLockSession,
        ttlSeconds: Int,
        waitSeconds: Int = 0) async throws -> DesktopLockAcquisition
    {
        try Self.validateDesktopLockTTL(ttlSeconds)
        guard Self.desktopLockWaitSecondsRange.contains(waitSeconds) else {
            throw DesktopLockError.invalidWait(seconds: waitSeconds)
        }
        try Task.checkCancellation()
        let deadline = try self.desktopLockInstant().nanoseconds + Self.nanoseconds(.seconds(waitSeconds))
        let grantDeadline = waitSeconds > 0 ? deadline : nil
        var lastBusy: DesktopLockBusy?
        while true {
            let untilDeadline = try Self.duration(from: self.desktopLockInstant().nanoseconds, to: deadline)
            let attempt = try await self.withDesktopLockFileLock(
                wait: grantDeadline == nil ? Self.desktopLockFileLockGrace : untilDeadline,
                deadline: grantDeadline,
                onWaitExpired: grantDeadline == nil ? nil : DesktopLockAttempt.expired)
            {
                if let grantDeadline, try self.desktopLockInstant().nanoseconds > grantDeadline {
                    return .expired
                }
                return try self.attemptDesktopLockGrantUnlocked(
                    session: session,
                    ttlSeconds: ttlSeconds,
                    deadline: grantDeadline)
            }
            switch attempt {
            case let .finished(result):
                return result
            case .expired:
                guard let lastBusy else {
                    throw DesktopLockError.unavailable(reason: "the wait ended before the lease could be granted")
                }
                return .timedOut(lastBusy)
            case let .blocked(busy, retryAfter):
                guard waitSeconds > 0 else { return .busy(busy) }
                let remaining = try Self.duration(from: self.desktopLockInstant().nanoseconds, to: deadline)
                guard remaining > .zero else { return .timedOut(busy) }
                lastBusy = busy
                try await self.lockEnvironment.sleep(min(Self.desktopLockPollInterval, remaining, retryAfter))
                try Task.checkCancellation()
            }
        }
    }

    /// Sets the expiry of the caller's live lease to `ttlSeconds` from now, which may shorten it. Token and generation
    /// do not change.
    public func renewDesktopLock(
        session: DesktopLockSession,
        token: DesktopLockToken,
        ttlSeconds: Int) async throws -> DesktopLockGrant
    {
        try Self.validateDesktopLockTTL(ttlSeconds)
        return try await self.withDesktopLockFileLock {
            var (record, lease) = try self.ownedDesktopLockUnlocked(session: session, token: token)
            let ttl = Duration.seconds(ttlSeconds)
            // The reading that sets the new expiry must itself fall within the old one: a host that slept since the
            // ownership check may have outlived the lease.
            let instant = try self.desktopLockInstant()
            guard instant.nanoseconds < record.expiresAtNanoseconds else { throw DesktopLockError.notOwner }
            record.expiresAtNanoseconds = instant.nanoseconds + Self.nanoseconds(ttl)
            try Task.checkCancellation()
            try self.writeDesktopLockRecordUnlocked(record)
            return DesktopLockGrant(token: token, generation: lease.generation, remaining: ttl)
        }
    }

    /// Ends the caller's live lease.
    public func releaseDesktopLock(session: DesktopLockSession, token: DesktopLockToken) async throws {
        try await self.withDesktopLockFileLock {
            _ = try self.ownedDesktopLockUnlocked(session: session, token: token)
            try Task.checkCancellation()
            guard unlink(self.desktopLockURL.path) == 0 else {
                throw Self.unavailableDesktopLock("remove the record", code: errno)
            }
            let key = self.directoryURL.standardizedFileURL.path
            Self.issuedDesktopLockTokens.withLock { $0[key] = nil }
        }
    }

    /// Reports the lease as seen by `session`; `nil` is never an owner. Does not report pending mutations.
    public func desktopLockStatus(session: DesktopLockSession?) async throws -> DesktopLockStatus {
        try await self.withDesktopLockFileLock {
            switch try self.readDesktopLockStateUnlocked() {
            case .free:
                return .free
            case let .held(_, lease, remaining):
                guard lease.isOwned(by: session) else { return .heldByOther(remaining: remaining) }
                return .heldBySelf(
                    generation: lease.generation,
                    remaining: remaining,
                    token: self.issuedDesktopLockToken(matching: lease.tokenDigest))
            case let .unreadable(remaining):
                throw DesktopLockError.unreadableRecord(remaining: remaining)
            }
        }
    }

    /// Captures what `session` observes before its call queues anywhere, and refuses early if it may not act now.
    ///
    /// Passing the result to the mutation barrier admits the call only if no lease is live there, or the live lease is
    /// the caller's and is the one observed here. A lease granted after this observation, including to the same
    /// session, refuses the call. A barrier without an admission checks ownership by the calling process only.
    public func desktopLockAdmission(session: DesktopLockSession?) async throws -> DesktopLockAdmission {
        try await self.withDesktopLockFileLock {
            try DesktopLockAdmission(
                session: session,
                observedGeneration: self.permittedDesktopLockGenerationUnlocked(session: session))
        }
    }

    /// Rechecks `admission` for a call whose mutation barrier another process takes, such as a Bridge host's. Until
    /// the hold ends, this process is not granted a lease as `admission`'s session, so the call cannot reach that
    /// barrier under a later lease of its own. Grants to other sessions are not delayed, because the executing host
    /// refuses the call past them.
    ///
    /// With `blockingEveryGrant`, no session in any process is granted one until the hold ends or this process exits.
    /// A caller uses it for an executing process that checks no lease, and a Bridge host for a request that takes its
    /// shared browser connection. The hold is not a pending mutation: no barrier sees another mutation because of it,
    /// and it hides no observation.
    public func holdDesktopLockAdmission(
        _ admission: DesktopLockAdmission,
        blockingEveryGrant: Bool = false) async throws -> DesktopLockDispatchHold
    {
        try await self.withDesktopLockFileLock {
            try self.requireDesktopLockAdmissionUnlocked(admission, defaultSession: nil)
            let hold = DesktopLockDispatchHold(id: UUID())
            if blockingEveryGrant {
                try self.writeDesktopLockReservationUnlocked(hold)
            }
            if let session = admission.session {
                let held = self.dispatchHoldKey(for: session)
                Self.dispatchHolds.withLock { $0[hold.id] = held }
            }
            return hold
        }
    }

    public func endDesktopLockDispatchHold(_ hold: DesktopLockDispatchHold) {
        Self.dispatchHolds.withLock { $0[hold.id] = nil }
        // Removal needs no file lock: a grant that still sees the record only waits and looks again.
        if unlink(self.desktopLockReservationURL(hold).path) != 0, errno != ENOENT {
            let reason = String(cString: strerror(errno))
            self.logger.error("Failed to remove a desktop lock reservation: \(reason, privacy: .public)")
        }
    }

    private var desktopLockReservationDirectoryURL: URL {
        self.directoryURL.appendingPathComponent(Self.desktopLockReservationDirectoryName, isDirectory: true)
    }

    private func desktopLockReservationURL(_ hold: DesktopLockDispatchHold) -> URL {
        self.desktopLockReservationDirectoryURL
            .appendingPathComponent("\(hold.id.uuidString).json", isDirectory: false)
    }

    private func writeDesktopLockReservationUnlocked(_ hold: DesktopLockDispatchHold) throws {
        let processIdentifier = getpid()
        guard let startIdentity = self.processStartIdentity(of: processIdentifier) else {
            throw DesktopLockError.unavailable(reason: "this process's start identity cannot be read")
        }
        do {
            try FileManager.default.createDirectory(
                at: self.desktopLockReservationDirectoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: S_IRWXU)])
            try JSONEncoder().encode(DesktopLockReservationRecord(
                ownerProcessIdentifier: processIdentifier,
                ownerProcessStartIdentity: startIdentity))
                .write(to: self.desktopLockReservationURL(hold), options: .atomic)
        } catch {
            throw DesktopLockError.unavailable(reason: error.localizedDescription)
        }
    }

    /// A reservation is removed once its process is confirmed gone or replaced, by the rule pending mutations follow.
    /// One that cannot be read keeps blocking, as a damaged pending record does.
    private func hasLiveDesktopLockReservationUnlocked() throws -> Bool {
        let records: [URL]
        do {
            records = try FileManager.default.contentsOfDirectory(
                at: self.desktopLockReservationDirectoryURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles])
        } catch CocoaError.fileReadNoSuchFile {
            return false
        } catch {
            throw DesktopLockError.unavailable(reason: error.localizedDescription)
        }
        var found = false
        for url in records {
            guard let data = try? Data(contentsOf: url),
                  let record = try? JSONDecoder().decode(DesktopLockReservationRecord.self, from: data)
            else {
                // Removed since it was listed, or damaged. Only the former may be ignored.
                found = found || FileManager.default.fileExists(atPath: url.path)
                continue
            }
            if self.mayStillBeRunning(
                record.ownerProcessIdentifier,
                startIdentity: record.ownerProcessStartIdentity)
            {
                found = true
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
        return found
    }

    /// Whether the leases and admissions here are the ones every default process of this user sees.
    public var usesSharedCoordinationDirectory: Bool {
        self.directoryURL.standardizedFileURL.path ==
            DesktopCoordinationRuntimeRoot.defaultURL.standardizedFileURL.path
    }

    private func dispatchHoldKey(for session: DesktopLockSession) -> DesktopLockDispatchHoldKey {
        DesktopLockDispatchHoldKey(
            directory: self.directoryURL.standardizedFileURL.path,
            processIdentifier: session.processIdentifier,
            processStartIdentity: session.processStartIdentity)
    }

    /// The barrier half of admission. Call under the exclusive file lock, before writing any pending record.
    /// `defaultSession` is only evaluated without an admission and with a live lease to compare it with.
    func requireDesktopLockAdmissionUnlocked(
        _ admission: DesktopLockAdmission?,
        defaultSession: @autoclosure () -> DesktopLockSession?) throws
    {
        guard let liveGeneration = try self.permittedDesktopLockGenerationUnlocked(
            session: admission.map(\.session) ?? defaultSession())
        else { return }
        if let admission, admission.observedGeneration != liveGeneration {
            throw DesktopLockError.leaseChanged
        }
    }

    /// The live lease `session` may act under, or `nil` when the desktop is unleased.
    private func permittedDesktopLockGenerationUnlocked(
        session: @autoclosure () -> DesktopLockSession?) throws -> UUID?
    {
        switch try self.readDesktopLockStateUnlocked() {
        case .free:
            return nil
        case let .held(_, lease, remaining):
            guard lease.isOwned(by: session()) else {
                throw DesktopLockError.heldByAnotherSession(remaining: remaining)
            }
            return lease.generation
        case let .unreadable(remaining):
            throw DesktopLockError.unreadableRecord(remaining: remaining)
        }
    }

    private func attemptDesktopLockGrantUnlocked(
        session: DesktopLockSession,
        ttlSeconds: Int,
        deadline: UInt64?) throws -> DesktopLockAttempt
    {
        switch try self.readDesktopLockStateUnlocked() {
        case let .held(_, lease, remaining):
            return lease.isOwned(by: session)
                ? .finished(.alreadyHeld(remaining: remaining))
                : .blocked(.heldByAnotherSession(remaining: remaining), retryAfter: remaining)
        case let .unreadable(remaining):
            return .blocked(.unreadableRecord(remaining: remaining), retryAfter: remaining)
        case .free:
            let held = self.dispatchHoldKey(for: session)
            guard try !self.hasPendingMutationUnlocked(recoveredAt: Date()),
                  try !self.hasLiveDesktopLockReservationUnlocked(),
                  !Self.dispatchHolds.withLock({ $0.values.contains(held) })
            else {
                return .blocked(.draining, retryAfter: Self.desktopLockPollInterval)
            }
            let grant = try self.commitDesktopLockUnlocked(session: session, ttlSeconds: ttlSeconds, deadline: deadline)
            return grant.map { .finished(.granted($0)) } ?? .expired
        }
    }

    /// Returns `nil` without writing if `deadline` passed, for example while pending records were being pruned.
    private func commitDesktopLockUnlocked(
        session: DesktopLockSession,
        ttlSeconds: Int,
        deadline: UInt64?) throws -> DesktopLockGrant?
    {
        var generator = SystemRandomNumberGenerator()
        let token = DesktopLockToken(rawValue: (0..<4)
            .map { _ in String(format: "%016llx", generator.next() as UInt64) }
            .joined())
        let ttl = Duration.seconds(ttlSeconds)
        let instant = try self.desktopLockInstant()
        let lease = DesktopLockRecord.Lease(
            generation: UUID(),
            ownerProcessIdentifier: session.processIdentifier,
            ownerProcessStartIdentity: session.processStartIdentity,
            tokenDigest: Self.digest(of: token))
        let record = DesktopLockRecord(
            version: DesktopLockRecord.currentVersion,
            bootSessionIdentifier: instant.bootSessionIdentifier,
            expiresAtNanoseconds: instant.nanoseconds + Self.nanoseconds(ttl),
            lease: lease)
        // Last point at which a cancelled or overdue caller takes nothing.
        try Task.checkCancellation()
        if let deadline, instant.nanoseconds > deadline {
            return nil
        }
        try self.writeDesktopLockRecordUnlocked(record)
        let key = self.directoryURL.standardizedFileURL.path
        Self.issuedDesktopLockTokens.withLock { $0[key] = token.rawValue }
        return DesktopLockGrant(token: token, generation: lease.generation, remaining: ttl)
    }

    private func ownedDesktopLockUnlocked(
        session: DesktopLockSession,
        token: DesktopLockToken) throws -> (DesktopLockRecord, DesktopLockRecord.Lease)
    {
        switch try self.readDesktopLockStateUnlocked() {
        case let .held(record, lease, _)
            where lease.isOwned(by: session) && lease.tokenDigest == Self.digest(of: token):
            return (record, lease)
        case let .unreadable(remaining):
            throw DesktopLockError.unreadableRecord(remaining: remaining)
        case .free, .held:
            throw DesktopLockError.notOwner
        }
    }

    private func issuedDesktopLockToken(matching digest: String) -> DesktopLockToken? {
        let key = self.directoryURL.standardizedFileURL.path
        return Self.issuedDesktopLockTokens.withLock { $0[key] }
            .map(DesktopLockToken.init(rawValue:))
            .flatMap { Self.digest(of: $0) == digest ? $0 : nil }
    }

    /// A missing record is the ordinary unleased state and needs neither clock nor boot identity. An expired record or
    /// one from an earlier boot is free. A record that cannot be read at all is `unavailable` and left untouched, as is
    /// a newer version's record that this build cannot interpret. Other readable bytes that do not form a valid record
    /// might be a live lease, so they are replaced once by an ownerless hold of one maximum TTL: the longest any real
    /// lease could still have, and never extended by later reads.
    private func readDesktopLockStateUnlocked() throws -> DesktopLockState {
        guard let data = try self.readDesktopLockDataUnlocked() else { return .free }
        let instant = try self.desktopLockInstant()
        if let version = try? JSONDecoder().decode(DesktopLockRecordVersion.self, from: data).version,
           version > DesktopLockRecord.currentVersion
        {
            return try Self.newerDesktopLockState(version: version, data: data, at: instant)
        }
        guard let record = try? JSONDecoder().decode(DesktopLockRecord.self, from: data),
              record.version == DesktopLockRecord.currentVersion
        else {
            return try self.holdUndecodableDesktopLockUnlocked(at: instant)
        }
        guard record.bootSessionIdentifier == instant.bootSessionIdentifier,
              record.expiresAtNanoseconds > instant.nanoseconds
        else { return .free }
        let remaining = Self.duration(from: instant.nanoseconds, to: record.expiresAtNanoseconds)
        guard remaining <= Self.maximumDesktopLockHold else {
            return try self.holdUndecodableDesktopLockUnlocked(at: instant)
        }
        guard let lease = record.lease else { return .unreadable(remaining: remaining) }
        return .held(record, lease, remaining: remaining)
    }

    /// A newer record is never rewritten, because that would strip a live owner. Its expiry is honored when it is
    /// from this boot and no further away than the longest hold; otherwise lease state is unavailable.
    private static func newerDesktopLockState(
        version: Int,
        data: Data,
        at instant: (bootSessionIdentifier: String, nanoseconds: UInt64)) throws -> DesktopLockState
    {
        if let expiry = try? JSONDecoder().decode(DesktopLockRecordExpiry.self, from: data) {
            guard expiry.bootSessionIdentifier == instant.bootSessionIdentifier,
                  expiry.expiresAtNanoseconds > instant.nanoseconds
            else { return .free }
            let remaining = self.duration(from: instant.nanoseconds, to: expiry.expiresAtNanoseconds)
            if remaining <= self.maximumDesktopLockHold {
                return .unreadable(remaining: remaining)
            }
        }
        throw DesktopLockError.unavailable(reason: "a newer Peekaboo wrote a version \(version) record that this " +
            "build cannot interpret. Update this Peekaboo, or remove \(self.desktopLockFileName) from ~/.peekaboo " +
            "once no newer session holds the desktop")
    }

    private func holdUndecodableDesktopLockUnlocked(
        at instant: (bootSessionIdentifier: String, nanoseconds: UInt64)) throws -> DesktopLockState
    {
        self.logger.error("Desktop lock record is invalid; reserving the desktop without an owner for one maximum TTL")
        try self.writeDesktopLockRecordUnlocked(DesktopLockRecord(
            version: DesktopLockRecord.currentVersion,
            bootSessionIdentifier: instant.bootSessionIdentifier,
            expiresAtNanoseconds: instant.nanoseconds + Self.nanoseconds(Self.maximumDesktopLockHold),
            lease: nil))
        return .unreadable(remaining: Self.maximumDesktopLockHold)
    }

    private func readDesktopLockDataUnlocked() throws -> Data? {
        let descriptor = open(self.desktopLockURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            let code = errno
            if code == ENOENT {
                return nil
            }
            throw Self.unavailableDesktopLock("open the record", code: code)
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == geteuid()
        else {
            throw DesktopLockError.unavailable(reason: "the record is not a regular file owned by the current user")
        }
        // A truncated read could make a newer record look damaged, so an oversized one is left alone.
        guard info.st_size <= off_t(Self.maximumDesktopLockRecordBytes) else {
            throw DesktopLockError.unavailable(reason: "the record is too large to interpret. Update this Peekaboo, " +
                "or remove \(Self.desktopLockFileName) from ~/.peekaboo once no newer session holds the desktop")
        }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
            return try handle.readToEnd() ?? Data()
        } catch {
            throw DesktopLockError.unavailable(reason: error.localizedDescription)
        }
    }

    private func writeDesktopLockRecordUnlocked(_ record: DesktopLockRecord) throws {
        do {
            try JSONEncoder().encode(record).write(to: self.desktopLockURL, options: .atomic)
        } catch {
            throw DesktopLockError.unavailable(reason: error.localizedDescription)
        }
        // The directory is already owner-only, and a committed record must not be reported as a failure.
        _ = chmod(self.desktopLockURL.path, S_IRUSR | S_IWUSR)
    }

    /// Whether `deadline`, an instant on the lease clock, which keeps counting while the Mac sleeps, is behind.
    func isPastDesktopLockDeadline(_ deadline: UInt64?) throws -> Bool {
        guard let deadline else { return false }
        return try self.desktopLockInstant().nanoseconds > deadline
    }

    private func desktopLockInstant() throws -> (bootSessionIdentifier: String, nanoseconds: UInt64) {
        guard let bootSessionIdentifier = self.lockEnvironment.bootSessionIdentifier() else {
            throw DesktopLockError.unavailable(reason: "the boot session identity cannot be read")
        }
        guard let nanoseconds = self.lockEnvironment.continuousNanoseconds() else {
            throw DesktopLockError.unavailable(reason: "the continuous clock cannot be read")
        }
        return (bootSessionIdentifier, nanoseconds)
    }

    /// `onWaitExpired`, if given, is returned instead of an error when the file lock stays contended for all of `wait`
    /// or past `deadline`, an instant on the lease clock.
    private func withDesktopLockFileLock<T>(
        wait: Duration = .nanoseconds(Int64(DesktopMutationWatermarkStore.defaultExclusiveWaitNanoseconds)),
        deadline: UInt64? = nil,
        onWaitExpired: T? = nil,
        _ body: () throws -> T) async throws -> T
    {
        do {
            return try await self.withCancellableExclusiveLock(
                waitNanoseconds: Self.nanoseconds(wait),
                leaseDeadline: deadline,
                body)
        } catch let error as DesktopLockError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            if case PeekabooError.timeout = error, let onWaitExpired {
                return onWaitExpired
            }
            throw DesktopLockError.unavailable(reason: error.localizedDescription)
        }
    }

    private static func validateDesktopLockTTL(_ seconds: Int) throws {
        guard self.desktopLockTTLSecondsRange.contains(seconds) else {
            throw DesktopLockError.invalidTTL(seconds: seconds)
        }
    }

    private static func unavailableDesktopLock(_ action: String, code: Int32) -> DesktopLockError {
        .unavailable(reason: "could not \(action): \(String(cString: strerror(code)))")
    }

    private static func digest(of token: DesktopLockToken) -> String {
        SHA256.hash(data: Data(token.rawValue.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func nanoseconds(_ duration: Duration) -> UInt64 {
        let (seconds, attoseconds) = duration.components
        return UInt64(seconds) * 1_000_000_000 + UInt64(attoseconds / 1_000_000_000)
    }

    private static func duration(from start: UInt64, to end: UInt64) -> Duration {
        end > start ? .nanoseconds(Int64(clamping: end - start)) : .zero
    }
}
