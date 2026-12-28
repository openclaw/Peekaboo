import AppKit

enum InteractiveWindowHost {
    static let inspectorIdentifier = "inspector"

    static func existingWindow(identifier: String) -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == identifier }
    }

    static func makeWindow(
        identifier: String,
        title: String,
        size: NSSize,
        contentView: NSView) -> NSWindow
    {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.identifier = NSUserInterfaceItemIdentifier(identifier)
        window.title = title
        window.contentView = contentView
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}
