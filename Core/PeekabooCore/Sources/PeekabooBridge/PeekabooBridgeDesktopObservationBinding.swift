import CoreGraphics
import Foundation
import PeekabooAutomationKit

/// Typed request/result validation shared by the live 1.29 path and offline receipt verification.
///
/// Target attribution proves who owned a response. This validator additionally proves that the
/// response is the observation the client requested, including selectors that are not part of a
/// stable process/window receipt (for example a title, window index, screen index, or area).
enum PeekabooBridgeDesktopObservationBinding {
    static func mismatch(
        request: DesktopObservationRequest,
        result: DesktopObservationResult,
        requireSelectorResolutionProof: Bool = false,
        requireContentDigest: Bool = true) -> String?
    {
        if let mismatch = self.validateMutationTarget(request.target, result: result) {
            return mismatch
        }
        if case .app = request.target, result.target.app == nil {
            return "requested application identity"
        }
        if let mismatch = self.validateRequestedTarget(request.target, result: result) {
            return mismatch
        }
        if let mismatch = PeekabooBridgeSelectorResolutionBinding.observationMismatch(
            request: request,
            result: result,
            requireProof: requireSelectorResolutionProof)
        {
            return "selector proof \(mismatch)"
        }
        if let mismatch = self.validateCaptureMode(
            result.capture.metadata.mode,
            request: request.target,
            target: result.target)
        {
            return mismatch
        }
        if let mismatch = self.validateCaptureOptions(request.capture, result: result) {
            return mismatch
        }
        if let mismatch = self.validateDetectionOptions(request.detection, result: result) {
            return mismatch
        }
        if let mismatch = self.validateOutputOptions(
            request.output,
            result: result,
            requireContentDigest: requireContentDigest)
        {
            return mismatch
        }
        if let mismatch = self.validateApplicationEvidence(result) {
            return mismatch
        }
        if let mismatch = self.validateWindowEvidence(result) {
            return mismatch
        }
        if let mismatch = self.validateDisplayEvidence(request.target, result: result) {
            return mismatch
        }
        return self.validateDiagnosticEvidence(request.target, result: result)
    }

    private static func validateMutationTarget(
        _ request: DesktopObservationTargetRequest,
        result: DesktopObservationResult) -> String?
    {
        guard let target = result.target.mutationTargetIdentity else { return nil }
        guard case let .menubarPopover(_, openIfNeeded) = request,
              openIfNeeded != nil
        else {
            return "unexpected observation mutation target"
        }
        guard target.processIdentity.processIdentifier > 0 else {
            return "menu-bar mutation owner identity"
        }
        if let windowIdentity = target.windowIdentity {
            guard windowIdentity.windowID > 0,
                  windowIdentity.processIdentity == target.processIdentity,
                  let windowBounds = target.windowBounds,
                  self.isValidBounds(windowBounds),
                  windowBounds == windowIdentity.capturedBounds
            else {
                return "menu-bar mutation window identity"
            }
        } else if target.windowBounds != nil {
            return "menu-bar mutation window identity"
        }
        return nil
    }

    private static func validateRequestedTarget(
        _ request: DesktopObservationTargetRequest,
        result: DesktopObservationResult) -> String?
    {
        let resolved = result.target
        let mismatch: String? = switch request {
        case let .screen(index):
            self.validateScreen(index: index, resolved: resolved)
        case .allScreens:
            "all-screens composite target"
        case .frontmost:
            self.validateFrontmost(resolved, result: result)
        case let .app(identifier, selection):
            self.validateApplication(identifier: identifier, selection: selection, resolved: resolved)
        case let .pid(processIdentifier, selection):
            self.validateProcess(processIdentifier, selection: selection, resolved: resolved)
        case let .windowID(windowID):
            self.validateWindowID(windowID, resolved: resolved)
        case let .area(bounds):
            self.validateArea(bounds, resolved: resolved)
        case .menubar:
            self.validateMenuBar(resolved)
        case let .menubarPopover(hints, openIfNeeded):
            self.validateMenuBarPopover(
                resolved,
                hints: hints,
                openIfNeeded: openIfNeeded,
                diagnostics: result.diagnostics.target)
        }
        return mismatch ?? self.validateResolvedKindInternals(resolved)
    }

    private static func validateScreen(
        index: Int?,
        resolved: ResolvedObservationTarget) -> String?
    {
        guard case let .screen(actualIndex) = resolved.kind,
              actualIndex == index,
              resolved.app == nil,
              resolved.window == nil,
              resolved.bounds == nil,
              resolved.detectionContext == nil
        else {
            return "screen target kind or index"
        }
        return nil
    }

