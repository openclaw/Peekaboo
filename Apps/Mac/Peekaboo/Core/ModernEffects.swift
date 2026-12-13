import AppKit
import SwiftUI

@available(macOS 14.0, *)
struct ModernEffectView<Content: View>: View {
    let cornerRadius: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            NativeGlassWrapper(
                cornerRadius: self.cornerRadius,
                content: self.content)
        } else {
            self.content
                .background {
                    RoundedRectangle(cornerRadius: self.cornerRadius)
                        .fill(.regularMaterial)
                }
                .clipShape(RoundedRectangle(cornerRadius: self.cornerRadius))
        }
    }
}

private let nativeGlassHostingViewIdentifier = NSUserInterfaceItemIdentifier("Peekaboo.NativeGlassHostingView")

@available(macOS 26.0, *)
struct NativeGlassWrapper<Content: View>: NSViewRepresentable {
    let cornerRadius: CGFloat
    let content: Content

    func makeNSView(context: Context) -> NSGlassEffectView {
        let glassView = NSGlassEffectView()
        glassView.cornerRadius = self.cornerRadius
        glassView.style = NSGlassEffectView.Style(rawValue: 0)!

        let hostingView = makeHostedContentView(content, identifier: nativeGlassHostingViewIdentifier)

        if let contentView = glassView.contentView {
            contentView.addSubview(hostingView)
            pinHostedContentView(hostingView, to: contentView)
        } else {
            glassView.addSubview(hostingView)
            pinHostedContentView(hostingView, to: glassView)
        }

        return glassView
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        nsView.cornerRadius = self.cornerRadius
        nsView.style = NSGlassEffectView.Style(rawValue: 0)!
        hostedContentView(
            identifiedBy: nativeGlassHostingViewIdentifier,
            in: nsView.contentView,
            fallbackView: nsView)?.rootView = self.content
    }
}

extension View {
    func modernBackground(cornerRadius: CGFloat) -> some View {
        background {
            ModernEffectView(cornerRadius: cornerRadius) {
                Color.clear
            }
        }
    }
}
