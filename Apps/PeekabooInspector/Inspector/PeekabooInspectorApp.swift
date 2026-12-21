import PeekabooUICore
import SwiftUI

@main
struct PeekabooInspectorApp: App {
    var body: some Scene {
        WindowGroup("Peekaboo Inspector") {
            InspectorView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.topTrailing)
    }
}
