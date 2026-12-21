import AppKit
import ApplicationServices
@preconcurrency import AXorcist
import Foundation
import PeekabooFoundation

@MainActor
struct ClickFocusProbe {
    let resolve: (DetectedElement, WindowContext) -> (any AutomationElementRepresenting)?
    var foregroundFocus: (pid_t) -> FocusedElementIdentity? = { pid in
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == pid,
              let keyWindow = DetachedExactWindowFocusReader.readKeyWindow(processIdentifier: pid),
              !keyWindow.hasSheet,
              let focused = AXApp(app).element.focusedUIElement(),
              let identity = AutomationElement(focused).focusedElementIdentity,
              identity.windowID == keyWindow.windowID
        else { return nil }
        return identity
    }

    var hitsField: (CGPoint, any AutomationElementRepresenting) -> Bool = { point, field in
        guard let receiver = field.underlyingAXElement else { return false }
        var hit: AXUIElement?
        return AXUIElementCopyElementAtPosition(
            AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success &&
            hit.map { CFEqual($0, receiver) } == true
    }
}

@MainActor
struct ClickFocusRecovery {
    private let field: any AutomationElementRepresenting
    private let identity: FocusedElementIdentity
    private let window: UIAutomationTarget.ExactWindow
    private let initialFocus: FocusedElementIdentity
    private let probe: ClickFocusProbe
    private let windowIsCurrent: (WindowMutationIdentity, CGRect) -> Bool

    init?(
        field: any AutomationElementRepresenting,
        identity: FocusedElementIdentity,
        window: UIAutomationTarget.ExactWindow,
        point: CGPoint,
        probe: ClickFocusProbe,
        windowIsCurrent: @escaping (WindowMutationIdentity, CGRect) -> Bool)
    {
        guard identity.processIdentifier == window.identity.ownerProcessIdentifier,
              identity.windowID == window.identity.windowID,
              field.anchorPoint == point, window.bounds.contains(point),
              Self.isEditable(field), field.focusedState == false,
              let focus = probe.foregroundFocus(identity.processIdentifier),
              focus.processIdentifier == identity.processIdentifier, focus.windowID == identity.windowID,
              focus != identity, windowIsCurrent(window.identity, window.bounds)
        else { return nil }
        self.field = field
        self.identity = identity
        self.window = window
        self.initialFocus = focus
        self.probe = probe
        self.windowIsCurrent = windowIsCurrent
    }

    private static func isEditable(_ field: any AutomationElementRepresenting) -> Bool {
        guard field.isEnabled else { return false }
        if let native = field.underlyingAXElement, let editable = Element(native).isEditable() {
            return editable
        }
        return field.isValueSettable
    }

    private func needsFocus() throws -> Bool {
        try Task.checkCancellation()
        guard self.field.focusedElementIdentity == self.identity, Self.isEditable(self.field),
              let current = self.probe.foregroundFocus(self.identity.processIdentifier),
              let focused = self.field.focusedState,
              self.windowIsCurrent(self.window.identity, self.window.bounds)
        else { throw ActionInputError.staleElement }
        if focused, current == self.identity {
            return false
        }
        guard !focused, current == self.initialFocus else { throw ActionInputError.staleElement }
        return true
    }

    func recover(
        at point: CGPoint,
        actionDriver: (any ActionInputDriving)?,
        click: (CGPoint) async throws -> Void) async throws
    {
        guard try self.needsFocus() else { return }
        if let actionDriver, self.field.isFocusedSettable {
            let result = try await actionDriver.tryFocus(element: self.field, beforeMutation: {
                guard try self.needsFocus() else { throw ActionInputError.staleElement }
            })
            guard result.focusedElement == self.identity, try !self.needsFocus() else {
                throw FocusedElementReceiptError.focusNotConfirmed
            }
            return
        }

        // SwiftUI may report the field frame about 30 points below its editable region.
        for offset: CGFloat in [-29, -24, -34, -20] {
            let candidate = CGPoint(x: point.x, y: point.y + offset)
            try Task.checkCancellation()
            guard self.window.bounds.contains(candidate), self.probe.hitsField(candidate, self.field) else { continue }
            guard try self.needsFocus() else { return }
            try Task.checkCancellation()
            try await click(candidate)
            try await Task.sleep(for: .milliseconds(60))
            guard try self.needsFocus() else { return }
        }
    }
}
