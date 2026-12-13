import PeekabooCore
import PeekabooUICore
import PeekabooVisualizer
import SwiftUI
import Testing

@Suite(.tags(.ui, .unit))
@MainActor
final class OverlayManagerTests {
    var manager: OverlayManager!
    init() {
        self.manager = OverlayManager(enableMonitoring: false)
    }

    @Test
    func `Manager initializes with default state`() {
        #expect(self.manager.hoveredElement == nil)
        #expect(self.manager.selectedElement == nil)
        #expect(self.manager.applications.isEmpty)
        #expect(self.manager.isOverlayActive == false)
        #expect(self.manager.selectedAppMode == .all)
        #expect(self.manager.detailLevel == .moderate)
    }

    @Test
    func `App selection mode can be changed`() {
        self.manager.setAppSelectionMode(.single, bundleID: "com.apple.finder")
        #expect(self.manager.selectedAppMode == .single)
        #expect(self.manager.selectedAppBundleID == "com.apple.finder")

        self.manager.setAppSelectionMode(.all)
        #expect(self.manager.selectedAppMode == .all)
        #expect(self.manager.selectedAppBundleID == nil)
    }

    @Test
    func `Detail level can be changed`() {
        self.manager.setDetailLevel(.essential)
        #expect(self.manager.detailLevel == .essential)

        self.manager.setDetailLevel(.all)
        #expect(self.manager.detailLevel == .all)
    }

    @Test
    func `Visualizer host settings expose the collapsed v4 surface`() {
        let settings: any VisualizerSettingsProviding = StubVisualizerSettings()

        #expect(settings.visualizerEnabled)
        #expect(settings.agentCursorEnabled)
        #expect(settings.inputHUDEnabled)
        #expect(settings.captureIndicatorsEnabled)
    }
}

@MainActor
private final class StubVisualizerSettings: VisualizerSettingsProviding {
    var visualizerEnabled = true
    var visualizerAnimationSpeed = 1.0
    var visualizerEffectIntensity = 1.0
    var agentCursorEnabled = true
    var inputHUDEnabled = true
    var captureIndicatorsEnabled = true
}
