import ApplicationServices
@preconcurrency import AXorcist
import Foundation
import os.log

/// Focuses embedded web content when an initial AX traversal only exposes a sparse proxy tree.
@MainActor
struct WebFocusFallback {
    private let logger = Logger(subsystem: "boo.peekaboo.core", category: "WebFocusFallback")

    var children: (Element, Bool) -> [Element]? = { $0.children(strict: $1) }
    var owningWindowID: (Element) -> CGWindowID? = { AXWindowIDResolver.owningWindowID(of: $0.underlyingElement) }
    var validateReceipt: (WindowMutationIdentity, CGRect) -> Bool = {
        SystemIdentityResolver.validateWindowMutationIdentity($0, expectedBounds: $1)
    }

    var press: (Element) -> AXError = { AXUIElementPerformAction($0.underlyingElement, kAXPressAction as CFString) }

    func focusIfNeeded(
        window: Element,
        receipt: ElementDetectionService.ActionableWindowReceipt,
        deadline: ContinuousClock.Instant) -> Bool
    {
        let identity = receipt.identity
        guard !Task.isCancelled, ContinuousClock.now < deadline,
              let target = self.uniqueWebArea(in: window, deadline: deadline),
              !Task.isCancelled, ContinuousClock.now < deadline,
              window.pid() == identity.ownerProcessIdentifier,
              self.owningWindowID(window).map(Int.init) == identity.windowID,
              target.pid() == identity.ownerProcessIdentifier,
              self.owningWindowID(target).map(Int.init) == identity.windowID,
              self.validateReceipt(identity, receipt.bounds),
              !Task.isCancelled, ContinuousClock.now < deadline
        else { return false }

        let result = self.press(target)
        guard result == .success else {
            self.logger.error("Failed to focus AXWebArea: \(result.rawValue)")
            return false
        }
        self.logger.debug("Focused AXWebArea to expose embedded web content")
        return true
    }

    private func uniqueWebArea(in window: Element, deadline: ContinuousClock.Instant) -> Element? {
        var candidate: Element?
        var pending = [(window, 0)]
        while let (element, depth) = pending.popLast() {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
            let role = element.role()?.lowercased()
            guard role != "axapplication", depth == 0 || role != "axwindow" else { continue }
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
            if role == "axwebarea" || element.roleDescription()?.lowercased().contains("web area") == true {
                guard candidate == nil || candidate == element else { return nil }
                candidate = element
                continue
            }
            guard depth < 5 else { continue }
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
            if let children = self.children(element, depth >= 1) {
                pending.append(contentsOf: children.map { ($0, depth + 1) })
            }
        }
        return candidate
    }
}
