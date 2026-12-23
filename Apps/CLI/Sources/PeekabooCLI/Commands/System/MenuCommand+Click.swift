import Commander
import Foundation
import PeekabooCore
import PeekabooFoundation

extension MenuCommand {
    // MARK: - Click Menu Item

    @MainActor
    struct ClickSubcommand: ConfirmedActionOutputFormattable, OutputFormattable, InjectedRuntimeBackedCommand {
        @OptionGroup var target: InteractionTargetOptions

        @Option(help: "Menu item to click (for simple, non-nested items)")
        var item: String?

        @Option(help: "Menu path for nested items (e.g., 'File > Export > PDF')")
        var path: String?

        @Flag(help: "Focus the target before using its menu")
        var foreground = false

        @OptionGroup var focusOptions: FocusCommandOptions
        @RuntimeStorage var runtime: CommandRuntime?

        private var shouldFocus: Bool {
            self.foreground && self.focusOptions.autoFocus
        }

        @MainActor
        mutating func run(using runtime: CommandRuntime) async throws {
            self.runtime = runtime
            self.logger.setJsonOutputMode(self.jsonOutput)

            let (normalizedItem, normalizedPath) = try self.normalizedSelection()

            let actionSequence = CommandActionSequenceAccumulator()
            let actionRoute = commandActionRoute(for: runtime.services)
            let data: MenuClickResult
            let menuOutcome: DesktopActionOutcome?
            do {
                do {
                    try self.target.validate()
                    try self.validateForegroundOptions()
                    try self.validateTargetConsent()
                    let appIdentifier = try await MenuForegroundTargetSupport.resolveApplicationIdentifier(
                        target: self.target,
                        services: self.services
                    )
                    let appInfo = try await self.resolveApplicationForMutation(
                        appIdentifier,
                        services: self.services
                    )
                    let preparedTarget = try MenuForegroundTargetSupport.prepare(application: appInfo)
                    if self.shouldFocus {
                        let focusResult = try await MenuForegroundTargetSupport.focus(
                            target: preparedTarget,
                            selector: self.target,
                            options: self.focusOptions,
                            services: self.services,
                            beginMutation: { self.resolvedRuntime.beginInteractionMutation() }
                        )
                        try actionSequence.record(
                            focusResult,
                            receiptlessStep: .dispatched(
                                route: actionRoute,
                                delivery: .init(
                                    mechanism: .accessibilityAction,
                                    mode: .foreground
                                ),
                                unitCount: .one
                            )
                        )
                    }

                    let canonicalPath: String? = normalizedPath.map(Self.canonicalizeMenuPath)
                    let clickedPath = canonicalPath ?? normalizedItem!

                    self.resolvedRuntime.beginInteractionMutation()
                    let actionResult = try await self.performMenuClick(
                        target: preparedTarget,
                        itemName: normalizedItem,
                        path: canonicalPath
                    )
                    _ = try validatedSuccessfulActionResult(
                        actionResult,
                        operation: "Menu click",
                        requiresTarget: self.services.menu is any MenuServiceActionResultProviding
                    )
                    try actionSequence.record(
                        actionResult,
                        receiptlessStep: .dispatched(
                            route: actionRoute,
                            delivery: .init(
                                mechanism: .accessibilityAction,
                                mode: self.foreground ? .foreground : .background
                            ),
                            unitCount: .one
                        )
                    )
                    menuOutcome = actionResult.outcome
                    data = MenuClickResult(
                        action: "menu_click",
                        app: preparedTarget.application.name,
                        menu_path: clickedPath,
                        clicked_item: clickedPath
                    )
                } catch {
                    throw actionSequence.preservingFailure(
                        error,
                        fallbackRoute: actionRoute,
                        message: "Menu click failed after foreground focus may have changed desktop state.",
                        hint: "Observe the exact target before deciding whether to retry the menu action."
                    )
                }
            } catch let error as Commander.ValidationError {
                if self.jsonOutput {
                    outputError(message: error.localizedDescription, code: .INVALID_INPUT, logger: self.outputLogger)
                } else {
                    fputs("Error: \(error.localizedDescription)\n", stderr)
                }
                throw ExitCode(1)
            } catch let error as MenuError {
                MenuErrorOutputSupport.renderMenuError(
                    error,
                    jsonOutput: self.jsonOutput,
                    details: "Failed to click menu item",
                    logger: self.outputLogger
                )
                throw ExitCode(1)
            } catch let error as PeekabooError {
                MenuErrorOutputSupport.renderApplicationError(
                    error,
                    jsonOutput: self.jsonOutput,
                    logger: self.outputLogger
                )
                throw ExitCode(1)
            } catch {
                MenuErrorOutputSupport.renderGenericError(
                    error,
                    jsonOutput: self.jsonOutput,
                    details: "Menu operation failed",
                    logger: self.outputLogger
                )
                throw ExitCode(1)
            }

            let result = actionSequence.result(payload: data)
            guard menuOutcome?.state == .confirmedChange, result.outcome?.state == .confirmedChange else {
                self.renderUnverified(result, menuOutcome: menuOutcome)
                throw ExitCode(1)
            }
            if self.jsonOutput {
                outputSuccessCodable(
                    data: data,
                    outcome: result.outcome,
                    targetIdentity: result.targetIdentity,
                    logger: self.outputLogger
                )
            } else {
                print("✓ Menu item state changed: \(data.menu_path)")
            }
        }