    private static func validateFrontmost(
        _ resolved: ResolvedObservationTarget,
        result: DesktopObservationResult) -> String?
    {
        let kindMismatch: String? = switch resolved.kind {
        case .frontmost, .appWindow, .windowID:
            resolved.app == nil ? "frontmost application identity" : nil
        case .screen, .area, .menubar, .menubarPopover:
            "frontmost target kind"
        }
        guard kindMismatch == nil else { return kindMismatch }
        guard let emittedFrontmost = result.diagnostics.stateSnapshot?.frontmostApplication else {
            return "frontmost application snapshot"
        }
        guard emittedFrontmost == resolved.app else {
            return "frontmost application snapshot identity"
        }
        return nil
    }

    private static func validateApplication(
        identifier: String,
        selection: WindowSelection?,
        resolved: ResolvedObservationTarget) -> String?
    {
        guard let app = resolved.app, self.application(app, matches: identifier) else {
            return "application selector"
        }
        return self.validateWindowSelection(selection, resolved: resolved)
    }

    private static func validateProcess(
        _ processIdentifier: Int32,
        selection: WindowSelection?,
        resolved: ResolvedObservationTarget) -> String?
    {
        guard resolved.app?.processIdentifier == processIdentifier else {
            return "process selector"
        }
        return self.validateWindowSelection(selection, resolved: resolved)
    }

    private static func validateWindowID(
        _ windowID: CGWindowID,
        resolved: ResolvedObservationTarget) -> String?
    {
        guard case let .windowID(actualWindowID) = resolved.kind,
              actualWindowID == windowID,
              resolved.window?.windowID == Int(windowID)
        else {
            return "window ID selector"
        }
        return nil
    }

    private static func validateArea(
        _ bounds: CGRect,
        resolved: ResolvedObservationTarget) -> String?
    {
        guard case let .area(actualBounds) = resolved.kind,
              actualBounds == bounds,
              resolved.bounds == bounds,
              self.isValidBounds(bounds),
              resolved.app == nil,
              resolved.window == nil,
              resolved.detectionContext == nil
        else {
            return "area target bounds"
        }
        return nil
    }

    private static func validateMenuBar(_ resolved: ResolvedObservationTarget) -> String? {
        guard case .menubar = resolved.kind,
              let bounds = resolved.bounds,
              self.isValidBounds(bounds),
              resolved.app == nil,
              resolved.window == nil
        else {
            return "menu-bar target"
        }
        return nil
    }

    private static func validateMenuBarPopover(
        _ resolved: ResolvedObservationTarget,
        hints: [String],
        openIfNeeded: MenuBarPopoverOpenOptions?,
        diagnostics: DesktopObservationTargetDiagnostics?) -> String?
    {
        guard case .menubarPopover = resolved.kind,
              let bounds = resolved.bounds,
              self.isValidBounds(bounds)
        else {
            return "menu-bar popover target"
        }
        guard let diagnostics else {
            return "menu-bar popover request diagnostics"
        }
        guard diagnostics.hints == hints else {
            return "menu-bar popover hints"
        }
        guard diagnostics.openIfNeeded == (openIfNeeded != nil) else {
            return "menu-bar popover open-if-needed policy"
        }
        let clickHint = openIfNeeded?.clickHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard diagnostics.clickHint == clickHint else {
            return "menu-bar popover click hint"
        }
        return nil
    }

    private static func validateWindowSelection(
        _ selection: WindowSelection?,
        resolved: ResolvedObservationTarget) -> String?
    {
        let hasApplicationWindowKind = switch resolved.kind {
        case .appWindow, .windowID: true
        case .screen, .frontmost, .area, .menubar, .menubarPopover: false
        }
        guard hasApplicationWindowKind else {
            return "application window target kind"
        }
        switch selection ?? .automatic {
        case .automatic:
            return nil
        case let .id(expected):
            guard self.resolvedWindowID(resolved) == expected,
                  resolved.window?.windowID == Int(expected)
            else { return "application window ID selector" }
        case let .title(expected):
            guard let title = resolved.window?.title,
                  title.localizedCaseInsensitiveContains(expected)
            else { return "application window title selector" }
        case let .index(expected):
            guard resolved.window?.index == expected else {
                return "application window index selector"
            }
        }
        return nil
    }

