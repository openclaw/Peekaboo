//
//  ToolFormatterRegistry.swift
//  PeekabooCore
//

import Foundation

public final class ToolFormatterRegistry: @unchecked Sendable {
    public static let shared = ToolFormatterRegistry()

    private var formatters: [ToolType: any ToolFormatter] = [:]

    // MARK: - Initialization

    public init() {
        self.registerAllFormatters()
    }

    // MARK: - Registration

    private func registerAllFormatters() {
        let appFormatter = ApplicationToolFormatter(toolType: .launchApp)
        self.register(appFormatter, for: [
            .app, .list,
            .launchApp, .listApps, .quitApp, .focusApp, .hideApp, .unhideApp, .switchApp,
        ])

        let visionFormatter = VisionToolFormatter(toolType: .see)
        self.register(visionFormatter, for: [.see, .image, .capture, .screenshot, .windowCapture, .analyze])

        let uiFormatter = UIAutomationToolFormatter(toolType: .click)
        self.register(uiFormatter, for: [
            .click,
            .type, .paste, .scroll, .hotkey, .press,
            .move,
        ])

        let menuSystemFormatter = MenuSystemToolFormatter(toolType: .menuClick)
        self.register(menuSystemFormatter, for: [
            .menu, .dialog, .dock,
            .menuClick, .listMenus,
            .dialogInput, .dialogClick,
        ])

        let systemFormatter = SystemToolFormatter(toolType: .shell)
        self.register(systemFormatter, for: [
            .browser, .permissions, .sleep, .agent,
            .shell, .wait, .clipboard, .copyToClipboard, .pasteFromClipboard,
        ])

        let dockFormatter = DockToolFormatter(toolType: .listDock)
        self.register(dockFormatter, for: [
            .listDock, .dockClick, .dockLaunch,
        ])

        let windowFormatter = WindowToolFormatter(toolType: .focusWindow)
        self.register(windowFormatter, for: [
            .window, .space,
            .focusWindow, .resizeWindow, .listWindows,
            .minimizeWindow, .maximizeWindow, .listScreens,
            .listSpaces, .switchSpace, .moveWindowToSpace,
        ])

        let elementFormatter = ElementToolFormatter(toolType: .findElement)
        self.register(
            elementFormatter,
            for: [
                .setValue,
                .selectText,
                .action,
                .performAction,
                .findElement,
                .listElements,
                .focused,
                .inspectUI,
                .verifyState,
            ])

        let commFormatter = CommunicationToolFormatter(toolType: .taskCompleted)
        self.register(commFormatter, for: [.done, .taskCompleted, .needMoreInformation, .needInfo])

        self.registerRemainingTools()
    }

    private func registerRemainingTools() {
        for toolType in ToolType.allCases where self.formatters[toolType] == nil {
            let formatter = self.createDefaultFormatter(for: toolType)
            self.formatters[toolType] = formatter
        }
    }

    private func createDefaultFormatter(for toolType: ToolType) -> any ToolFormatter {
        switch toolType.category {
        case .vision:
            VisionToolFormatter(toolType: toolType)
        case .automation:
            UIAutomationToolFormatter(toolType: toolType)
        case .ui:
            UIAutomationToolFormatter(toolType: toolType)
        case .app:
            ApplicationToolFormatter(toolType: toolType)
        case .application:
            ApplicationToolFormatter(toolType: toolType)
        case .window:
            WindowToolFormatter(toolType: toolType)
        case .menu:
            MenuSystemToolFormatter(toolType: toolType)
        case .dialog:
            MenuSystemToolFormatter(toolType: toolType)
        case .dock:
            DockToolFormatter(toolType: toolType)
        case .element:
            ElementToolFormatter(toolType: toolType)
        case .query:
            ElementToolFormatter(toolType: toolType)
        case .system, .browser:
            SystemToolFormatter(toolType: toolType)
        case .completion:
            CommunicationToolFormatter(toolType: toolType)
        }
    }

    private func register(_ formatter: any ToolFormatter, for toolTypes: [ToolType]) {
        for toolType in toolTypes {
            let specificFormatter = self.createFormatterInstance(formatter, for: toolType)
            self.formatters[toolType] = specificFormatter
        }
    }

    private func createFormatterInstance(_ formatter: any ToolFormatter, for toolType: ToolType) -> any ToolFormatter {
        switch formatter {
        case is ApplicationToolFormatter:
            ApplicationToolFormatter(toolType: toolType)
        case is VisionToolFormatter:
            VisionToolFormatter(toolType: toolType)
        case is UIAutomationToolFormatter:
            UIAutomationToolFormatter(toolType: toolType)
        case is MenuSystemToolFormatter:
            MenuSystemToolFormatter(toolType: toolType)
        case is WindowToolFormatter:
            WindowToolFormatter(toolType: toolType)
        case is DockToolFormatter:
            DockToolFormatter(toolType: toolType)
        case is ElementToolFormatter:
            ElementToolFormatter(toolType: toolType)
        case is SystemToolFormatter:
            SystemToolFormatter(toolType: toolType)
        case is CommunicationToolFormatter:
            CommunicationToolFormatter(toolType: toolType)
        default:
            BaseToolFormatter(toolType: toolType)
        }
    }

    // MARK: - Lookup

    public func formatter(for toolType: ToolType) -> any ToolFormatter {
        self.formatters[toolType] ?? BaseToolFormatter(toolType: toolType)
    }

    public func formatter(for toolName: String) -> (any ToolFormatter)? {
        guard let toolType = ToolType(toolName: toolName) else {
            return nil
        }
        return self.formatter(for: toolType)
    }
}
