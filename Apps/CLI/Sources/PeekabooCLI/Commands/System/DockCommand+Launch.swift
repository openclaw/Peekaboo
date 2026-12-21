import Commander
import Foundation
import PeekabooBridge
import PeekabooCore
import PeekabooFoundation

extension DockCommand {
    // MARK: - Launch from Dock

    @MainActor
    struct LaunchSubcommand: ConfirmedActionOutputFormattable, ErrorHandlingCommand, OutputFormattable,
    InjectedRuntimeBackedCommand {
        @Argument(help: "Application name in the Dock")
        var app: String

        @Flag(help: "Verify the app is running after launch")
        var verify = false

        @Flag(help: "Confirm activation of the Dock item and its application")
        var foreground = false
        @RuntimeStorage var runtime: CommandRuntime?

        @MainActor
        mutating func run(using runtime: CommandRuntime) async throws {
            self.runtime = runtime
            self.logger.setJsonOutputMode(self.jsonOutput)

            do {
                guard self.foreground else {
                    throw PreDispatchActionError(
                        message: "dock launch activates its target and requires explicit foreground consent.",
                        code: .VALIDATION_ERROR,
                        hint: "Use --foreground to allow the Dock and target application to come forward.",
                        reason: .foregroundConsentRequired
                    )
                }
                self.resolvedRuntime.beginInteractionMutation()
                let actionResult = try await DockServiceBridge.launchFromDock(
                    dock: self.services.dock,
                    appName: self.app
                )
                let resultTargetIdentity = try validatedSuccessfulActionResult(
                    actionResult,
                    operation: "Dock launch",
                    requiresTarget: self.services.dock is any DockServiceActionResultProviding
                )
                try await withPreservedActionResultOnFailure(
                    actionResult,
                    targetIdentity: resultTargetIdentity,
                    operation: "Dock launch"
                ) {
                    let title = try await self.resolveLaunchTitle(actionResult)
                    let outputOutcome = self.verify
                        ? canonicalActionOutcomeAfterSuccessfulVerification(actionResult.outcome)
                        : actionResult.outcome
                    AutomationEventLogger.log(.dock, "launch app=\(title)")

                    if self.jsonOutput {
                        struct DockLaunchResult: Codable {
                            let action: String
                            let app: String
                            let selectedLeafEvidence: [DesktopSelectedLeafEvidence]?
                        }

                        let outputData = DockLaunchResult(
                            action: "dock_launch",
                            app: title,
                            selectedLeafEvidence: actionResult.selectedLeafEvidence
                        )
                        outputSuccessCodable(
                            data: outputData,
                            effect: self.verify ? .confirmed : .unverifiable,
                            outcome: outputOutcome,
                            targetIdentity: resultTargetIdentity,
                            logger: self.outputLogger
                        )
                    } else if let outputOutcome {
                        print(ActionOutcomeHumanRenderer.statusLine(for: outputOutcome, operation: "Dock launch"))
                    } else {
                        print("✓ Launched \(title) from Dock")
                    }
                }
            } catch let error as DockError {
                handleDockServiceError(error, jsonOutput: self.jsonOutput, logger: self.outputLogger)
                throw ExitCode(1)
            } catch {
                self.handleError(error)
                throw ExitCode(1)
            }
        }

        private func resolveLaunchTitle(_ result: UIAutomationActionResult<Void>) async throws -> String {
            let leaf = result.selectedLeafEvidence?.first
            if !self.verify {
                if let leaf, leaf.kind == .dockItem {
                    return leaf.selectedTitle
                }
                return try await DockServiceBridge.findDockItem(dock: self.services.dock, name: self.app).title
            }

            let failure = PeekabooError.operationError(
                message: "Dock launch verification failed for \(leaf?.selectedTitle ?? self.app)"
            )
            guard result.selectedLeafEvidence?.count == 1, let leaf, leaf.kind == .dockItem, !leaf.hasWinningTie,
                  leaf.selectedTargetReceipt == result.targetIdentity?.actionTargetReceipt,
                  leaf.selectedSubrole == "AXApplicationDockItem",
                  let identifier = leaf.selectedIdentifier, !identifier.isEmpty
            else { throw failure }

            let deadline = Date().addingTimeInterval(2.0)
            while Date() < deadline {
                if try await self.isRunning(bundleIdentifier: identifier) {
                    let items = try await DockServiceBridge.listDockItems(dock: self.services.dock, includeAll: false)
                    let matches = items.filter {
                        $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == leaf.selectedTitle
                    }
                    guard matches.count == 1, let item = matches.first, item.itemType == .application,
                          item.index == leaf.selectedIndex, item.bundleIdentifier == identifier
                    else { throw failure }
                    if item.isRunning != false {
                        return leaf.selectedTitle
                    }
                }
                try await Task.sleep(for: .milliseconds(200), clock: .suspending)
            }
            throw failure
        }

        private func isRunning(bundleIdentifier: String) async throws -> Bool {
            do {
                let application = try await self.services.applications.findApplication(identifier: bundleIdentifier)
                return application.bundleIdentifier == bundleIdentifier
            } catch PeekabooError.appNotFound {
                return false
            } catch let error as PeekabooBridgeErrorEnvelope where error.kind == .appNotFound {
                return false
            }
        }
    }
}
