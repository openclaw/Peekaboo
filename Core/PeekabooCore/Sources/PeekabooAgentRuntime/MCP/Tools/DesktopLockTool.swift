import Foundation
import MCP
import PeekabooAutomationKit
import TachikomaMCP

/// Administers the opt-in timed desktop lock for this MCP server process.
///
/// The tool takes neither the mutation gate nor the mutation barrier, whose own pending record would block the grant
/// it requests. It acts only on a context carrying `MCPDesktopLockAuthority`; a catalog listing carries none.
public struct DesktopLockTool: MCPTool, MCPToolArgumentSemanticValidating {
    private let authority: MCPDesktopLockAuthority?

    public let name = "desktop_lock"

    public var description: String {
        """
        Optionally reserves desktop changes for this MCP session for a limited time. Nothing is reserved until a
        session acquires the lock, and acting does not require it while it is free.
        While one session holds it, other cooperating Peekaboo sessions of this macOS user can still observe, but
        their changes to UI, focus, clipboard, browser, or shell state are refused before dispatch.

        Actions:
        - acquire: ttl_seconds (1-300), optional wait_seconds (0-30, default 0). Without a wait, reports who blocks
          the grant: another session's lock with its remaining time, or draining while an already admitted change is
          finishing. With a wait, returns on grant or when the wait ends. Waiting sessions have no ordering.
        - renew: lease_id, ttl_seconds. Sets the expiry to ttl_seconds from now. Repeat as needed.
        - release: lease_id. Ends the lock early.
        - status: no other fields. Reports lease_id only to the owning session, which recovers a lost grant reply.

        The lock ends only by release, expiry, or reboot. It is never renewed automatically, is not released when
        this server exits, and no other or restarted process can take it over. Keep lease_id private.
        It coordinates Peekaboo builds that support it; older builds, manual input, and other tools are not blocked.
        \(PeekabooMCPVersion.banner)
        """
    }

    public var inputSchema: Value {
        let ttl = DesktopMutationWatermarkStore.desktopLockTTLSecondsRange
        let wait = DesktopMutationWatermarkStore.desktopLockWaitSecondsRange
        return SchemaBuilder.object(
            properties: [
                "action": SchemaBuilder.string(
                    description: "Lock operation to perform.",
                    enum: Action.allCases.map(\.rawValue)),
                "ttl_seconds": SchemaBuilder.integer(
                    description: "Lock lifetime from the grant or renewal. Required by acquire and renew.",
                    minimum: ttl.lowerBound,
                    maximum: ttl.upperBound),
                "wait_seconds": SchemaBuilder.integer(
                    description: "acquire only: longest time this call may wait for the grant. Keep it below the " +
                        "client's tool-call timeout.",
                    minimum: wait.lowerBound,
                    maximum: wait.upperBound,
                    default: wait.lowerBound),
                "lease_id": SchemaBuilder.string(
                    description: "Private identifier of this session's lock. Required by renew and release."),
            ],
            required: ["action"])
    }

    public init(authority: MCPDesktopLockAuthority) {
        self.authority = authority
    }

    /// The name and schema a catalog listing shows for a route that would offer the lock, with nothing to act on.
    static let catalogListing = DesktopLockTool()

    private init() {
        self.authority = nil
    }

    func validateArgumentSemantics(_ arguments: ToolArguments) throws {
        _ = try Request(arguments)
    }

    @MainActor
    public func execute(arguments: ToolArguments) async throws -> ToolResponse {
        let request: Request
        do {
            request = try Request(arguments)
        } catch {
            return ToolResponse.error(error.localizedDescription)
        }
        guard let authority = self.authority else {
            return ToolResponse.error("This desktop_lock catalog listing cannot be called.")
        }
        do {
            return try await self.perform(request, with: authority)
        } catch let error as DesktopLockError {
            return Self.failure(error)
        }
    }