    private static func validateResolvedKindInternals(_ target: ResolvedObservationTarget) -> String? {
        switch target.kind {
        case let .windowID(windowID):
            guard target.window?.windowID == Int(windowID), target.app != nil else {
                return "resolved exact-window identity"
            }
        case .appWindow, .frontmost:
            guard target.app != nil else { return "resolved application identity" }
        case let .area(bounds):
            guard target.bounds == bounds else { return "resolved area identity" }
        case .menubar, .menubarPopover:
            guard target.bounds.map(self.isValidBounds) == true else {
                return "resolved menu bounds"
            }
        case .screen:
            break
        }
        if let window = target.window, target.bounds != window.bounds {
            return "resolved window bounds"
        }
        return nil
    }

    private static func validateCaptureMode(
        _ mode: CaptureMode,
        request: DesktopObservationTargetRequest,
        target: ResolvedObservationTarget) -> String?
    {
        let matches = switch request {
        case .screen: mode == .screen
        case .allScreens: false
        case .frontmost: mode == .frontmost
        case .app, .pid, .windowID: mode == .window
        case .area, .menubar: mode == .area
        case .menubarPopover: target.window == nil ? mode == .area : mode == .window
        }
        return matches ? nil : "capture mode"
    }

    private static func validateCaptureOptions(
        _ request: DesktopCaptureOptions,
        result: DesktopObservationResult) -> String?
    {
        guard let diagnostics = result.capture.metadata.diagnostics else {
            return "capture diagnostics"
        }
        guard diagnostics.requestedScale == request.scale else {
            return "capture scale"
        }
        guard diagnostics.finalPixelSize == result.capture.metadata.size,
              self.isValidSize(diagnostics.finalPixelSize),
              diagnostics.nativeScale.isFinite,
              diagnostics.nativeScale > 0,
              diagnostics.outputScale.isFinite,
              diagnostics.outputScale > 0
        else {
            return "capture raster diagnostics"
        }
        let expectedEngine: String? = switch request.engine {
        case .auto: nil
        case .modern: "ScreenCaptureKit"
        case .legacy: "CGWindowList"
        }
        guard let engine = diagnostics.engine,
              ["ScreenCaptureKit", "CGWindowList"].contains(engine),
              expectedEngine.map({ $0 == engine }) ?? true
        else {
            return "capture engine"
        }
        return nil
    }

    private static func validateDetectionOptions(
        _ request: DesktopDetectionOptions,
        result: DesktopObservationResult) -> String?
    {
        switch request.mode {
        case .none:
            guard !request.requiresFreshAccessibilityTree else {
                return "fresh accessibility request without detection"
            }
            guard result.elements == nil, result.ocr == nil else {
                return "unexpected detection result"
            }
            return nil
        case .accessibility, .accessibilityAndOCR:
            guard let elements = result.elements else {
                return "accessibility detection result"
            }
            if DesktopObservationEvidencePolicy.freshAccessibilityEvidenceError(
                elements.metadata,
                requested: request.requiresFreshAccessibilityTree) != nil
            {
                return "fresh accessibility detection result"
            }
            if request.mode == .accessibilityAndOCR || request.preferOCR {
                guard result.ocr != nil else { return "OCR detection result" }
            }
            guard let context = elements.metadata.windowContext,
                  context.shouldFocusWebContent == request.allowWebFocusFallback,
                  context.includeMenuBarElements == request.includeMenuBarElements,
                  context.traversalBudget == request.traversalBudget
            else {
                return "detection request options"
            }
            return nil
        }
    }

