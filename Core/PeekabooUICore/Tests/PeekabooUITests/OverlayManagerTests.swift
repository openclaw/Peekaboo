import SwiftUI
import Testing
@testable import PeekabooUICore

struct OverlayManagerTests {
    private let windowBounds = CGRect(x: -150, y: 40, width: 300, height: 200)

    @MainActor
    private func inspect(_ level: OverlayManager.DetailLevel, roles: [String]) async -> [OverlayManager.UIElement] {
        let manager = OverlayManager(enableMonitoring: false)
        manager.detailLevel = level
        return await manager.detectElements(
            windows: [0],
            role: { roles[$0] },
            frame: { _ in self.windowBounds },
            children: { $0 + 1 < roles.count ? [$0 + 1] : [] },
            makeElement: { self.element($1, frame: .zero, parent: $2) })
    }

    private func element(_ role: String, frame: CGRect, parent: UUID?) -> OverlayManager.UIElement {
        OverlayManager.UIElement(
            role: role, title: nil, label: nil, value: nil, description: nil, frame: frame,
            isActionable: false, elementID: "", appBundleID: "test", roleDescription: nil,
            help: nil, isEnabled: true, isFocused: false, children: [], parentID: parent,
            className: nil, identifier: nil, selectedText: nil, numberOfCharacters: nil, keyboardShortcut: nil)
    }

    @MainActor
    @Test
    func `front window wins over overlapping controls at filtered detail levels`() async {
        let back = self.windowBounds
        let front = back.offsetBy(dx: 25, dy: 25)
        let first = CGRect(x: 0, y: 80, width: 20, height: 20)
        let second = first.offsetBy(dx: 40, dy: 0)
        let frames = [back, first, second, front, first, second]
        let roles = ["AXWindow", "AXButton", "AXButton", "AXWindow", "AXLink", "AXLink"]
        for level in [OverlayManager.DetailLevel.essential, .moderate] {
            let manager = OverlayManager(enableMonitoring: false)
            manager.detailLevel = level
            var app = OverlayManager.ApplicationInfo(bundleIdentifier: "test", name: "Test", processID: 42, icon: nil)
            app.elements = await manager.detectElements(
                windows: [0, 3], role: { roles[$0] }, frame: { frames[$0] },
                children: { roles[$0] == "AXWindow" ? [$0 + 1, $0 + 2] : [] },
                makeElement: { self.element($1, frame: frames[$0], parent: $2) })
            manager.applications = [app]
            for control in [first, second] {
                let hit = manager.elementAtPoint(
                    CGPoint(x: control.midX, y: control.midY),
                    onScreenFrontToBack: [(42, front), (42, back)], frontmostPID: 42)
                #expect(hit?.role == "AXLink")
            }
        }
    }

    @MainActor
    @Test
    func `excluded containers still expose controls`() async {
        let roles = ["AXWindow", "AXGroup", "AXButton"]
        let essential = await self.inspect(.essential, roles: roles)
        #expect(essential.map(\.role) == ["AXButton"])
        #expect(essential.first?.parentID == nil)
        #expect(essential.first?.windowFrame == self.windowBounds)
        let moderate = await self.inspect(.moderate, roles: roles)
        #expect(moderate.map(\.role) == ["AXWindow", "AXButton"])
        #expect(moderate.last?.parentID == moderate.first?.id)
    }

    @MainActor
    @Test
    func `assigning display identifiers preserves parent identity`() async throws {
        let elements = await self.inspect(.all, roles: ["AXWindow", "AXGroup", "AXButton"])
        try #require(elements.count == 3)
        #expect(elements[1].parentID == elements[0].id)
        #expect(elements[2].parentID == elements[1].id)
        #expect(elements[2].elementID == "B1")
    }

    @MainActor
    @Test
    func `role styles and prefixes`() async throws {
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
                let elements = await self.inspect(.all, roles: [name])
                let element = try #require(elements.first)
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
