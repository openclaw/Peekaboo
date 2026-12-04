import Foundation
import PeekabooAutomationKit
import PeekabooFoundation

extension PeekabooBridgeRequest {
    var requiresScopedMenuBarActions: Bool {
        switch self.unwrappedOperationRequest {
        case .prepareMenuBarItem:
            true
        case let .clickMenuBarItemNamed(payload), let .clickMenuExtra(payload):
            payload.applicationScope != nil
        default:
            false
        }
    }

    /// The one canonical request-unwrapping path used by semantic planning and receipt validation.
    /// Invalid projected carriage remains wrapped so its validation failure cannot be reinterpreted
    /// as an authorized inner request.
    var unwrappedOperationRequest: PeekabooBridgeRequest {
        switch self {
        case let .attestedOperation(payload):
            (try? payload.validatedRequest())?.unwrappedOperationRequest ?? self
        case let .projectedAction(payload):
            (try? payload.validatedRequest())?.unwrappedOperationRequest ?? self
        default:
            self
        }
    }

    var requiresStatelessClickVariantSupport: Bool {
        switch self.unwrappedOperationRequest {
        case let .click(payload):
            payload.clickType.requiresStatelessVariantSupport
        case let .targetedClick(payload):
            payload.clickType.requiresStatelessVariantSupport
        default:
            false
        }
    }

    var minimumNegotiatedProtocolVersion: PeekabooBridgeProtocolVersion? {
        if self.requiresExactFileDialogExecution {
            return PeekabooBridgeConstants.exactFileDialogExecutionVersion
        }
        if self.requiresBackgroundCoordinateScroll {
            return PeekabooBridgeConstants.backgroundCoordinateScrollVersion
        }
        if self.requiresPreparedClipboardGuardedExactWindowHotkey {
            return PeekabooBridgeConstants.preparedClipboardGuardedExactWindowHotkeyVersion
        }
        if self.requiresClipboardGuardedExactWindowHotkey {
            return PeekabooBridgeConstants.clipboardGuardedExactWindowHotkeyVersion
        }
        if self.unwrappedOperationRequest.operation == .exactWindowDrag {
            return PeekabooBridgeConstants.exactWindowDragVersion
        }
        if self.requiresNativeBrowserConnectionBinding {
            return PeekabooBridgeConstants.nativeBrowserConnectionBindingVersion
        }
        if self.requiresBrowserConnectionHandoff {
            return PeekabooBridgeConstants.browserConnectionHandoffVersion
        }
        if self.requiresCompositeTypeDeliverySupport {
            return PeekabooBridgeConstants.compositeTypeDeliveryVersion
        }
        if self.requiresStatelessClickVariantSupport {
            return PeekabooBridgeConstants.statelessClickVariantVersion
        }
        if self.requiresProducerBoundSnapshotReferences {
            return PeekabooBridgeConstants.producerBoundSnapshotReferencesVersion
        }
        if self.requiresTargetedClickAccessibilityValueDelivery {
            return PeekabooBridgeConstants.targetedClickAccessibilityValueDeliveryVersion
        }
        switch self.unwrappedOperationRequest.operation {
        case .targetedScroll:
            return PeekabooBridgeConstants.requestPinnedExactWindowScrollReceiptVersion
        case .exactWindowPixelFocusType, .foregroundModifierClick:
            return PeekabooBridgeConstants.composedInputParityVersion
        case .agentExecutionTrace:
            return PeekabooBridgeConstants.agentExecutionTraceVersion
        case .observeProcessGeneration:
            return PeekabooBridgeConstants.processGenerationObservationVersion
        case .certificationProducerAttestation:
            return PeekabooBridgeConstants.certificationProducerAttestationVersion
        case .createExactWindowHeldPointerOwner,
             .beginExactWindowHeldPointer,
             .releaseExactWindowHeldPointer,
             .revokeExactWindowHeldPointer,
             .disconnectExactWindowHeldPointerOwner:
            return PeekabooBridgeConstants.exactWindowHeldPointerLifecycleVersion
        default:
            return nil
        }
    }

    var requiresExactFileDialogExecution: Bool {
        guard case let .dialogHandleFile(payload) = self.unwrappedOperationRequest else { return false }
        return payload.execution != nil
    }

    var requiresClipboardGuardedExactWindowHotkey: Bool {
        guard case let .exactWindowTargetedHotkey(payload) = self.unwrappedOperationRequest else { return false }
        return payload.clipboardClaim != nil
    }

