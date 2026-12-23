import ApplicationServices
import AXorcist
import Foundation
import PeekabooFoundation

extension MenuService {
    static func menuItemMark(
        _ item: Element,
        title: String,
        owner: ApplicationProcessIdentity,
        deadline: ContinuousClock.Instant) -> String?
    {
        let element = item.underlyingElement
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid == owner.processIdentifier,
              let read = DetachedExactWindowFocusReader.attributeRead(
                  kAXMenuItemMarkCharAttribute,
                  of: element,
                  deadline: deadline),
              let role = DetachedExactWindowFocusReader.attribute(
                  kAXRoleAttribute,
                  of: element,
                  deadline: deadline) as? String,
              let currentTitle = DetachedExactWindowFocusReader.attribute(
                  kAXTitleAttribute,
                  of: element,
                  deadline: deadline) as? String,
              SystemIdentityResolver.processStartIdentity(pid) == owner.processStartIdentity
        else { return nil }
        return self.verifiedMenuMark(
            error: read.error,
            mark: read.value as? String,
            role: role,
            title: currentTitle,
            expectedTitle: title)
    }

    static func verifiedMenuMark(
        error: AXError,
        mark: String?,
        role: String?,
        title: String?,
        expectedTitle: String) -> String?
    {
        guard role == kAXMenuItemRole, title == expectedTitle else { return nil }
        switch error {
        case .success: return mark
        case .noValue: return ""
        default: return nil
        }
    }

    static func waitForMenuItemChange(
        from initialMark: String?,
        read: (ContinuousClock.Instant) -> String?) async -> Bool
    {
        guard let initialMark else { return false }
        let deadline = ContinuousClock.now + .milliseconds(150)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            guard let mark = read(deadline) else { return false }
            if mark != initialMark {
                return true
            }
            do {
                try await ContinuousClock().sleep(until: min(deadline, .now + .milliseconds(20)))
            } catch {
                return false
            }
        }
        return false
    }
}
