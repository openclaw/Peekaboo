import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DialogFixtureView: View {
    @EnvironmentObject private var actionLogger: ActionLogger

    @State private var owningWindow: NSWindow?
    @State private var filename: String = "playground-dialog-fixture.rtf"
    @State private var content: String = "Peekaboo Playground Dialog Fixture"

    @State private var lastSavedPath: String = "(none)"
    @State private var lastOpenedPath: String = "(none)"
    @State private var lastAlertResult: String = "(none)"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Dialog Fixture")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                Spacer()
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Save/Open Panels")
                    .font(.headline)

                HStack {
                    Button("Show Save Panel (TextEdit-like)") {
                        self.dialogs.showSavePanel(mode: .textEditLike)
                    }
                    .accessibilityIdentifier("dialog-fixture-show-save-texteditlike")

                    Button("Show Save Panel (Overwrite /tmp)") {
                        self.dialogs.showSavePanel(mode: .overwriteTmp)
                    }
                    .accessibilityIdentifier("dialog-fixture-show-save-overwrite")

                    Button("Show Open Panel") {
                        self.dialogs.showOpenPanel()
                    }
                    .accessibilityIdentifier("dialog-fixture-show-open")

                    Spacer()
                }

                HStack {
                    Text("Filename:")
                        .foregroundColor(.secondary)
                    TextField("", text: self.$filename)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 420)
                        .accessibilityIdentifier("dialog-fixture-filename")
                    Spacer()
                }

                HStack {
                    Text("Content:")
                        .foregroundColor(.secondary)
                    TextField("", text: self.$content)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 560)
                        .accessibilityIdentifier("dialog-fixture-content")
                    Spacer()
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Last saved:")
                            .foregroundColor(.secondary)
                        Text(self.lastSavedPath)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .accessibilityIdentifier("dialog-fixture-last-saved")
                        Spacer()
                    }

                    HStack {
                        Text("Last opened:")
                            .foregroundColor(.secondary)
                        Text(self.lastOpenedPath)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .accessibilityIdentifier("dialog-fixture-last-opened")
                        Spacer()
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Alerts")
                    .font(.headline)

                HStack {
                    Button("Show Alert") {
                        self.dialogs.showAlert(withTextField: false)
                    }
                    .accessibilityIdentifier("dialog-fixture-show-alert")

                    Button("Show Alert (with text field)") {
                        self.dialogs.showAlert(withTextField: true)
                    }
                    .accessibilityIdentifier("dialog-fixture-show-alert-textfield")

                    Spacer()
                }

                HStack {
                    Text("Last alert:")
                        .foregroundColor(.secondary)
                    Text(self.lastAlertResult)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("dialog-fixture-last-alert-result")
                        .id(self.lastAlertResult)
                    Spacer()
                }
            }

            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(OwningWindowReader(window: self.$owningWindow))
    }

    private var dialogs: DialogActions {
        DialogActions(
            owningWindow: self.owningWindow,
            actionLogger: self.actionLogger,
            overwritePath: "/tmp/playground-dialog-overwrite.txt",
            inputIdentifier: "dialog-fixture-input-field",
            filename: self.filename,
            content: self.$content,
            lastSavedPath: self.$lastSavedPath,
            lastOpenedPath: self.$lastOpenedPath,
            lastAlertResult: self.$lastAlertResult)
    }
}

#if DEBUG && !SWIFT_PACKAGE
#Preview {
    DialogFixtureView()
        .environmentObject(ActionLogger.shared)
}
#endif