    var requiresPreparedClipboardGuardedExactWindowHotkey: Bool {
        guard case let .exactWindowTargetedHotkey(payload) = self.unwrappedOperationRequest else { return false }
        return payload.backgroundPreparation != nil
    }

    /// Current clients must not create or publish snapshot state through a host that did not
    /// negotiate producer-bound references. This client-side predicate intentionally stays
    /// separate from the server's ownership-probe gate: an already-shipped 1.34 client treats the
    /// canonical ID returned by a current host as opaque and must still be able to publish it.
    var createsOrPublishesSnapshotState: Bool {
        switch self.unwrappedOperationRequest.operation {
        case .createSnapshot,
             .storeDetectionResult,
             .storeScreenshot,
             .storeObservationSnapshot,
             .storeAnnotatedScreenshot:
            true
        default:
            false
        }
    }

    var requiresProducerBoundSnapshotReferences: Bool {
        self.unwrappedOperationRequest.operation == .ownsSnapshot
    }

    var requiresTargetedClickAccessibilityValueDelivery: Bool {
        guard case let .targetedClick(payload) = self.unwrappedOperationRequest else { return false }
        // This capability proves that the host understands the additive policy field, not merely
        // that it can perform value delivery. An old host would ignore an explicit `false` and
        // retain its legacy AX-value fallback, so both Boolean values require negotiation.
        return payload.allowsAccessibilityValueDelivery != nil
    }

    var requiresProcessGenerationBoundElementMutations: Bool {
        switch self.unwrappedOperationRequest.operation {
        case .setValue, .selectText, .performAction:
            true
        default:
            false
        }
    }

    var requiresNativeBrowserConnectionBinding: Bool {
        switch self.unwrappedOperationRequest {
        case let .browserConnect(payload):
            payload.browserURL == nil
        case let .browserExecute(payload):
            payload.expectedConnectionReceipt?.isCanonicalProcessBoundTarget == true
        default:
            false
        }
    }

    /// A request that changes no desktop state but takes the shared browser connection from every session: an explicit
    /// disconnect, or a handoff that transfers it to a new scoped session. An empty bootstrap and scoped session
    /// cleanup take nothing.
    var takesSharedBrowserConnection: Bool {
        switch self.unwrappedOperationRequest {
        case .browserDisconnect:
            true
        case let .browserSessionBootstrap(payload):
            payload.receiptBundle != nil
        default:
            false
        }
    }

    var requiresBrowserConnectionHandoff: Bool {
        switch self.unwrappedOperationRequest {
        case let .browserConnect(payload):
            payload.requestsHandoff || payload.sessionID != nil
        case .browserSessionBootstrap, .browserSessionControl:
            true
        case let .browserStatus(payload):
            payload.sessionID != nil || payload.requestsHandoff || payload.browserURL != nil
        case let .browserExecute(payload):
            payload.sessionID != nil || payload.expectedProviderSessionEpoch != nil || payload.elementPreflight != nil
        default:
            false
        }
    }

    var requiresRequestPinnedExactWindowScrollReceipt: Bool {
        self.unwrappedOperationRequest.operation == .targetedScroll
    }

    var requiresBackgroundCoordinateScroll: Bool {
        guard case let .targetedScroll(payload) = self.unwrappedOperationRequest else { return false }
        return payload.request.point != nil
    }

    func validateScrollDeliveryMode() throws {
        switch self.unwrappedOperationRequest {
        case let .scroll(payload):
            try payload.request.validatePointSelector()
            guard payload.request.foreground else {
                throw PeekabooBridgeErrorEnvelope(
                    code: .invalidRequest,
                    message: "The scroll operation requires foreground=true; " +
                        "use targetedScroll for background AX input")
            }
        case let .targetedScroll(payload):
            try payload.request.validatePointSelector()
            guard !payload.request.foreground else {
                throw PeekabooBridgeErrorEnvelope(
                    code: .invalidRequest,
                    message: "The targetedScroll operation requires foreground=false")
            }
        default:
            break
        }
    }

    var requiresCompositeTypeDeliverySupport: Bool {
        let actions: [TypeAction]
        switch self.unwrappedOperationRequest {
        case let .targetedTypeActions(payload):
            actions = payload.actions
        case let .exactWindowTargetedTypeActions(payload):
            actions = payload.actions
        case let .exactWindowPixelFocusType(payload):
            actions = payload.request.actions
        default:
            return false
        }
        return actions.contains(where: \.mayUseAccessibilityValueDelivery)
    }

