import Foundation
import MCP
import PeekabooAutomationKit
import PeekabooFoundation
import TachikomaMCP

/// Authority to administer the desktop lock for one public MCP server.
///
/// Set it only where the selected execution route enforces the lease against this same session: the context's mutation
/// coordinator, or the host behind it, must reach the barrier of `store`'s coordination directory. Nested Agent tool
/// contexts never receive it; their calls are admitted as the process that runs them.
public struct MCPDesktopLockAuthority: Sendable {
    public let store: DesktopMutationWatermarkStore
    /// A trusted identity of this server process. It is never taken from client input.
    public let session: DesktopLockSession

    public init(store: DesktopMutationWatermarkStore, session: DesktopLockSession) {
        self.store = store
        self.session = session
    }
}

/// The public `desktop_lock` object carried by lock responses and by refused mutations.
enum MCPDesktopLockMetadata {
    static let key = "desktop_lock"

    static func value(state: String, remaining: Duration? = nil, fields: [String: Value] = [:]) -> Value {
        var fields = fields
        fields["state"] = .string(state)
        if let remaining {
            fields["remaining_seconds"] = .int(self.seconds(remaining))
        }
        return .object(fields)
    }

    /// Whole seconds, rounded up so a live lease never reports zero.
    static func seconds(_ remaining: Duration) -> Int {
        let (seconds, attoseconds) = remaining.components
        return Int(clamping: seconds) + (attoseconds > 0 ? 1 : 0)
    }

    /// The same refusal shape whether this process or a Bridge host's barrier refused the mutation.
    static func refusalFields(for failure: DesktopActionFailure) -> [String: Value] {
        guard failure.outcome.dispatchState == .none,
              let state = DesktopLockError.refusalState(causeDescription: failure.causeDescription)
        else { return [:] }
        return [
            "error_code": .string(DesktopLockError.mutationRefusalCode),
            self.key: self.value(state: state),
        ]
    }

    static func refusalResponse(_ error: DesktopLockError) -> ToolResponse {
        let failure = error.preDispatchRefusal(route: .local)
        var fields = self.refusalFields(for: failure)
        fields[self.key] = self.value(state: error.lockStateName, remaining: error.remaining)
        do {
            return try MCPToolResponseMetadataProjector.errorResponse(
                for: failure,
                invalidatedSnapshotID: nil,
                additionalFields: fields)
        } catch {
            return ToolResponse.error(failure.message, meta: .object(fields))
        }
    }
}