    private func perform(_ request: Request, with authority: MCPDesktopLockAuthority) async throws -> ToolResponse {
        let store = authority.store
        let session = authority.session
        switch request {
        case let .acquire(ttlSeconds, waitSeconds):
            switch try await store.acquireDesktopLock(
                session: session,
                ttlSeconds: ttlSeconds,
                waitSeconds: waitSeconds)
            {
            case let .granted(grant):
                return Self.owned(grant.token, remaining: grant.remaining, summary: "Desktop lock acquired")
            case let .alreadyHeld(remaining):
                return Self.refused(
                    code: "DESKTOP_LOCK_ALREADY_HELD",
                    state: "held_by_self",
                    remaining: remaining,
                    message: "This session already holds the desktop lock. Use renew to extend it; status " +
                        "reports its lease_id.")
            case let .busy(reason):
                return Self.busy(reason, timedOut: false)
            case let .timedOut(reason):
                return Self.busy(reason, timedOut: true)
            }
        case let .renew(token, ttlSeconds):
            let grant = try await store.renewDesktopLock(session: session, token: token, ttlSeconds: ttlSeconds)
            return Self.owned(grant.token, remaining: grant.remaining, summary: "Desktop lock renewed")
        case let .release(token):
            try await store.releaseDesktopLock(session: session, token: token)
            return Self.response("Desktop lock released.", state: "free")
        case .status:
            switch try await store.desktopLockStatus(session: session) {
            case .free:
                return Self.response("No session holds the desktop lock.", state: "free")
            case let .heldBySelf(_, remaining, token):
                guard let token else {
                    return Self.response(
                        "This session holds the desktop lock for \(Self.seconds(remaining)) more seconds, but " +
                            "its lease_id is unavailable.",
                        state: "held_by_self",
                        remaining: remaining)
                }
                return Self.owned(token, remaining: remaining, summary: "This session holds the desktop lock")
            case let .heldByOther(remaining):
                return Self.response(
                    "Another session holds the desktop lock for up to \(Self.seconds(remaining)) seconds unless " +
                        "it renews or releases it.",
                    state: "held_by_other",
                    remaining: remaining)
            }
        }
    }

    /// The only response carrying the private lease identifier.
    private static func owned(_ token: DesktopLockToken, remaining: Duration, summary: String) -> ToolResponse {
        self.response(
            "\(summary) for \(self.seconds(remaining)) seconds. lease_id: \(token.rawValue)\n" +
                "Renew or release it with this lease_id; it is never renewed automatically.",
            state: "held_by_self",
            remaining: remaining,
            fields: ["lease_id": .string(token.rawValue)])
    }

    private static func busy(_ reason: DesktopLockBusy, timedOut: Bool) -> ToolResponse {
        let (state, remaining, detail): (String, Duration?, String) = switch reason {
        case let .heldByAnotherSession(remaining):
            ("held_by_other", remaining, "another session holds it for up to \(self.seconds(remaining)) seconds")
        case .draining:
            ("draining", nil, "an already admitted desktop change is still finishing")
        case let .unreadableRecord(remaining):
            ("unreadable", remaining, "its record is unreadable for up to \(self.seconds(remaining)) seconds")
        }
        return self.refused(
            code: "DESKTOP_LOCK_BUSY",
            state: state,
            remaining: remaining,
            message: "Desktop lock not acquired\(timedOut ? " before the wait ended" : ""): \(detail).",
            fields: timedOut ? ["timed_out": .bool(true)] : [:])
    }

    private static func failure(_ error: DesktopLockError) -> ToolResponse {
        let code = switch error {
        case .notOwner: "DESKTOP_LOCK_NOT_OWNER"
        case .unreadableRecord: "DESKTOP_LOCK_UNREADABLE"
        case .invalidTTL, .invalidWait: "VALIDATION_ERROR"
        case .heldByAnotherSession, .leaseChanged, .unavailable: "DESKTOP_LOCK_UNAVAILABLE"
        }
        return self.refused(
            code: code,
            state: error.lockStateName,
            remaining: error.remaining,
            message: error.localizedDescription)
    }