    var requiresExactWindowHeldPointerLifecycleSupport: Bool {
        switch self.unwrappedOperationRequest.operation {
        case .createExactWindowHeldPointerOwner,
             .beginExactWindowHeldPointer,
             .releaseExactWindowHeldPointer,
             .revokeExactWindowHeldPointer,
             .disconnectExactWindowHeldPointerOwner:
            true
        default:
            false
        }
    }

    var requiresExactWindowHeldPointerBeginSupport: Bool {
        switch self.unwrappedOperationRequest.operation {
        case .createExactWindowHeldPointerOwner, .beginExactWindowHeldPointer:
            true
        default:
            false
        }
    }

    var requiresExactWindowHeldPointerTerminalSupport: Bool {
        switch self.unwrappedOperationRequest.operation {
        case .releaseExactWindowHeldPointer,
             .revokeExactWindowHeldPointer,
             .disconnectExactWindowHeldPointerOwner:
            true
        default:
            false
        }
    }

    var requiresBackgroundStatelessClickVariantSupport: Bool {
        switch self.unwrappedOperationRequest {
        case let .targetedClick(payload):
            payload.clickType.requiresStatelessVariantSupport
        default:
            false
        }
    }

    /// Aggregate Agent orchestration is retry-unsafe process dispatch, but the outer request must
    /// never own the desktop lane or mutation watermark: its child re-enters this same Bridge and
    /// each nested tool call owns its own exact-target lane and signed receipt.
    var bypassesOuterDesktopMutationLane: Bool {
        self.unwrappedOperationRequest.operation == .agentExecutionTrace
    }
}

enum PeekabooBridgeRequestContext {
    @TaskLocal static var clientConnectionProbe: (@Sendable () -> Bool)?
    @TaskLocal static var operationReceiptAuthority: PeekabooBridgeOperationReceiptAuthority?
    @TaskLocal static var usesAttestedOperationResultSemantics = false
    @TaskLocal static var negotiatedSessionCapabilities: PeekabooBridgeNegotiatedSessionCapabilities?
    @TaskLocal static var browserHandoffOperation: PeekabooBridgeBrowserHandoffOperationContext?
    /// Set while a request that takes the shared browser connection runs, for a transfer that may outlive it.
    @TaskLocal static var browserConnectionBarrier: PeekabooBridgeBrowserConnectionBarrier?

    static func checkRequestIsActive() throws {
        try Task.checkCancellation()
        guard self.clientConnectionProbe?() != false else {
            throw CancellationError()
        }
    }
}

extension PeekabooBridgeRequest {
    /// Native services own these leases after resolving and revalidating their exact target.
    /// Remote callers and the Bridge router must not acquire a second copy of the same lane.
    var nativeLeafOwnsDesktopOperationLane: Bool {
        PeekabooBridgeOperationResultSemantics.semanticPlan(for: self)
            .nativeServiceOwnsDesktopOperationLane
    }

    var desktopOperationScope: DesktopOperationScope {
        PeekabooBridgeOperationResultSemantics.semanticPlan(for: self).desktopOperationScope
    }

    /// Bridge-owned coordination for native desktop reads and mutation paths whose concrete
    /// service provider does not own a leaf lease. Unresolved reads take the exclusive global
    /// lane so they cannot observe a partially completed scoped mutation.
    var desktopReadOperationLane: (scope: DesktopOperationScope, access: DesktopOperationAccess)? {
        PeekabooBridgeOperationResultSemantics.semanticPlan(for: self).desktopReadOperationLane
    }

    var exactWindowReadIdentity: WindowMutationIdentity? {
        guard case let .validatedWindow(identity) = PeekabooBridgeOperationResultSemantics
            .semanticPlan(for: self).exactReadTarget
        else { return nil }
        return identity
    }

    var requiresPinnedWindowMutationReceipt: Bool {
        PeekabooBridgeOperationResultSemantics.semanticPlan(for: self)
            .requiresPinnedWindowMutation
    }

    var pinnedWindowMutation: (target: WindowTarget, identity: WindowMutationIdentity)? {
        PeekabooBridgeOperationResultSemantics.semanticPlan(for: self).pinnedWindowMutation.map {
            ($0.target, $0.identity)
        }
    }

    var mayMutateDesktop: Bool {
        PeekabooBridgeOperationResultSemantics.semanticPlan(for: self).contract.completion.mutatesDesktop
    }
}
