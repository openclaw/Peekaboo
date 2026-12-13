import CoreGraphics
import Foundation
import PeekabooFoundation

extension UIAutomationSnapshot {
    mutating func applyDetectionResult(_ result: ElementDetectionResult) {
        if (self.screenshotPath ?? "").isEmpty, !result.screenshotPath.isEmpty {
            self.screenshotPath = result.screenshotPath
        }
        self.lastUpdateTime = Date()
        self.captureCoordinateContext = result.metadata.captureCoordinateContext ?? self.captureCoordinateContext

        if let context = result.metadata.windowContext {
            self.applyWindowContext(context)
        } else {
            self.focusedElement = nil
            self.applyLegacyWarnings(result.metadata.warnings)
        }

        let elements = result.elements.all
        var uiMap = [String: UIElement](minimumCapacity: elements.count)
        for element in elements {
            let uiElement = UIElement(
                id: element.id,
                elementId: "element_\(uiMap.count)",
                role: element.attributes["role"] ?? element.type.snapshotRole,
                title: element.attributes["title"],
                label: element.label,
                value: element.value,
                description: element.attributes["description"],
                help: element.attributes["help"],
                roleDescription: element.attributes["roleDescription"],
                identifier: element.attributes["identifier"],
                confidence: element.attributes["confidence"].flatMap(Double.init),
                frame: element.bounds,
                isActionable: element.isActionable,
                isEnabled: element.knownIsEnabled,
                isSelected: element.isSelected,
                isValueSettable: element.isValueSettable,
                keyboardShortcut: element.attributes["keyboardShortcut"])
            uiMap[element.id] = uiElement
        }
        self.uiMap = uiMap
    }

    private mutating func applyWindowContext(_ context: WindowContext) {
        self.applicationName = context.applicationName ?? self.applicationName
        self.applicationBundleId = context.applicationBundleId ?? self.applicationBundleId
        self.applicationProcessId = context.applicationProcessId ?? self.applicationProcessId
        self.windowTitle = context.windowTitle ?? self.windowTitle
        self.windowBounds = context.windowBounds ?? self.windowBounds
        self.windowMutationIdentity = context.windowMutationIdentity ?? self.windowMutationIdentity
        self.focusedElement = context.focusedElement
        if let windowID = context.windowID {
            self.windowID = CGWindowID(windowID)
        }
    }

    private mutating func applyLegacyWarnings(_ warnings: [String]) {
        for warning in warnings {
            if warning.hasPrefix("APP:") || warning.hasPrefix("app:") {
                self.applicationName = String(warning.dropFirst(4))
            } else if warning.hasPrefix("WINDOW:") || warning.hasPrefix("window:") {
                self.windowTitle = String(warning.dropFirst(7))
            } else if warning.hasPrefix("BOUNDS:"),
                      let boundsData = String(warning.dropFirst(7)).data(using: .utf8),
                      let bounds = try? JSONDecoder().decode(CGRect.self, from: boundsData)
            {
                self.windowBounds = bounds
            } else if warning.hasPrefix("WINDOW_ID:"),
                      let windowID = CGWindowID(String(warning.dropFirst(10)))
            {
                self.windowID = windowID
            } else if warning.hasPrefix("AX_IDENTIFIER:") {
                self.windowAXIdentifier = String(warning.dropFirst(14))
            }
        }
    }

    func detectionResult(
        snapshotId: String,
        screenshotPath: String,
        method: String,
        isDialog: Bool,
        truncationInfo: DetectionTruncationInfo?) -> ElementDetectionResult
    {
        var allElements: [DetectedElement] = []
        allElements.reserveCapacity(self.uiMap.count)

        for uiElement in self.uiMap.values {
            var attributes: [String: String] = [:]
            if let identifier = uiElement.identifier {
                attributes["identifier"] = identifier
            }
            if let shortcut = uiElement.keyboardShortcut {
                attributes["keyboardShortcut"] = shortcut
            }
            attributes["role"] = uiElement.role
            if let title = uiElement.title {
                attributes["title"] = title
            }
            if let description = uiElement.description {
                attributes["description"] = description
            }
            if let help = uiElement.help {
                attributes["help"] = help
            }
            if let roleDescription = uiElement.roleDescription {
                attributes["roleDescription"] = roleDescription
            }
            if let confidence = uiElement.confidence {
                attributes["confidence"] = String(format: "%.2f", confidence)
            }
            attributes["isActionable"] = String(uiElement.isActionable)
            attributes["axEnabledKnown"] = String(uiElement.isEnabled != nil)
            if let isValueSettable = uiElement.isValueSettable {
                attributes["isValueSettable"] = String(isValueSettable)
            }
            let detectedElement = DetectedElement(
                id: uiElement.id,
                type: self.convertRoleToElementType(uiElement.role),
                label: uiElement.label ?? uiElement.title,
                value: uiElement.value,
                bounds: uiElement.frame,
                isEnabled: uiElement.isEnabled ?? uiElement.isActionable,
                isSelected: uiElement.isSelected,
                attributes: attributes)
            allElements.append(detectedElement)
        }

        let elements = self.organizeElementsByType(allElements)
        let metadata = DetectionMetadata(
            detectionTime: Date().timeIntervalSince(self.lastUpdateTime),
            elementCount: self.uiMap.count,
            method: method,
            warnings: self.buildWarnings(),
            windowContext: self.windowContext(),
            isDialog: isDialog,
            truncationInfo: truncationInfo,
            captureCoordinateContext: self.captureCoordinateContext)

        return ElementDetectionResult(
            snapshotId: snapshotId,
            screenshotPath: screenshotPath,
            elements: elements,
            metadata: metadata)
    }

