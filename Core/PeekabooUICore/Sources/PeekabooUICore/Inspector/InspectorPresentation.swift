import SwiftUI

@MainActor
final class InspectorPresentation: ObservableObject {
    let overlayManager: OverlayManager
    private let controller: OverlayWindowController

    init(
        overlayManager: OverlayManager = OverlayManager(),
        makeController: (OverlayManager) -> OverlayWindowController = { OverlayWindowController(overlayManager: $0) })
    {
        self.overlayManager = overlayManager
        self.controller = makeController(overlayManager)
    }

    isolated deinit {
        self.overlayManager.cleanup()
    }

    @Published private(set) var canShowOverlay = false

    var isOverlayActive: Bool {
        get { self.overlayManager.isOverlayActive }
        set {
            guard self.canShowOverlay, newValue != self.overlayManager.isOverlayActive else { return }
            self.overlayManager.isOverlayActive = newValue
            self.controller.updateVisibility()
        }
    }

    func updateOverlay(enabled: Bool, permission: InspectorView.PermissionStatus) {
        guard enabled, permission == .granted else {
            self.stop()
            return
        }
        guard !self.canShowOverlay else { return }
        self.canShowOverlay = true
        self.controller.startMonitoringScreenChanges()
        self.controller.updateVisibility()
    }

    func stop() {
        self.overlayManager.isOverlayActive = false
        guard self.canShowOverlay else { return }
        self.canShowOverlay = false
        self.controller.stopMonitoringScreenChanges()
        self.controller.removeOverlays()
    }
}