        private func renderUnverified(
            _ result: UIAutomationActionResult<MenuClickResult>,
            menuOutcome: DesktopActionOutcome?
        ) {
            let path = result.payload.menu_path
            let message = switch menuOutcome?.state {
            case .confirmedChange:
                "Menu item '\(path)' changed, but foreground focus could not be verified."
            case .confirmedNoChange:
                "No menu action was dispatched for '\(path)'."
            case .dispatchedUnverified where menuOutcome?.delivery?.mechanism == .accessibilityAction:
                "Accessibility accepted AXPress for '\(path)', but the menu command's effect could not be verified."
            default:
                "The menu command's effect could not be verified for '\(path)'."
            }
            let dispatched = result.outcome?.dispatchState.mutationDispatched ?? true
            let hint = dispatched
                ? "Inspect the application before clicking again. The command may already have run."
                : "Inspect the current menu item state before deciding what to do next."
            guard self.jsonOutput else {
                fputs("⚠️ \(message) \(hint)\n", stderr)
                return
            }
            outputJSONCodable(ResultEnvelope(
                success: false,
                effect: result.outcome?.effect,
                outcome: result.outcome?.projection,
                data: result.payload,
                target_identity: result.targetIdentity?.projection,
                target_receipt: result.targetIdentity?.actionTargetReceipt,
                debug_logs: self.outputLogger.getDebugLogs(),
                error: ErrorInfo(
                    message: message,
                    code: .INTERACTION_FAILED,
                    hint: hint,
                    retrySafe: false,
                    mutationDispatched: dispatched
                )
            ), logger: self.outputLogger)
        }

        private func normalizedSelection() throws -> (item: String?, path: String?) {
            // Agents often copy "File > New" paths from list output into --item. Normalize that shape so click
            // execution and enabled-state validation stay aligned.
            let normalization = normalizeMenuSelection(item: self.item, path: self.path)
            if normalization.convertedFromItem, let resolvedPath = normalization.path {
                let note = "Interpreting --item value as menu path: \(resolvedPath)"
                if self.jsonOutput {
                    self.logger.info(note)
                } else {
                    print("ℹ️ \(note)")
                }
            }
            guard normalization.item != nil || normalization.path != nil else {
                throw ValidationError("Must specify either --item or --path")
            }
            guard normalization.item == nil || normalization.path == nil else {
                throw ValidationError("Cannot specify both --item and --path")
            }
            return (normalization.item, normalization.path)
        }

        private func performMenuClick(
            target: MenuForegroundTargetSupport.PreparedTarget,
            itemName: String?,
            path: String?
        ) async throws -> UIAutomationActionResult<Void> {
            let deliveryMode: DesktopActionOutcome.Delivery.Mode = self.foreground ? .foreground : .background

            if let itemName {
                return try await MenuServiceBridge.clickMenuItemByName(
                    menu: self.services.menu,
                    request: MenuItemByNameActionRequest(
                        appIdentifier: target.identifier,
                        itemName: itemName,
                        expectedIdentity: target.identity,
                        deliveryMode: deliveryMode
                    )
                )
            }

            guard let path else {
                throw ValidationError("Must specify either --item or --path")
            }
            return try await MenuServiceBridge.clickMenuItem(
                menu: self.services.menu,
                request: MenuItemActionRequest(
                    appIdentifier: target.identifier,
                    itemPath: path,
                    expectedIdentity: target.identity,
                    deliveryMode: deliveryMode
                )
            )
        }

        private func validateForegroundOptions() throws {
            guard self.foreground || !self.focusOptions.hasForegroundFocusOverrides else {
                throw ValidationError("Menu focus options require --foreground")
            }
            guard !self.target.selector.hasWindowInput || self.shouldFocus else {
                throw DesktopActionFailure.preDispatchRefusal(
                    reason: self.foreground ? .invalidRequest : .foregroundConsentRequired,
                    message: "Menu clicks with a window selector require automatic foreground focus.",
                    hint: "Use --foreground without --no-auto-focus to focus the selected window before clicking."
                )
            }
        }

        private func validateTargetConsent() throws {
            guard self.target.app != nil || self.target.pid != nil || self.foreground else {
                throw ValidationError(
                    "Background menu click requires --app or --pid; use --foreground to target the frontmost app"
                )
            }
        }
    }
}

extension MenuCommand.ClickSubcommand: ApplicationResolver {}

@MainActor
extension MenuCommand.ClickSubcommand {
    fileprivate static func canonicalizeMenuPath(_ rawPath: String) -> String {
        rawPath
            .split(separator: ">")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " > ")
    }
}

@MainActor
func normalizeMenuSelection(item: String?, path: String?) -> (item: String?, path: String?, convertedFromItem: Bool) {
    guard path == nil, let item, item.contains(">") else {
        return (item, path, false)
    }
    return (nil, item, true)
}
