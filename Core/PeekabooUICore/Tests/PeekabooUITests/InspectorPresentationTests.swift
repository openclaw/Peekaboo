import AppKit
import Testing
@testable import PeekabooUICore

@MainActor
struct InspectorPresentationTests {
    @Test
    func `toggle shows and hides overlays for the Inspector's own inventory`() {
        let (presentation, controller) = self.makePresentation()
        presentation.updateOverlay(enabled: true, permission: .granted)
        presentation.isOverlayActive = true
        #expect(presentation.overlayManager.isOverlayActive)
        #expect(controller.events == [.hide, .show])

        presentation.isOverlayActive = false
        #expect(!presentation.overlayManager.isOverlayActive)
        #expect(controller.events == [.hide, .show, .hide])
    }

    @Test
    func `initial visibility is synchronized once and each window closes independently`() {
        let (first, firstController) = self.makePresentation(active: true)
        let (second, secondController) = self.makePresentation(active: true)
        first.updateOverlay(enabled: true, permission: .granted)
        second.updateOverlay(enabled: true, permission: .granted)
        first.updateOverlay(enabled: true, permission: .granted)
        first.stop()
        first.stop()

        #expect(firstController.events == [.show, .remove])
        #expect(!first.overlayManager.isOverlayActive)
        #expect(secondController.events == [.show])
        #expect(second.overlayManager.isOverlayActive)
    }

    @Test
    func `checking denied and disabled overlays cannot be activated`() {
        let (presentation, controller) = self.makePresentation(active: true)
        presentation.updateOverlay(enabled: true, permission: .checking)
        presentation.isOverlayActive = true
        #expect(!presentation.overlayManager.isOverlayActive)
        presentation.updateOverlay(enabled: true, permission: .denied)
        presentation.isOverlayActive = true
        #expect(!presentation.overlayManager.isOverlayActive)
        presentation.updateOverlay(enabled: false, permission: .granted)
        presentation.isOverlayActive = true
        #expect(!presentation.overlayManager.isOverlayActive)
        #expect(controller.events.isEmpty)
    }

    @Test(arguments: [true, false])
    func `revoking permission or disabling overlays removes windows and requires a fresh toggle`(revoked: Bool) {
        let (presentation, controller) = self.makePresentation(active: true)
        presentation.updateOverlay(enabled: true, permission: .granted)
        presentation.updateOverlay(enabled: revoked, permission: revoked ? .denied : .granted)
        #expect(!presentation.overlayManager.isOverlayActive)
        presentation.updateOverlay(enabled: true, permission: .granted)
        #expect(controller.events == [.show, .remove, .hide])
        presentation.isOverlayActive = true
        #expect(controller.events == [.show, .remove, .hide, .show])
    }

    private func makePresentation(active: Bool = false) -> (InspectorPresentation, RecordingController) {
        let manager = OverlayManager(enableMonitoring: false)
        manager.isOverlayActive = active
        let controller = RecordingController(overlayManager: manager, notificationCenter: NotificationCenter())
        let presentation = InspectorPresentation(overlayManager: manager) { suppliedManager in
            #expect(suppliedManager === manager)
            return controller
        }
        return (presentation, controller)
    }
}

private final class RecordingController: OverlayWindowController {
    enum Event {
        case show, hide, remove
    }

    private(set) var events: [Event] = []

    override func showOverlays() {
        self.events.append(.show)
    }

    override func hideOverlays() {
        self.events.append(.hide)
    }

    override func removeOverlays() {
        self.events.append(.remove)
    }
}
