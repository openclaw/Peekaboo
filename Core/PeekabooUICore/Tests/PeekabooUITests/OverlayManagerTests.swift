import SwiftUI
import Testing
@testable import PeekabooUICore

struct OverlayManagerTests {
    private let windowBounds = CGRect(x: -150, y: 40, width: 300, height: 200)

    @MainActor
    private func inspect(_ level: OverlayManager.DetailLevel, roles: [String]) -> [OverlayManager.UIElement] {
        let manager = OverlayManager(enableMonitoring: false)
        manager.detailLevel = level
        return manager.detectElements(
            windows: [0],
            role: { roles[$0] },
            frame: { _ in self.windowBounds },
            children: { $0 + 1 < roles.count ? [$0 + 1] : [] })
        { _, role, parent in
            OverlayManager.UIElement(
                role: role, title: nil, label: nil, value: nil, description: nil, frame: .zero,
                isActionable: false, elementID: "", appBundleID: "test", roleDescription: nil,
                help: nil, isEnabled: true, isFocused: false, children: [], parentID: parent,
                className: nil, identifier: nil, selectedText: nil, numberOfCharacters: nil, keyboardShortcut: nil)
        }
    }

    @MainActor
    @Test
    func `excluded containers still expose controls`() {
        let roles = ["AXWindow", "AXGroup", "AXButton"]
        let essential = self.inspect(.essential, roles: roles)
        #expect(essential.map(\.role) == ["AXButton"])
        #expect(essential.first?.parentID == nil)
        #expect(essential.first?.windowFrame == self.windowBounds)
        let moderate = self.inspect(.moderate, roles: roles)
        #expect(moderate.map(\.role) == ["AXWindow", "AXButton"])
        #expect(moderate.last?.parentID == moderate.first?.id)
    }

    @MainActor
    @Test
    func `assigning display identifiers preserves parent identity`() throws {
        let elements = self.inspect(.all, roles: ["AXWindow", "AXGroup", "AXButton"])
        try #require(elements.count == 3)
        #expect(elements[1].parentID == elements[0].id)
        #expect(elements[2].parentID == elements[1].id)
        #expect(elements[2].elementID == "B1")
    }

    @MainActor
    @Test
    func `role styles and prefixes`() throws {
        let roles: [ElementCategory: [String]] = [
            .button: ["AXButton", "AXPopUpButton"], .textInput: ["AXTextField", "AXTextArea"],
            .link: ["AXLink"], .text: ["AXStaticText", "AXUnknown"], .slider: ["AXSlider"],
            .checkbox: ["AXCheckBox"], .radioButton: ["AXRadioButton"],
            .menu: ["AXMenu", "AXMenuItem", "AXMenuBar"],
            .container: ["AXGroup", "AXTable", "AXOutline", "AXScrollArea"],
        ]
        for (category, names) in roles {
            let style = InspectorVisualizationPreset().style(for: category, state: .normal)
            for name in names {
                let element = try #require(self.inspect(.all, roles: [name]).first)
                #expect(element.category == category)
                #expect(element.elementID == category.idPrefix + "1")
                #expect(element.color == Color(cgColor: style.primaryColor))
            }
        }
    }

    @MainActor
    @Test
    func `Defaults are configured for all applications`() {
        let manager = OverlayManager()
        defer { manager.cleanup() }

        #expect(manager.hoveredElement == nil)
        #expect(manager.selectedElement == nil)
        #expect(manager.applications.isEmpty)
        #expect(manager.isOverlayActive == false)
        #expect(manager.selectedAppMode == .all)
        #expect(manager.selectedAppBundleID == nil)
        #expect(manager.detailLevel == .moderate)
    }

    @MainActor
    @Test
    func `Selection mode updates trigger refresh`() {
        let manager = OverlayManager()
        defer { manager.cleanup() }

        manager.setAppSelectionMode(.single, bundleID: "com.example.test")

        #expect(manager.selectedAppMode == .single)
        #expect(manager.selectedAppBundleID == "com.example.test")
    }

    @MainActor
    @Test
    func `Detail level updates`() {
        let manager = OverlayManager()
        defer { manager.cleanup() }

        manager.setDetailLevel(.all)

        #expect(manager.detailLevel == .all)
    }
}
