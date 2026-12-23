import Commander
import CoreGraphics
import Foundation
import PeekabooCore
import PeekabooFoundation

enum MenuError: Error {
    case menuBarNotFound
    case menuItemNotFound(String)
    case submenuNotFound(String)
    case menuItemDisabled(String)
    case menuOperationFailed(String)
}

extension MenuError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .menuBarNotFound:
            "Menu bar not found"
        case let .menuItemNotFound(path):
            "Menu item not found: \(path)"
        case let .submenuNotFound(path):
            "Submenu not found: \(path)"
        case let .menuItemDisabled(path):
            "Menu item is disabled: \(path)"
        case let .menuOperationFailed(reason):
            "Menu operation failed: \(reason)"
        }
    }
}

@MainActor
struct MenuCommand: ParsableCommand {
    nonisolated(unsafe) static var commandDescription: CommandDescription {
        MainActorCommandDescription.describe {
            CommandDescription(
                commandName: "menu",
                abstract: "Interact with application menu bar",
                discussion: """
                Provides access to application menu bar items.

                EXAMPLES:
                  # Click a simple menu item
                  peekaboo menu click --app Safari --item "New Window"

                  # Navigate nested menus with path
                  peekaboo menu click --app TextEdit --path "Format > Font > Show Fonts"

                  # List all menu items for an app
                  peekaboo menu list --app Finder

                TARGETING:
                  Background clicks require --app or --pid.
                  Use --foreground to intentionally target the frontmost application's menu.
                """,
                subcommands: [
                    ClickSubcommand.self,
                    ListSubcommand.self,
                ],
                showHelpOnEmptyInvocation: true
            )
        }
    }
}

// MARK: - Subcommand Conformances

@MainActor
extension MenuCommand.ClickSubcommand: ParsableCommand {
    nonisolated(unsafe) static var commandDescription: CommandDescription {
        MainActorCommandDescription.describe {
            CommandDescription(
                commandName: "click",
                abstract: "Click a menu item",
                discussion: """
                A changed Accessibility mark confirms the item state. If only dispatch is known, the command
                exits 1 with a retry-unsafe outcome. Inspect the app before clicking again.
                """
            )
        }
    }
}

extension MenuCommand.ClickSubcommand: AsyncRuntimeCommand {}

@MainActor
extension MenuCommand.ClickSubcommand: CommanderBindableCommand {
    mutating func applyCommanderValues(_ values: CommanderBindableValues) throws {
        self.target = try values.makeInteractionTargetOptions()
        self.item = values.singleOption("item")
        self.path = values.singleOption("path")
        self.foreground = values.flag("foreground")
        self.focusOptions = try values.makeFocusOptions()
    }
}

@MainActor
extension MenuCommand.ListSubcommand: ParsableCommand {
    nonisolated(unsafe) static var commandDescription: CommandDescription {
        MainActorCommandDescription.describe {
            CommandDescription(
                commandName: "list",
                abstract: "List all menu items for an application"
            )
        }
    }
}

extension MenuCommand.ListSubcommand: AsyncRuntimeCommand {}

@MainActor
extension MenuCommand.ListSubcommand: CommanderBindableCommand {
    mutating func applyCommanderValues(_ values: CommanderBindableValues) throws {
        self.target = try values.makeInteractionTargetOptions()
        self.includeDisabled = values.flag("includeDisabled")
        self.foreground = values.flag("foreground")
        self.focusOptions = try values.makeFocusOptions()
    }
}

// MARK: - Data Structures

struct MenuClickResult: Codable {
    let action: String
    let app: String
    let menu_path: String
    let clicked_item: String
}

struct MenuListData: Codable {
    let app: String
    let owner_name: String?
    let bundle_id: String?
    let menu_structure: [MenuData]
}

struct MenuData: Codable {
    let title: String
    let bundle_id: String?
    let owner_name: String?
    let enabled: Bool
    let items: [MenuItemData]?
}

struct MenuItemData: Codable {
    let title: String
    let bundle_id: String?
    let owner_name: String?
    let enabled: Bool
    let shortcut: String?
    let checked: Bool?
    let separator: Bool?
    let items: [MenuItemData]?
}
