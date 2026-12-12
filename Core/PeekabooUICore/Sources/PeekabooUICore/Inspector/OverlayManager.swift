import AppKit
import AXorcist
import Observation
import os.log
import PeekabooCore
import PeekabooFoundation
import SwiftUI

/// Manages visual overlays for UI element inspection
@MainActor
@Observable
public final class OverlayManager {
    @ObservationIgnored
    private let logger = Logger(subsystem: "boo.peekaboo.ui", category: "OverlayManager")

    // MARK: - Public Properties

    public var hoveredElement: UIElement?
    public var selectedElement: UIElement?
    public var applications: [ApplicationInfo] = []
    public var isOverlayActive: Bool = false
    public var currentMouseLocation: CGPoint = .zero
    public var selectedAppMode: AppSelectionMode = .all
    public var selectedAppBundleID: String?
    public var detailLevel: DetailLevel = .moderate

    // MARK: - Types

    public enum AppSelectionMode {
        case all
        case single
    }

    public enum DetailLevel {
        case essential // Only buttons, links, inputs
        case moderate // Include rows, cells
        case all // Everything
    }

    public struct ApplicationInfo: Identifiable {
        public let id = UUID()
        public let bundleIdentifier: String
        public let name: String
        public let processID: pid_t
        public let icon: NSImage?
        public var elements: [UIElement] = []

        public init(bundleIdentifier: String, name: String, processID: pid_t, icon: NSImage?) {
            self.bundleIdentifier = bundleIdentifier
            self.name = name
            self.processID = processID
            self.icon = icon
        }
    }

    public struct UIElement: Identifiable {
        public let id = UUID()
        public let role: String
        public let title: String?
        public let label: String?
        public let value: String?
        public let description: String?
        public let frame: CGRect
        public let isActionable: Bool
        public fileprivate(set) var elementID: String
        fileprivate(set) var windowFrame: CGRect?
        public let appBundleID: String

        public let roleDescription: String?
        public let help: String?
        public let isEnabled: Bool
        public let isFocused: Bool
        public let children: [UUID]
        public let parentID: UUID?
        public let className: String?
        public let identifier: String?
        public let selectedText: String?
        public let numberOfCharacters: Int?
        public let keyboardShortcut: String?

        public var displayName: String {
            self.title ?? self.label ?? self.value ?? self.description ?? self.help ?? self.role
        }

        @MainActor
        public var color: Color {
            let style = InspectorVisualizationPreset().style(
                for: self.category,
                state: self.isEnabled ? .normal : .disabled)
            return Color(cgColor: style.primaryColor)
        }

        var category: ElementCategory {
            switch self.role {
            case "AXButton", "AXPopUpButton":
                .button
            case "AXTextField", "AXTextArea":
                .textInput
            case "AXLink":
                .link
            case "AXStaticText":
                .text
            case "AXGroup":
                .container
            case "AXSlider":
                .slider
            case "AXCheckBox":
                .checkbox
            case "AXRadioButton":
                .radioButton
            case "AXMenu", "AXMenuItem", "AXMenuBar":
                .menu
            case "AXTable", "AXOutline", "AXScrollArea":
                .container
            default:
                .text
            }
        }
    }

    // MARK: - Private Properties

    @ObservationIgnored
    private var eventMonitor: Any?
    @ObservationIgnored
    private var localEventMonitor: Any?
    @ObservationIgnored
    private var updateTimer: Timer?
    @ObservationIgnored
    private var refreshTask: Task<Void, Never>?
    @ObservationIgnored
    private var refreshPending = false
    @ObservationIgnored
    private var overlayWindows: [String: NSWindow] = [:] // Bundle ID -> Window
    @ObservationIgnored
    private let idGenerator = ElementIDGenerator()
    @ObservationIgnored
    private let autoRefreshApplications: Bool

    // MARK: - Initialization

    public init(enableMonitoring: Bool = true) {
        self.autoRefreshApplications = enableMonitoring
        if enableMonitoring {
            self.setupEventMonitoring()
        }
    }

