import PeekabooCore
import SwiftUI

@available(macOS 15.0, *)
struct AnimatedToolIcon: View {
    let toolName: String
    let isRunning: Bool

    var body: some View {
        let icon = Image(systemName: self.symbolName).foregroundStyle(self.iconColor)
        switch self.toolName {
        case "see", "screenshot", "window_capture", "click", "dialog_click",
             "launch_app", "dock_launch", "quit_app", "focused":
            icon.symbolEffect(.bounce, isActive: self.isRunning)
        case "type", "dialog_input", "hotkey", "find_element", "permissions", "menu", "menu_click":
            icon.symbolEffect(.pulse, isActive: self.isRunning)
        case "scroll", "shell":
            icon.symbolEffect(.variableColor.iterative, isActive: self.isRunning)
        case "resize_window", "move_window", "drag", "swipe", "need_more_information":
            icon.symbolEffect(.wiggle, isActive: self.isRunning)
        case "list", "list_apps", "list_windows", "list_elements", "list_menus", "list_dock", "focus_window", "space":
            icon.symbolEffect(.appear, isActive: self.isRunning)
        case "task_completed":
            icon.symbolEffect(.bounce.up, isActive: self.isRunning)
        default:
            icon.symbolEffect(.rotate, isActive: self.isRunning)
        }
    }

    private var symbolName: String {
        switch self.toolName {
        case "see", "screenshot", "window_capture":
            "camera.viewfinder"
        case "click":
            "cursorarrow.click"
        case "type":
            "keyboard"
        case "scroll":
            "arrow.up.and.down.circle"
        case "launch_app":
            "app.dashed"
        case "quit_app":
            "xmark.app"
        case "focus_window":
            "macwindow.on.rectangle"
        case "resize_window":
            "arrow.up.left.and.down.right.magnifyingglass"
        case "move_window":
            "arrow.up.and.down.and.arrow.left.and.right"
        case "hotkey":
            "command"
        case "shell":
            "terminal"
        case "list", "list_apps", "list_windows", "list_elements", "list_menus", "list_dock":
            "list.bullet.rectangle"
        case "menu", "menu_click":
            "filemenu.and.selection"
        case "find_element":
            "magnifyingglass.circle"
        case "focused":
            "target"
        case "dock_launch":
            "dock.rectangle"
        case "dialog_click", "dialog_input":
            "text.bubble"
        case "drag":
            "hand.draw"
        case "swipe":
            "hand.point.up.left"
        case "wait", "sleep":
            "clock"
        case "permissions":
            "lock.shield"
        case "space":
            "squares.leading.rectangle"
        case "task_completed":
            "checkmark.seal"
        case "need_more_information":
            "questionmark.bubble"
        default:
            "gearshape"
        }
    }

    private var iconColor: Color {
        switch self.toolName {
        case "see", "screenshot", "window_capture":
            .blue
        case "click", "dialog_click":
            .purple
        case "type", "dialog_input":
            .indigo
        case "launch_app", "dock_launch":
            .green
        case "quit_app":
            .red
        case "shell":
            .orange
        case "task_completed":
            .green
        case "need_more_information":
            .yellow
        default:
            .primary
        }
    }
}

struct StaticToolIcon: View {
    let toolName: String

    var body: some View {
        Text(PeekabooAgent.iconForTool(self.toolName))
            .font(.system(size: 14))
    }
}

struct EnhancedToolIcon: View {
    let toolName: String
    let status: ToolExecutionStatus

    var body: some View {
        ZStack {
            if #available(macOS 15.0, *) {
                AnimatedToolIcon(
                    toolName: self.toolName,
                    isRunning: self.status == .running)
            } else {
                StaticToolIcon(toolName: self.toolName)
            }

            if let badge = self.badge {
                Image(systemName: badge.symbol)
                    .font(.system(size: 10))
                    .foregroundStyle(.white, badge.tint)
                    .background(Circle().fill(.white).frame(width: 12, height: 12))
                    .offset(x: 6, y: 6)
            }
        }
    }

    private var badge: (symbol: String, tint: Color)? {
        switch self.status {
        case .completed: ("checkmark.circle.fill", .green)
        case .failed: ("xmark.circle.fill", .red)
        case .cancelled: ("stop.circle.fill", .orange)
        case .running: nil
        }
    }
}

#Preview {
    let rows: [(title: String, status: ToolExecutionStatus)] = [
        ("Running Tools", .running), ("Completed Tools", .completed),
        ("Failed Tools", .failed), ("Cancelled Tools", .cancelled),
    ]
    VStack(spacing: 20) {
        ForEach(rows, id: \.title) { row in
            VStack(alignment: .leading, spacing: 10) {
                Text(row.title).font(.headline)
                HStack(spacing: 20) {
                    ForEach(["see", "click", "type", "shell", "launch_app"], id: \.self) { tool in
                        EnhancedToolIcon(toolName: tool, status: row.status)
                    }
                }
            }
        }
    }
    .padding()
}
