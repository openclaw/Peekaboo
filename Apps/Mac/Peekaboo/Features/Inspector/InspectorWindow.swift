//
//  InspectorWindow.swift
//  Peekaboo
//
//  Simplified Inspector window for debugging

import AppKit
import SwiftUI

struct InspectorWindow: View {
    @Environment(Permissions.self) private var permissions

    var body: some View {
        InspectorView()
            .frame(minWidth: 400, minHeight: 600)
            .background(WindowAccessor(windowAction: { window in
                // Ensure this is a proper window, not a panel
                window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
                window.level = .normal
                window.collectionBehavior = [.managed, .participatesInCycle]
                window.isMovableByWindowBackground = false
                window.titlebarAppearsTransparent = false
                window.standardWindowButton(.closeButton)?.isEnabled = true
                window.standardWindowButton(.miniaturizeButton)?.isEnabled = true
                window.standardWindowButton(.zoomButton)?.isEnabled = true

                // CRITICAL: Accept mouse events for local monitor to work
                window.ignoresMouseEvents = false

                // Set window identifier for debugging
                window.identifier = NSUserInterfaceItemIdentifier("inspector")

                // Note: Don't call makeKeyAndOrderFront here as it forces the window to appear
                // The window should only appear when explicitly opened via menu/shortcut
            }))
            .onAppear {
                Task {
                    await self.permissions.check()
                }
            }
    }
}

final class WindowAccessView: NSView {
    var windowAction: ((NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        self.windowAction?(window)
    }
}

struct WindowAccessor: NSViewRepresentable {
    let windowAction: (NSWindow) -> Void

    func makeNSView(context _: Context) -> WindowAccessView {
        let view = WindowAccessView(frame: .zero)
        view.windowAction = self.windowAction
        return view
    }

    func updateNSView(_ nsView: WindowAccessView, context _: Context) {
        nsView.windowAction = self.windowAction
        if let window = nsView.window {
            self.windowAction(window)
        }
    }
}

#Preview {
    InspectorWindow()
        .environment(PeekabooSettings())
        .environment(Permissions())
}