    /// Clean up resources - must be called before releasing the manager
    public func cleanup() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            self.eventMonitor = nil
        }
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            self.localEventMonitor = nil
        }
        self.updateTimer?.invalidate()
        self.updateTimer = nil
        self.refreshTask?.cancel()
        self.refreshTask = nil
    }

    // MARK: - Public Methods

    public func setAppSelectionMode(_ mode: AppSelectionMode, bundleID: String? = nil) {
        self.selectedAppMode = mode
        self.selectedAppBundleID = bundleID
        if self.autoRefreshApplications {
            self.refreshAllApplications()
        }
    }

    public func setDetailLevel(_ level: DetailLevel) {
        self.detailLevel = level
        if self.autoRefreshApplications {
            self.refreshAllApplications()
        }
    }

    public func refreshAllApplications() {
        self.refreshTask?.cancel()
        self.refreshTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.refreshPending = false
            await self.updateApplicationList()
            guard !Task.isCancelled else { return }
            self.refreshTask = nil
            if self.refreshPending, self.isOverlayActive {
                self.refreshAllApplications()
            }
        }
    }

    // MARK: - Private Methods

    private func setupEventMonitoring() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown]
        // Global monitors do not receive events delivered to this app, and the
        // overlay ignores the mouse so other apps never reach a local monitor.
        self.eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let eventType = event.type
            Task { @MainActor in
                await self?.handleOverlayMouse(eventType)
            }
        }
        self.localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let eventType = event.type
            Task { @MainActor in
                await self?.handleOverlayMouse(eventType)
            }
            return event
        }

        self.updateTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isOverlayActive else { return }
                if self.refreshTask == nil {
                    self.refreshAllApplications()
                } else {
                    self.refreshPending = true
                }
            }
        }
    }

    private func updateApplicationList() async {
        let runningApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }

        var newApplications: [ApplicationInfo] = []

        for app in runningApps {
            guard !Task.isCancelled else { return }
            guard let bundleID = app.bundleIdentifier else { continue }

            if self.selectedAppMode == .single, bundleID != self.selectedAppBundleID {
                continue
            }

            var appInfo = ApplicationInfo(
                bundleIdentifier: bundleID,
                name: app.localizedName ?? "Unknown",
                processID: app.processIdentifier,
                icon: app.icon)

            if let axApp = Element.application(for: app.processIdentifier) {
                appInfo.elements = await self.detectElements(
                    windows: axApp.windows() ?? [],
                    role: { $0.role() },
                    frame: { $0.frame() ?? .zero },
                    children: { $0.children() ?? [] },
                    makeElement: { self.createUIElement(from: $0, role: $1, appBundleID: bundleID, parentID: $2) })
            }

            newApplications.append(appInfo)
            await Task.yield()
        }

        guard !Task.isCancelled else { return }
        self.applications = newApplications
    }

    func detectElements<Node>(
        windows: [Node],
        role: (Node) -> String?,
        frame: (Node) -> CGRect,
        children: (Node) -> [Node],
        makeElement: (Node, String, UUID?) -> UIElement) async -> [UIElement]
    {
        var elements: [UIElement] = []
        var deadline = ContinuousClock.now + .milliseconds(8)
        for window in windows {
            let start = elements.count
            var pending: [(Node, UUID?)] = [(window, nil)]
            while let (node, parentID) = pending.popLast() {
                if ContinuousClock.now >= deadline {
                    await Task.yield()
                    deadline = .now + .milliseconds(8)
                }
                guard !Task.isCancelled else { return [] }
                guard let role = role(node) else { continue }
                var ancestor = parentID
                if self.shouldIncludeElement(role: role) {
                    var element = makeElement(node, role, parentID)
                    element.elementID = self.idGenerator.generateID(for: element.category)
                    elements.append(element)
                    ancestor = element.id
                }
                for child in children(node).reversed() {
                    pending.append((child, ancestor))
                }
            }
            if start < elements.count {
                // Essential hides the window, but hover ordering still needs its AX bounds.
                elements[start].windowFrame = self.detailLevel == .essential ? frame(window) : elements[start].frame
            }
        }
        return elements
    }

    private func shouldIncludeElement(role: String) -> Bool {
        switch self.detailLevel {
        case .essential:
            ["AXButton", "AXTextField", "AXTextArea", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton"]
                .contains(role)
        case .moderate:
            !["AXGroup", "AXStaticText", "AXImage"].contains(role)
        case .all:
            true
        }
    }

    private func createUIElement(
        from element: Element,
        role: String,
        appBundleID: String,
        parentID: UUID?) -> UIElement
    {
        let frame = element.frame() ?? .zero
        let isEnabled = element.isEnabled() ?? true

        return UIElement(
            role: role,
            title: element.title(),
            label: element.label(),
            value: element.value() as? String,
            description: element.descriptionText(),
            frame: frame,
            isActionable: element.isActionSupported("AXPress"),
            elementID: "",
            appBundleID: appBundleID,
            roleDescription: element.roleDescription(),
            help: element.help(),
            isEnabled: isEnabled,
            isFocused: element.isFocused() ?? false,
            children: [],
            parentID: parentID,
            className: nil,
            identifier: element.identifier(),
            selectedText: element.selectedText(),
            numberOfCharacters: element.numberOfCharacters(),
            keyboardShortcut: element.keyboardShortcut())
    }

    private func handleOverlayMouse(_ eventType: NSEvent.EventType) async {
        self.currentMouseLocation = NSEvent.mouseLocation
        guard self.isOverlayActive else { return }
        if eventType == .mouseMoved {
            await self.updateHoveredElement()
        } else if eventType == .leftMouseDown, let hovered = self.hoveredElement {
            self.selectedElement = hovered
        }
    }

    private func updateHoveredElement() async {
        let mouseLocation = OverlayHitTesting.accessibilityPoint(
            fromAppKit: NSEvent.mouseLocation,
            primaryScreen: NSScreen.screens.first { $0.frame.origin == .zero }?.frame)
        let hit = self.elementAtPoint(
            mouseLocation,
            onScreenFrontToBack: self.onScreenWindows(),
            frontmostPID: NSWorkspace.shared.frontmostApplication.map { Int($0.processIdentifier) })
        if self.hoveredElement?.id != hit?.id {
            self.hoveredElement = hit
        }
    }

    func elementAtPoint(
        _ point: CGPoint,
        onScreenFrontToBack: [(ownerPID: Int, bounds: CGRect)],
        frontmostPID: Int?) -> UIElement?
    {
        let groups = self.elementGroups()
        let groupFrames = groups.map { $0.elements.map(\.frame) }
        let layers = OverlayHitTesting.hoverLayers(
            elementGroups: groups.map { (ownerPID: Int($0.pid), frames: [$0.windowFrame]) },
            onScreenFrontToBack: onScreenFrontToBack,
            frontmostPID: frontmostPID)
        guard let hit = OverlayHitTesting.hoveredElement(
            containing: point,
            layers: layers,
            groupFrames: groupFrames),
            groups[hit.group].elements.indices.contains(hit.element)
        else { return nil }
        return groups[hit.group].elements[hit.element]
    }

    private func elementGroups() -> [(pid: pid_t, windowFrame: CGRect, elements: [UIElement])] {
        var groups: [(pid: pid_t, windowFrame: CGRect, elements: [UIElement])] = []
        for app in self.applications {
            var current: [UIElement] = []
            for element in app.elements {
                if element.windowFrame != nil, let root = current.first {
                    groups.append((app.processID, root.windowFrame ?? root.frame, current))
                    current = []
                }
                current.append(element)
            }
            if let root = current.first {
                groups.append((app.processID, root.windowFrame ?? root.frame, current))
            }
        }
        return groups
    }

    private func onScreenWindows() -> [(ownerPID: Int, bounds: CGRect)] {
        guard let info = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        var windows: [(ownerPID: Int, bounds: CGRect)] = []
        // Keep every level: floating palettes and modal panels sit above normal windows.
        // The Inspector's own overlays and fully transparent windows hide nothing.
        let inspectorPID = Int(ProcessInfo.processInfo.processIdentifier)
        for dict in info {
            guard let pid = (dict[kCGWindowOwnerPID as String] as? NSNumber)?.intValue,
                  pid != inspectorPID,
                  ((dict[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0
            else { continue }
            guard let boundsDict = dict[kCGWindowBounds as String] as? [String: Any] else { continue }
            let bounds = CGRect(
                x: (boundsDict["X"] as? NSNumber)?.doubleValue ?? 0,
                y: (boundsDict["Y"] as? NSNumber)?.doubleValue ?? 0,
                width: (boundsDict["Width"] as? NSNumber)?.doubleValue ?? 0,
                height: (boundsDict["Height"] as? NSNumber)?.doubleValue ?? 0)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            windows.append((pid, bounds))
        }
        return windows
    }
}

extension OverlayManager: ObservableObject {}
