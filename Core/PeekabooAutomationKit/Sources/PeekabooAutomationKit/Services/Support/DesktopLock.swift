import Darwin
import Foundation
import PeekabooFoundation

/// One cooperating Peekaboo session: a server process generation.
///
/// Ownership is only as trustworthy as the source of this value. Build it from the calling process or from a Bridge
/// peer's kernel audit token, never from request payloads or other client-supplied fields. A restarted process has a
/// new start identity, so it cannot take over its predecessor's lease, even after a clean exit of that predecessor.
public struct DesktopLockSession: Sendable, Equatable {
    public let processIdentifier: pid_t
    public let processStartIdentity: UInt64

    public init(processIdentifier: pid_t, processStartIdentity: UInt64) {
        self.processIdentifier = processIdentifier
        self.processStartIdentity = processStartIdentity
    }

    public static func currentProcess() -> DesktopLockSession? {
        let processIdentifier = getpid()
        return SystemIdentityResolver.processStartIdentity(processIdentifier).map {
            DesktopLockSession(processIdentifier: processIdentifier, processStartIdentity: $0)
        }
    }
}

/// The unpredictable secret naming one grant. Only its digest reaches disk. Descriptions and mirrors are redacted so
/// that incidental logging cannot disclose it; only `rawValue` yields the secret.
public struct DesktopLockToken: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String {
        "<redacted desktop lock token>"
    }

    public var debugDescription: String {
        self.description
    }

    public var customMirror: Mirror {
        Mirror(self, children: [])
    }
}

public struct DesktopLockGrant: Sendable, Equatable {
    public let token: DesktopLockToken
    /// Names this grant. It is not secret, stays the same across renewals, and changes with every new grant.
    public let generation: UUID
    /// Time left at the moment the call evaluated the record. This is the authoritative expiry information.
    public let remaining: Duration
}

public enum DesktopLockStatus: Sendable, Equatable {
    case free
    /// `token` is present only in the process that issued the grant, which is how a lost grant reply is recovered.
    case heldBySelf(generation: UUID, remaining: Duration, token: DesktopLockToken?)
    case heldByOther(remaining: Duration)
}

/// Why a lease cannot be granted right now.
public enum DesktopLockBusy: Sendable, Equatable {
    case heldByAnotherSession(remaining: Duration)
    /// No lease is active, but a previously admitted mutation, from any session, has not finished.
    case draining
    /// The record could not be decoded. It is held without an owner for at most `remaining`.
    case unreadableRecord(remaining: Duration)
}

public enum DesktopLockAcquisition: Sendable, Equatable {
    case granted(DesktopLockGrant)
    /// This session already holds the lease. Renew it instead.
    case alreadyHeld(remaining: Duration)
    /// A call without a wait found the desktop unavailable.
    case busy(DesktopLockBusy)
    /// A positive wait reached its fixed deadline. Carries the last reason observed.
    case timedOut(DesktopLockBusy)
}

/// Typed lease failures. A mutation barrier that throws one of these wrote no pending record, so nothing was admitted.
public enum DesktopLockError: Error, Equatable, Sendable, LocalizedError {
    case invalidTTL(seconds: Int)
    case invalidWait(seconds: Int)
    case heldByAnotherSession(remaining: Duration)
    /// A lease is live, but it is not the one observed before this call queued.
    case leaseChanged
    /// Deliberately covers a wrong token, a foreign or stale session, and an expired or absent lease alike.
    case notOwner
    /// The record could not be decoded. Retry after at most `remaining`.
    case unreadableRecord(remaining: Duration)
    /// Lease state could not be established (I/O, clock, or boot identity). Retryable; never treated as unleased.
    case unavailable(reason: String)

    public var errorDescription: String? {
        switch self {
        case let .invalidTTL(seconds):
            "Desktop lock TTL must be within \(DesktopMutationWatermarkStore.desktopLockTTLSecondsRange) seconds, " +
                "not \(seconds)."
        case let .invalidWait(seconds):
            "Desktop lock wait must be within \(DesktopMutationWatermarkStore.desktopLockWaitSecondsRange) seconds, " +
                "not \(seconds)."
        case let .heldByAnotherSession(remaining):
            "Another session holds the desktop lock for up to \(remaining)."
        case .leaseChanged:
            "The desktop lock changed after this operation was queued."
        case .notOwner:
            "The desktop lock token does not identify a live lease owned by this session."
        case let .unreadableRecord(remaining):
            "The desktop lock record is unreadable; the desktop stays reserved for up to \(remaining)."
        case let .unavailable(reason):
            "Desktop lock state is unavailable: \(reason)"
        }
    }
}

extension DesktopLockError {
    /// Stable MCP `error_code` of a mutation the lease refused before dispatch.
    public static let mutationRefusalCode = "DESKTOP_LOCK_REFUSAL"

    /// Stable name of the lease state behind this error.
    public var lockStateName: String {
        switch self {
        case .heldByAnotherSession: "held_by_other"
        case .leaseChanged: "lease_changed"
        case .notOwner: "not_owner"
        case .unreadableRecord: "unreadable"
        case .unavailable: "unavailable"
        case .invalidTTL, .invalidWait: "invalid_request"
        }
    }

    /// Longest time the refusing lease can still last without another grant or renewal, when known.
    public var remaining: Duration? {
        switch self {
        case let .heldByAnotherSession(remaining), let .unreadableRecord(remaining): remaining
        case .invalidTTL, .invalidWait, .leaseChanged, .notOwner, .unavailable: nil
        }
    }

    /// The one refusal every barrier caller reports: nothing was dispatched, so a later retry is safe. The cause
    /// carries the stable code across a Bridge, whose closed outcome vocabulary has no lease value.
    public func preDispatchRefusal(route: DesktopActionOutcome.Route) -> DesktopActionFailure {
        .preDispatchRefusal(
            route: route,
            reason: .targetUnavailable,
            message: "The desktop lock refused this change before dispatch. \(self.localizedDescription)",
            hint: self.refusalHint,
            causeDescription: "\(Self.mutationRefusalCode):\(self.lockStateName)")
    }

    private var refusalHint: String {
        // A changed lease refuses only the session that now holds it, so there is nothing to wait for.
        if case .leaseChanged = self {
            return "This session holds the desktop lock now. Send the call again."
        }
        return "Keep observing, and retry once desktop_lock status reports that the desktop is free."
    }

    /// The lease state named by a refusal's cause, or `nil` for any other failure.
    public static func refusalState(causeDescription: String?) -> String? {
        let prefix = "\(self.mutationRefusalCode):"
        guard let causeDescription, causeDescription.hasPrefix(prefix) else { return nil }
        return String(causeDescription.dropFirst(prefix.count))
    }
}

/// Holds back lease grants while a call admitted here is not yet behind the barrier that another process takes for it.
/// See `DesktopMutationWatermarkStore.holdDesktopLockAdmission(_:blockingEveryGrant:)`.
public struct DesktopLockDispatchHold: Sendable {
    let id: UUID
}

/// A trusted caller identity plus the lease state it observed before queuing.
///
/// Obtain one from `DesktopMutationWatermarkStore.desktopLockAdmission(session:)` as early as the call is known, then
/// pass it to the mutation barrier.
public struct DesktopLockAdmission: Sendable, Equatable {
    /// `nil` means no trusted identity could be established. Such a caller never owns a lease.
    public let session: DesktopLockSession?
    /// The caller's own live lease at observation time, or `nil` when the desktop was unleased.
    let observedGeneration: UUID?
}