    private func convertRoleToElementType(_ role: String) -> ElementType {
        switch role {
        case "AXButton": .button
        case "AXTextField", "AXTextArea": .textField
        case "AXLink": .link
        case "AXImage": .image
        case "AXGroup": .group
        case "AXSlider": .slider
        case "AXCheckBox": .checkbox
        case "AXMenu": .menu
        case "AXMenuItem": .menuItem
        case "AXStaticText": .staticText
        case "AXRadioButton": .radioButton
        case "AXWindow": .window
        case "AXDialog": .dialog
        default: .other
        }
    }

    private func organizeElementsByType(_ elements: [DetectedElement]) -> DetectedElements {
        var buttons: [DetectedElement] = []
        var textFields: [DetectedElement] = []
        var links: [DetectedElement] = []
        var images: [DetectedElement] = []
        var groups: [DetectedElement] = []
        var sliders: [DetectedElement] = []
        var checkboxes: [DetectedElement] = []
        var menus: [DetectedElement] = []
        var other: [DetectedElement] = []

        for element in elements {
            switch element.type {
            case .button: buttons.append(element)
            case .textField: textFields.append(element)
            case .link: links.append(element)
            case .image: images.append(element)
            case .group: groups.append(element)
            case .slider: sliders.append(element)
            case .checkbox: checkboxes.append(element)
            case .menu, .menuItem: menus.append(element)
            case .other, .staticText, .radioButton, .window, .dialog: other.append(element)
            }
        }

        return DetectedElements(
            buttons: buttons,
            textFields: textFields,
            links: links,
            images: images,
            groups: groups,
            sliders: sliders,
            checkboxes: checkboxes,
            menus: menus,
            other: other)
    }

    private func buildWarnings() -> [String] {
        var warnings: [String] = []
        if let appName = self.applicationName {
            warnings.append("APP:\(appName)")
        }
        if let windowTitle = self.windowTitle {
            warnings.append("WINDOW:\(windowTitle)")
        }
        if let windowBounds = self.windowBounds,
           let boundsData = try? JSONEncoder().encode(windowBounds),
           let boundsString = String(data: boundsData, encoding: .utf8)
        {
            warnings.append("BOUNDS:\(boundsString)")
        }
        if let windowID = self.windowID {
            warnings.append("WINDOW_ID:\(windowID)")
        }
        if let axIdentifier = self.windowAXIdentifier {
            warnings.append("AX_IDENTIFIER:\(axIdentifier)")
        }
        return warnings
    }

    private func windowContext() -> WindowContext? {
        guard self.applicationName != nil ||
            self.applicationBundleId != nil ||
            self.applicationProcessId != nil ||
            self.windowTitle != nil ||
            self.windowID != nil ||
            self.windowBounds != nil ||
            self.windowMutationIdentity != nil
            || self.focusedElement != nil
        else {
            return nil
        }

        return WindowContext(
            applicationName: self.applicationName,
            applicationBundleId: self.applicationBundleId,
            applicationProcessId: self.applicationProcessId,
            windowTitle: self.windowTitle,
            windowID: self.windowID.map(Int.init),
            windowBounds: self.windowBounds,
            windowMutationIdentity: self.windowMutationIdentity,
            focusedElement: self.focusedElement)
    }
}

extension ElementType {
    var snapshotRole: String {
        switch self {
        case .button: "AXButton"
        case .textField: "AXTextField"
        case .link: "AXLink"
        case .image: "AXImage"
        case .group: "AXGroup"
        case .slider: "AXSlider"
        case .checkbox: "AXCheckBox"
        case .menu: "AXMenu"
        case .staticText: "AXStaticText"
        case .radioButton: "AXRadioButton"
        case .menuItem: "AXMenuItem"
        case .window: "AXWindow"
        case .dialog: "AXDialog"
        case .other: "AXUnknown"
        }
    }
}
