import AppKit
import CoreGraphics
import Foundation
import PeekabooCore

struct MenuBarVerifyTarget {
    let title: String?
    let ownerPID: pid_t?
    let ownerName: String?
    let bundleIdentifier: String?
    let preferredX: CGFloat?
    let ownerStartIdentity: UInt64?
    let statusWindowID: Int?

    var hasOwner: Bool {
        self.ownerPID != nil || self.bundleIdentifier != nil || self.ownerName != nil
    }

    init(item: MenuBarItemInfo) {
        let receipt = item.selectionEvidence?.selectedTargetReceipt
        self.title = item.title ?? item.rawTitle
        self.ownerPID = receipt?.processIdentifier ?? item.rawOwnerPID
        self.ownerStartIdentity = receipt?.processStartIdentity
        self.statusWindowID = receipt?.windowID ?? item.rawWindowID.map(Int.init)
        self.ownerName = item.ownerName.flatMap { $0.isEmpty ? nil : $0 }
        self.bundleIdentifier = item.bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 }
        self.preferredX = item.frame?.midX
    }

    func matchesOwnerWindow(_ window: SystemWindowIdentity) -> Bool {
        guard let ownerPID, ownerPID > 0, window.ownerProcessIdentifier == ownerPID,
              window.windowID != 0, Int(window.windowID) != self.statusWindowID,
              window.layer == 0, window.isOnScreen, window.alpha >= 0.05, !window.bounds.isEmpty
        else { return false }
        return self.ownerStartIdentity == nil || window.ownerProcessStartIdentity == self.ownerStartIdentity
    }

    func matchesPopover(_ candidate: MenuBarPopoverCandidate) -> Bool {
        guard candidate.windowId != self.statusWindowID, candidate.ownerPID > 0 else { return false }
        if let ownerPID {
            return candidate.ownerPID == ownerPID
        }
        if let bundleIdentifier {
            return NSRunningApplication(processIdentifier: candidate.ownerPID)?.bundleIdentifier == bundleIdentifier
        }
        if let ownerName {
            return candidate.ownerName?.caseInsensitiveCompare(ownerName) == .orderedSame
        }
        return true
    }
}

struct MenuBarClickVerification {
    let verified: Bool
    let method: String
    let windowId: Int?
}

struct MenuBarFocusSnapshot {
    let appPID: pid_t
    let windowId: Int?
}

func matchMenuBarItem(named name: String, items: [MenuBarItemInfo]) throws -> MenuBarItemInfo? {
    do {
        return try MenuBarItemSelector.select(named: name, from: items).candidate.value
    } catch let error as DesktopLeafSelectionError {
        if case .notFound = error {
            return nil
        }
        throw error
    }
}