    private static func response(
        _ message: String,
        state: String,
        remaining: Duration? = nil,
        fields: [String: Value] = [:]) -> ToolResponse
    {
        let lock = MCPDesktopLockMetadata.value(state: state, remaining: remaining, fields: fields)
        return ToolResponse.text(message, meta: .object([MCPDesktopLockMetadata.key: lock]))
    }

    private static func refused(
        code: String,
        state: String,
        remaining: Duration?,
        message: String,
        fields: [String: Value] = [:]) -> ToolResponse
    {
        let lock = MCPDesktopLockMetadata.value(state: state, remaining: remaining, fields: fields)
        return ToolResponse.error(message, meta: .object([
            "error_code": .string(code),
            MCPDesktopLockMetadata.key: lock,
        ]))
    }

    private static func seconds(_ remaining: Duration) -> Int {
        MCPDesktopLockMetadata.seconds(remaining)
    }
}

extension DesktopLockTool {
    private enum Action: String, CaseIterable {
        case acquire
        case renew
        case release
        case status

        var fields: Set<String> {
            switch self {
            case .acquire: ["action", "ttl_seconds", "wait_seconds"]
            case .renew: ["action", "ttl_seconds", "lease_id"]
            case .release: ["action", "lease_id"]
            case .status: ["action"]
            }
        }
    }

    /// Strictly typed arguments. Numbers are never coerced, and messages never repeat a supplied value.
    private enum Request {
        case acquire(ttlSeconds: Int, waitSeconds: Int)
        case renew(DesktopLockToken, ttlSeconds: Int)
        case release(DesktopLockToken)
        case status

        init(_ arguments: ToolArguments) throws {
            guard case let .string(name)? = arguments.getValue(for: "action"), let action = Action(rawValue: name)
            else {
                throw InputError("action must be one of: \(Action.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            let unexpected = ["lease_id", "ttl_seconds", "wait_seconds"].filter {
                !action.fields.contains($0) && arguments.getValue(for: $0) != nil
            }
            guard unexpected.isEmpty else {
                throw InputError("\(action.rawValue) does not accept: \(unexpected.joined(separator: ", "))")
            }
            switch action {
            case .acquire:
                self = try .acquire(
                    ttlSeconds: Self.ttl(arguments),
                    waitSeconds: Self.integer(
                        arguments,
                        "wait_seconds",
                        in: DesktopMutationWatermarkStore.desktopLockWaitSecondsRange) ?? 0)
            case .renew:
                self = try .renew(Self.token(arguments), ttlSeconds: Self.ttl(arguments))
            case .release:
                self = try .release(Self.token(arguments))
            case .status:
                self = .status
            }
        }

        private static func ttl(_ arguments: ToolArguments) throws -> Int {
            let range = DesktopMutationWatermarkStore.desktopLockTTLSecondsRange
            guard let value = try self.integer(arguments, "ttl_seconds", in: range) else {
                throw InputError("ttl_seconds is required")
            }
            return value
        }

        private static func integer(
            _ arguments: ToolArguments,
            _ key: String,
            in range: ClosedRange<Int>) throws -> Int?
        {
            guard let raw = arguments.getValue(for: key) else { return nil }
            guard case let .int(value) = raw, range.contains(value) else {
                throw InputError("\(key) must be an integer from \(range.lowerBound) through \(range.upperBound)")
            }
            return value
        }

        private static func token(_ arguments: ToolArguments) throws -> DesktopLockToken {
            guard case let .string(value)? = arguments.getValue(for: "lease_id"), !value.isEmpty else {
                throw InputError("lease_id must be the nonempty string returned by acquire")
            }
            return DesktopLockToken(rawValue: value)
        }
    }

    private struct InputError: LocalizedError {
        let errorDescription: String?

        init(_ message: String) {
            self.errorDescription = message
        }
    }
}
