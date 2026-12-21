//
//  ToolFormatterRegistry.swift
//  PeekabooCore
//

import Foundation

public final class ToolFormatterRegistry: @unchecked Sendable {
    public static let shared = ToolFormatterRegistry()

    private let formatters: [ToolType: any ToolFormatter]

    public init() {
        self.formatters = Dictionary(uniqueKeysWithValues: ToolType.allCases.map { toolType in
            (toolType, Self.makeFormatter(for: toolType))
        })
    }

    private static func makeFormatter(for toolType: ToolType) -> any ToolFormatter {
        switch toolType {
        case .see, .image, .capture, .analyze, .screenshot, .windowCapture:
            VisionToolFormatter(toolType: toolType)
        case .click, .type, .press, .drag, .move, .scroll, .paste, .hotkey, .swipe:
            UIAutomationToolFormatter(toolType: toolType)
        case .setValue, .selectText, .action, .performAction, .findElement, .listElements, .focused, .inspectUI,
             .verifyState:
            ElementToolFormatter(toolType: toolType)
        case .app, .list, .launchApp, .listApps, .quitApp, .focusApp, .hideApp, .unhideApp, .switchApp:
            ApplicationToolFormatter(toolType: toolType)
        case .window, .space, .focusWindow, .resizeWindow, .listWindows, .minimizeWindow, .maximizeWindow,
             .listScreens, .listSpaces, .switchSpace, .moveWindowToSpace:
            WindowToolFormatter(toolType: toolType)
        case .menu, .dialog, .dock, .menuClick, .listMenus, .dialogClick, .dialogInput:
            MenuSystemToolFormatter(toolType: toolType)
        case .listDock, .dockClick, .dockLaunch:
            DockToolFormatter(toolType: toolType)
        case .browser, .permissions, .sleep, .agent, .shell, .wait, .clipboard, .copyToClipboard, .pasteFromClipboard:
            SystemToolFormatter(toolType: toolType)
        case .done, .taskCompleted, .needMoreInformation, .needInfo:
            CommunicationToolFormatter(toolType: toolType)
        }
    }

    // MARK: - Lookup

    public func formatter(for toolType: ToolType) -> any ToolFormatter {
        self.formatters[toolType] ?? Self.makeFormatter(for: toolType)
    }

    public func formatter(for toolName: String) -> (any ToolFormatter)? {
        guard let toolType = ToolType(toolName: toolName) else {
            return nil
        }
        return self.formatter(for: toolType)
    }
}