    private static func validateOutputOptions(
        _ request: DesktopObservationOutputOptions,
        result: DesktopObservationResult,
        requireContentDigest: Bool) -> String?
    {
        let files = result.files
        if request.includeImageData, result.capture.imageData.isEmpty {
            return "requested inline capture pixels"
        }
        let requiresRawArtifact =
            request.saveRawScreenshot || request.saveAnnotatedScreenshot || request.saveSnapshot

        if requiresRawArtifact {
            guard let rawPath = files.rawScreenshotPath,
                  !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                return "requested raw screenshot output"
            }
            if let requestedPath = request.path,
               !requestedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                let expectedPath = ObservationOutputPathResolver.resolve(
                    path: requestedPath,
                    format: request.format,
                    defaultFileName: URL(fileURLWithPath: rawPath).lastPathComponent)
                guard self.pathsMatch(rawPath, expectedPath.path) else {
                    return "raw screenshot output path"
                }
            }
        } else if let rawPath = files.rawScreenshotPath {
            guard let capturePath = result.capture.savedPath,
                  self.pathsMatch(rawPath, capturePath)
            else {
                return "unexpected raw screenshot output"
            }
        }

        if request.saveAnnotatedScreenshot {
            guard let rawPath = files.rawScreenshotPath,
                  let annotatedPath = files.annotatedScreenshotPath,
                  self.pathsMatch(
                      annotatedPath,
                      ObservationOutputWriter.annotatedScreenshotPath(forRawScreenshotPath: rawPath))
            else {
                return "requested annotated screenshot output"
            }
        } else if files.annotatedScreenshotPath != nil {
            return "unexpected annotated screenshot output"
        }

        if let requestedSnapshotID = request.snapshotID,
           let elements = result.elements,
           elements.snapshotId != requestedSnapshotID
        {
            return "requested snapshot ID"
        }
        if request.saveSnapshot {
            let expectedSnapshotID = request.snapshotID ?? result.elements?.snapshotId
            guard let expectedSnapshotID,
                  !expectedSnapshotID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  files.publishedSnapshotID == expectedSnapshotID
            else {
                return "snapshot publication"
            }
        } else if files.publishedSnapshotID != nil {
            return "unexpected snapshot publication"
        }

        guard requireContentDigest else { return nil }
        if let mismatch = self.validateCaptureContentDigest(result) {
            return mismatch
        }
        if request.includeImageData {
            do {
                _ = try result.verifiedCaptureImageData(requirement: .requireDigest)
            } catch {
                return "inline capture content digest"
            }
        }
        return nil
    }

    private static func validateCaptureContentDigest(_ result: DesktopObservationResult) -> String? {
        guard let digest = result.captureContentDigest,
              self.isCanonicalSHA256(digest.captureImageSHA256)
        else {
            return "capture-content digest"
        }
        guard (result.files.rawScreenshotPath != nil) == (digest.rawScreenshotSHA256 != nil),
              digest.rawScreenshotSHA256.map(self.isCanonicalSHA256) ?? true
        else {
            return "raw screenshot content digest"
        }
        guard (result.files.annotatedScreenshotPath != nil) == (digest.annotatedScreenshotSHA256 != nil),
              digest.annotatedScreenshotSHA256.map(self.isCanonicalSHA256) ?? true
        else {
            return "annotated screenshot content digest"
        }
        return nil
    }

    private static func pathsMatch(_ lhs: String, _ rhs: String) -> Bool {
        guard !lhs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !rhs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        return URL(fileURLWithPath: lhs).standardizedFileURL.path
            == URL(fileURLWithPath: rhs).standardizedFileURL.path
    }

    private static func isCanonicalSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
        }
    }

    private static func validateApplicationEvidence(_ result: DesktopObservationResult) -> String? {
        guard let targetApp = result.target.app else {
            if result.capture.metadata.applicationInfo != nil ||
                result.target.detectionContext?.applicationProcessId != nil
            {
                return "unexpected application evidence"
            }
            if case .screen = result.target.kind {
                return self.validateScreenSemanticOwner(result.elements?.metadata.windowContext)
            }
            if result.elements?.metadata.windowContext?.applicationProcessId != nil {
                return "unexpected application evidence"
            }
            return nil
        }

        if result.target.window != nil {
            guard let captureApp = result.capture.metadata.applicationInfo,
                  let targetGeneration = targetApp.processStartIdentity,
                  captureApp.processIdentity == ApplicationProcessIdentity(
                      processIdentifier: targetApp.processIdentifier,
                      processStartIdentity: targetGeneration),
                  captureApp.bundleIdentifier == targetApp.bundleIdentifier,
                  captureApp.name == targetApp.name
            else {
                return "captured application identity"
            }
        }

        if let captureApp = result.capture.metadata.applicationInfo,
           captureApp.processIdentifier != targetApp.processIdentifier ||
           captureApp.bundleIdentifier != targetApp.bundleIdentifier ||
           captureApp.name != targetApp.name
        {
            return "captured application identity"
        }
        for context in self.windowContexts(result) {
            if let processIdentifier = context.applicationProcessId,
               processIdentifier != targetApp.processIdentifier
            {
                return "window-context process identity"
            }
            if let bundleIdentifier = context.applicationBundleId,
               bundleIdentifier != targetApp.bundleIdentifier
            {
                return "window-context application bundle"
            }
            if let name = context.applicationName, name != targetApp.name {
                return "window-context application name"
            }
        }

        let generations = [
            targetApp.processStartIdentity,
            result.capture.metadata.applicationInfo?.processStartIdentity,
            result.target.detectionContext?.windowMutationIdentity?.ownerProcessStartIdentity,
            result.capture.metadata.windowInfo?.mutationIdentity?.ownerProcessStartIdentity,
            result.elements?.metadata.windowContext?.windowMutationIdentity?.ownerProcessStartIdentity,
        ].compactMap(\.self)
        if let first = generations.first, generations.contains(where: { $0 != first }) {
            return "application process generation"
        }
        return nil
    }

    private static func validateScreenSemanticOwner(_ context: WindowContext?) -> String? {
        guard let context,
              context.applicationProcessId != nil || context.applicationProcessStartIdentity != nil ||
              context.windowID != nil || context.windowMutationIdentity != nil || context.focusedElement != nil
        else { return nil }
        let mismatch = "screen accessibility owner"
        guard context.applicationProcessId != nil else { return mismatch }
        if let windowID = context.windowID, windowID <= 0 || UInt32(exactly: windowID) == nil {
            return mismatch
        }
        if let bounds = context.windowBounds, !self.isValidBounds(bounds) {
            return mismatch
        }
        if let focused = context.focusedElement {
            guard focused.processIdentifier == context.applicationProcessId,
                  focused.windowID > 0, UInt32(exactly: focused.windowID) != nil,
                  !focused.role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  self.isValidBounds(focused.frame)
            else { return mismatch }
            if let windowID = context.windowID, focused.windowID != windowID {
                return mismatch
            }
            if let bounds = context.windowBounds,
               !bounds.contains(CGPoint(x: focused.frame.midX, y: focused.frame.midY))
            {
                return mismatch
            }
        }
        do {
            // Screen pixels have no app target. AX carries its own generation-bound semantic owner;
            // unreceipted window hints must never promote those pixels to exact-window authority.
            guard try DesktopTargetPlanning.DesktopTargetIdentityCoalescer.resolve([
                DesktopTargetEvidenceAdapter.evidence(context: context),
            ]) != nil else { return mismatch }
        } catch {
            return mismatch
        }
        return nil
    }

    private static func validateWindowEvidence(_ result: DesktopObservationResult) -> String? {
        guard let targetWindow = result.target.window else {
            if result.capture.metadata.windowInfo != nil ||
                result.target.detectionContext?.windowID != nil
            {
                return "unexpected window evidence"
            }
            if case .screen = result.target.kind {
                return nil
            }
            if result.elements?.metadata.windowContext?.windowID != nil {
                return "unexpected window evidence"
            }
            return nil
        }

        guard let captureWindow = result.capture.metadata.windowInfo,
              let targetIdentity = result.target.detectionContext?.windowMutationIdentity,
              captureWindow.mutationIdentity == targetIdentity
        else {
            return "captured window identity"
        }

        if captureWindow.windowID != targetWindow.windowID ||
            captureWindow.title != targetWindow.title ||
            captureWindow.bounds != targetWindow.bounds ||
            captureWindow.index != targetWindow.index
        {
            return "captured window identity"
        }
        // Read Chrome's profile names at most once, and only when an en dash title needs them.
        var loadedChromeProfileNames: Set<String>?
        let chromeProcessIdentifier = result.target.app?.processIdentifier ?? 0
        let chromeProfileNames = { () -> Set<String> in
            if let loadedChromeProfileNames {
                return loadedChromeProfileNames
            }
            let names = ChromeProfileMenuNames.current(processIdentifier: chromeProcessIdentifier)
            loadedChromeProfileNames = names
            return names
        }
        for context in self.windowContexts(result) {
            if let windowID = context.windowID, windowID != targetWindow.windowID {
                return "window-context window ID"
            }
            if let title = context.windowTitle,
               !Self.windowTitlesAgree(
                   title,
                   targetWindow.title,
                   applicationName: result.target.app?.name,
                   chromeProfileNames: chromeProfileNames)
            {
                return "window-context window title"
            }
            if let bounds = context.windowBounds, bounds != targetWindow.bounds {
                return "window-context window bounds"
            }
            if let identity = context.windowMutationIdentity,
               identity.windowID != targetWindow.windowID ||
               identity.ownerProcessIdentifier != result.target.app?.processIdentifier ||
               identity.capturedBounds != targetWindow.bounds
            {
                return "window-context exact-window receipt"
            }
        }
        if let identity = result.capture.metadata.windowInfo?.mutationIdentity,
           identity.windowID != targetWindow.windowID ||
           identity.ownerProcessIdentifier != result.target.app?.processIdentifier ||
           identity.capturedBounds != targetWindow.bounds
        {
            return "captured exact-window receipt"
        }
        return nil
    }

    private static func validateDisplayEvidence(
        _ request: DesktopObservationTargetRequest,
        result: DesktopObservationResult) -> String?
    {
        switch request {
        case let .screen(index):
            guard let display = result.capture.metadata.displayInfo else {
                return "captured screen identity"
            }
            if display.index != (index ?? 0) || !self.isValidBounds(display.bounds) {
                return "captured screen index"
            }
        case .allScreens:
            break
        case let .area(bounds):
            guard let display = result.capture.metadata.displayInfo else {
                return "captured area identity"
            }
            if display.bounds != bounds {
                return "captured area bounds"
            }
        case .menubar:
            guard let display = result.capture.metadata.displayInfo else {
                return "captured menu identity"
            }
            if display.bounds != result.target.bounds {
                return "captured menu bounds"
            }
        case .menubarPopover:
            guard let display = result.capture.metadata.displayInfo else {
                return "captured menu identity"
            }
            if result.target.window == nil {
                if display.bounds != result.target.bounds {
                    return "captured menu bounds"
                }
            } else if !self.isValidBounds(display.bounds) {
                return "captured menu display bounds"
            }
        case .frontmost, .app, .pid, .windowID:
            break
        }
        return nil
    }

    private static func validateDiagnosticEvidence(
        _ request: DesktopObservationTargetRequest,
        result: DesktopObservationResult) -> String?
    {
        guard let diagnostics = result.diagnostics.target else { return nil }
        guard diagnostics.requestedKind == self.requestedKind(request),
              diagnostics.resolvedKind == self.resolvedKind(result.target.kind),
              diagnostics.windowID == result.target.window?.windowID,
              diagnostics.bounds == result.target.bounds
        else {
            return "observation target diagnostics"
        }
        return nil
    }

    private static func application(_ app: ApplicationIdentity, matches identifier: String) -> Bool {
        let identifier = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if identifier.uppercased().hasPrefix("PID:"),
           let processIdentifier = Int32(identifier.dropFirst("PID:".count))
        {
            return app.processIdentifier == processIdentifier
        }
        return ApplicationIdentifierMatcher.matches(app, identifier: identifier)
    }

    private static func resolvedWindowID(_ target: ResolvedObservationTarget) -> CGWindowID? {
        guard case let .windowID(windowID) = target.kind else { return nil }
        return windowID
    }

    private static func windowContexts(_ result: DesktopObservationResult) -> [WindowContext] {
        [result.target.detectionContext, result.elements?.metadata.windowContext].compactMap(\.self)
    }

    /// Accepts a window title from another metadata layer when it identifies the same window.
    ///
    /// Windows Server reports the bare document title, while Accessibility may append the owning
    /// application name (Chrome reports "Document - Google Chrome" where CG reports "Document").
    /// With more than one profile, Chromium then appends " - {profile}". Korean stable Chrome
    /// localizes the browser label to "Chrome", so Accessibility reports
    /// "Document - Chrome - {profile}" while the macOS application name remains "Google Chrome".
    /// That decoration is accepted only for the validated application name "Google Chrome".
    /// It is read from the preserved title, before a trailing application suffix is removed, so
    /// document text that itself ends in "Google Chrome" and an opaque profile name such as
    /// "Google Chrome" are not consumed as the application decoration. The bounded
    /// " - Chrome - {profile}" decoration is removed first. British English Chrome instead reports
    /// "Document – {profile}" (U+2013). An en dash also separates page and site names, so that
    /// form is removed only when the text after it is one of `chromeProfileNames`, which is empty
    /// unless Chrome has more than one profile. The recovered page stays intact and
    /// must agree with the other title exactly, after that other title loses a trailing
    /// application suffix, or as its middle-elided form. WindowServer may elide the middle of a
    /// long document with a single U+2026 ellipsis, so either argument may be the truncated form.
    /// Only these documented forms are tolerated; every other difference still fails.
    static func windowTitlesAgree(
        _ candidate: String,
        _ reference: String,
        applicationName: String?,
        chromeProfileNames: () -> Set<String> = { [] }) -> Bool
    {
        let left = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if left == right {
            return true
        }
        let appName = applicationName?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Localized Chrome profile windows keep the document title and add
        // " - Chrome - {profile}" instead of " - Google Chrome". Match that grammar on the
        // preserved titles: stripping " - Google Chrome" first would eat a document that ends
        // with the application name, or a profile whose name is "Google Chrome".
        if Self.chromeLocalizedProfileTitlesAgree(
            left,
            right,
            applicationName: appName,
            profileNames: chromeProfileNames)
        {
            return true
        }
        let suffix = appName.flatMap { $0.isEmpty ? nil : " - \($0)" }
        // Strip each side's application suffix first: an Accessibility-side suffix would
        // otherwise hide the tail that a WindowServer-elided title must match.
        let leftBare = Self.strippingApplicationSuffix(left, suffix: suffix)
        let rightBare = Self.strippingApplicationSuffix(right, suffix: suffix)
        if leftBare == rightBare {
            return true
        }
        // WindowServer elides the middle of long titles; the AX layer still holds the full text.
        // Either side may be the elided one. A miss in the first orientation must not short-circuit
        // the second: a full title that itself contains an ellipsis is simply not a match for it.
        if Self.elidedTitleMatches(leftBare, fullTitle: rightBare) {
            return true
        }
        if Self.elidedTitleMatches(rightBare, fullTitle: leftBare) {
            return true
        }
        return false
    }

    /// Drops a trailing application-name suffix when the title carries one.
    private static func strippingApplicationSuffix(
        _ title: String,
        suffix: String?) -> String
    {
        guard let suffix, title.hasSuffix(suffix) else { return title }
        return String(title.dropLast(suffix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Accepts Chromium's localized stable-Chrome profile decoration for one validated app.
    ///
    /// `GetAccessibleWindowTitleForChannelAndProfile` builds "{page} - {localized browser name}"
    /// and, when more than one profile exists, "{that title} - {profile}". Korean resources
    /// localize the stable browser name to "Chrome", so the accessible title is
    /// "{page} - Chrome - {profile}" while WindowServer still reports "{page}". The macOS
    /// application name stays "Google Chrome", which is why the plain application suffix misses
    /// this form. British English resources use "{page} – {profile}" (U+2013) instead. The fixed
    /// marker " - Chrome - " with a non-empty opaque profile, or an en dash followed by one of
    /// Chrome's own profile names, is removed from the preserved title first. The recovered page
    /// must then agree with the other title exactly, or through that other title's application
    /// suffix and the middle-elision rule.
    private static func chromeLocalizedProfileTitlesAgree(
        _ left: String,
        _ right: String,
        applicationName: String?,
        profileNames: () -> Set<String>) -> Bool
    {
        guard applicationName == "Google Chrome" else { return false }
        let suffix = " - Google Chrome"
        for (title, other) in [(left, right), (right, left)] {
            for document in Self.chromeLocalizedProfileDocuments(title) {
                if Self.chromeProfileDocumentAgrees(document, with: other, applicationSuffix: suffix) {
                    return true
                }
            }
        }
        for (title, other) in [(left, right), (right, left)] {
            for document in Self.chromeEnDashProfileDocuments(title, profileNames: profileNames) {
                if Self.chromeProfileDocumentAgrees(document, with: other, applicationSuffix: suffix) {
                    return true
                }
            }
        }
        return false
    }

    /// Document prefixes of one "{page} - Chrome - {profile}" title.
    ///
    /// The profile is the non-empty text after a " - Chrome - " marker. A page title or a profile
    /// name may itself contain that marker, so every split is kept and the caller decides which
    /// document agrees with the other layer.
    private static func chromeLocalizedProfileDocuments(_ title: String) -> [String] {
        let marker = " - Chrome - "
        var documents: [String] = []
        var searchRange = title.startIndex..<title.endIndex
        while let markerRange = title.range(of: marker, range: searchRange) {
            let document = String(title[..<markerRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let profile = String(title[markerRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !document.isEmpty, !profile.isEmpty {
                documents.append(document)
            }
            searchRange = title.index(after: markerRange.lowerBound)..<title.endIndex
        }
        return documents
    }

    /// Document prefixes of one en-GB "{page} – {profile}" title whose profile Chrome really has.
    ///
    /// British English resources translate `IDS_ACCESSIBLE_WINDOW_TITLE_WITH_PROFILE_FORMAT` as
    /// "{window title} – {profile}" (U+2013), and on macOS the window title is the bare page, so
    /// Accessibility reports "{page} – {profile}" while WindowServer reports "{page}". Pages use
    /// the same separator between page and site ("Automations – Guesty"), so the text after an en
    /// dash is a profile only when it is exactly one of Chrome's profile names. Every such split is
    /// kept, which also recovers a page or a profile name that itself contains " – ". The names are
    /// requested only when the title has an en dash separator.
    private static func chromeEnDashProfileDocuments(
        _ title: String,
        profileNames: () -> Set<String>) -> [String]
    {
        let marker = " \u{2013} "
        guard title.contains(marker) else { return [] }
        let names = profileNames()
        guard !names.isEmpty else { return [] }
        var documents: [String] = []
        var searchRange = title.startIndex..<title.endIndex
        while let markerRange = title.range(of: marker, range: searchRange) {
            let document = String(title[..<markerRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let profile = String(title[markerRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !document.isEmpty, names.contains(profile) {
                documents.append(document)
            }
            searchRange = title.index(after: markerRange.lowerBound)..<title.endIndex
        }
        return documents
    }

    /// The recovered page agrees with the other layer's title.
    ///
    /// The page text stays intact. Only the other title may lose a trailing " - Google Chrome"
    /// suffix, so a document that itself ends with the application name is not rewritten before
    /// the comparison. Either side may be the middle-elided form of that page.
    private static func chromeProfileDocumentAgrees(
        _ document: String,
        with other: String,
        applicationSuffix: String) -> Bool
    {
        if document == other {
            return true
        }
        let otherBare = Self.strippingApplicationSuffix(other, suffix: applicationSuffix)
        if document == otherBare {
            return true
        }
        if Self.elidedTitleMatches(other, fullTitle: document)
            || Self.elidedTitleMatches(document, fullTitle: other)
        {
            return true
        }
        if otherBare != other,
           Self.elidedTitleMatches(otherBare, fullTitle: document)
           || Self.elidedTitleMatches(document, fullTitle: otherBare)
        {
            return true
        }
        return false
    }

    /// Reports whether `elided` is a WindowServer middle-elided form of `fullTitle`: it must carry
    /// a U+2026 ellipsis whose visible fragments occur in `fullTitle` in the same order. A title
    /// with no ellipsis, an unrelated fragment, or a reordered fragment never matches.
    private static func elidedTitleMatches(
        _ elided: String,
        fullTitle: String) -> Bool
    {
        guard elided.contains("\u{2026}") else { return false }
        let pieces = elided
            .split(separator: "\u{2026}", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        // Middle elision leaves visible text on both sides of every ellipsis. A leading, trailing or
        // doubled ellipsis would otherwise vanish here and let unrelated text pass.
        guard pieces.count >= 2, pieces.allSatisfy({ !$0.isEmpty }),
              let head = pieces.first,
              let tail = pieces.last,
              fullTitle.hasPrefix(head),
              fullTitle.hasSuffix(tail)
        else { return false }
        // The elided text must preserve the order of its visible fragments.
        var cursor = fullTitle.index(fullTitle.startIndex, offsetBy: head.count)
        for piece in pieces.dropFirst().dropLast() {
            guard let range = fullTitle.range(of: piece, range: cursor..<fullTitle.endIndex)
            else { return false }
            cursor = range.upperBound
        }
        let tailStart = fullTitle.index(fullTitle.endIndex, offsetBy: -tail.count)
        return cursor <= tailStart
    }

    private static func isValidBounds(_ bounds: CGRect) -> Bool {
        bounds.origin.x.isFinite && bounds.origin.y.isFinite &&
            bounds.width.isFinite && bounds.height.isFinite &&
            bounds.width > 0 && bounds.height > 0
    }

    private static func isValidSize(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    private static func requestedKind(_ target: DesktopObservationTargetRequest) -> String {
        switch target {
        case .screen: "screen"
        case .allScreens: "all-screens"
        case .frontmost: "frontmost"
        case .app: "app"
        case .pid: "pid"
        case .windowID: "window-id"
        case .area: "area"
        case .menubar: "menubar"
        case .menubarPopover: "menubar-popover"
        }
    }

    private static func resolvedKind(_ kind: ResolvedObservationKind) -> String {
        switch kind {
        case .screen: "screen"
        case .frontmost: "frontmost"
        case .appWindow: "app-window"
        case .windowID: "window-id"
        case .area: "area"
        case .menubar: "menubar"
        case .menubarPopover: "menubar-popover"
        }
    }
}
