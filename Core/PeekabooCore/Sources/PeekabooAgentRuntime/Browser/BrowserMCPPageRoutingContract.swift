import Foundation
import PeekabooFoundation

struct BrowserMCPToolCapabilityContract: Sendable, Equatable {
    enum ElementInput: Sendable, Equatable {
        case direct(String)
        case objectArray(arrayKey: String, elementKey: String)
        case stringArray(String)
        case decodedSingletonObjectValues(String)
    }

    enum ResponseProjection: Sendable, Equatable {
        case none
        case pages
        case snapshotAlways
        case snapshotWhen(Bool)
        case thirdPartySnapshot
    }

    enum Effect: Sendable, Equatable {
        case preserve
        case invalidateSnapshot
        case navigate
        case removePage
        case invalidateAllPages
    }

    let elementInputs: [ElementInput]
    let responseProjection: ResponseProjection
    let effect: Effect
}

/// Audited routing contract for the exactly pinned chrome-devtools-mcp dependency.
///
/// Keep this catalog synchronized with `scripts/test-chrome-devtools-mcp-contract.mjs`. Unknown raw tools fail
/// closed so a dependency/schema change cannot silently reintroduce selected-page routing.
enum BrowserMCPPageRoutingContract {
    enum Routing: Equatable {
        case pageTargeted
        case global
        case blockedSelectedPage
    }

    typealias ActionSemantics = BrowserToolActionSemantics

    static let dependencyVersion = "1.17.0"

    // CSS responses introduce nested element references that do not yet have an opaque-reference projection.
    // chrome-devtools-mcp-contract:unsupported-response-begin
    static let unsupportedResponseToolNames: Set<String> = ["get_css_styles"]
    // chrome-devtools-mcp-contract:unsupported-response-end

    // New provider tools need separate capability and effect audits before becoming caller-facing APIs.
    // chrome-devtools-mcp-contract:unavailable-begin
    static let unavailableToolNames: Set<String> = [
        "analyze_heapsnapshot_contexts",
        "configure_webauthn",
        "evaluate",
        "get_devtools_comments",
        "mock_network",
        "navigate",
        "open_devtools",
        "performance_analyze_custom_track",
        "remove_network_mock",
        "resolve_devtools_comment",
        "reveal_in_devtools",
        "screenshot",
        "set_logpoints",
    ]
    // chrome-devtools-mcp-contract:unavailable-end

    static let unsupportedToolNames = unsupportedResponseToolNames.union(unavailableToolNames)

    // chrome-devtools-mcp-contract:element-reference-path-begin
    static let elementReferencePathMarkers: Set<String> = [
        "click.uid",
        "drag.from_uid",
        "drag.to_uid",
        "evaluate_script.args[]",
        "execute_3p_developer_tool.params{*}.uid",
        "fill.uid",
        "fill_form.elements[].uid",
        "get_css_styles.uid",
        "hover.uid",
        "reveal_in_devtools.uid",
        "take_screenshot.uid",
        "upload_file.uid",
    ]
    // chrome-devtools-mcp-contract:element-reference-path-end

    // chrome-devtools-mcp-contract:page-response-begin
    static let pageResponseToolNames: Set<String> = [
        "close_page",
        "handle_dialog",
        "launch_pwa",
        "list_pages",
        "navigate_page",
        "new_page",
        "resize_page",
        "select_page",
        "uninstall_pwa",
    ]
    // chrome-devtools-mcp-contract:page-response-end

    // Action results may contain a partial list of opened pages, even without an included snapshot.
    // chrome-devtools-mcp-contract:opened-page-response-begin
    static let openedPageResponseToolNames: Set<String> = [
        "click",
        "click_at",
        "drag",
        "evaluate_script",
        "fill",
        "fill_form",
        "hover",
        "press_key",
        "type_text",
    ]
    // chrome-devtools-mcp-contract:opened-page-response-end

    // chrome-devtools-mcp-contract:snapshot-response-begin
    static let snapshotResponseToolNames: Set<String> = [
        "click",
        "click_at",
        "drag",
        "execute_3p_developer_tool",
        "fill",
        "fill_form",
        "hover",
        "press_key",
        "take_snapshot",
        "upload_file",
        "wait_for",
    ]
    // chrome-devtools-mcp-contract:snapshot-response-end

    // chrome-devtools-mcp-contract:page-scoped-begin
    static let pageScopedToolNames: Set<String> = [
        "click",
        "click_at",
        "configure_webauthn",
        "drag",
        "emulate",
        "execute_3p_developer_tool",
        "execute_webmcp_tool",
        "fill",
        "fill_form",
        "get_console_message",
        "get_css_styles",
        "get_devtools_comments",
        "get_network_request",
        "get_tab_id",
        "handle_dialog",
        "hover",
        "lighthouse_audit",
        "list_3p_developer_tools",
        "list_console_messages",
        "list_network_requests",
        "list_webmcp_tools",
        "mock_network",
        "navigate_page",
        "open_devtools",
        "performance_analyze_custom_track",
        "performance_analyze_insight",
        "performance_start_trace",
        "performance_stop_trace",
        "press_key",
        "remove_network_mock",
        "resolve_devtools_comment",
        "resize_page",
        "reveal_in_devtools",
        "screencast_start",
        "screencast_stop",
        "set_logpoints",
        "take_heapsnapshot",
        "take_screenshot",
        "take_snapshot",
        "type_text",
        "upload_file",
        "wait_for",
    ]
    // chrome-devtools-mcp-contract:page-scoped-end

    // These upstream tools are not marked `pageScoped`, but their schemas still require `pageId`.
    // chrome-devtools-mcp-contract:explicit-page-target-begin
    static let explicitPageTargetToolNames: Set<String> = [
        "close_page",
        "evaluate_script",
        "select_page",
    ]
    // chrome-devtools-mcp-contract:explicit-page-target-end

    // chrome-devtools-mcp-contract:global-begin
    static let globalToolNames: Set<String> = [
        "analyze_heapsnapshot_contexts",
        "close_heapsnapshot",
        "compare_heapsnapshots",
        "get_heapsnapshot_class_nodes",
        "get_heapsnapshot_details",
        "get_heapsnapshot_dominators",
        "get_heapsnapshot_duplicate_strings",
        "get_heapsnapshot_edges",
        "get_heapsnapshot_object_details",
        "get_heapsnapshot_retainers",
        "get_heapsnapshot_retaining_paths",
        "get_heapsnapshot_summary",
        "get_os_app_state",
        "install_extension",
        "install_pwa",
        "launch_pwa",
        "list_extensions",
        "list_pages",
        "new_page",
        "query_heapsnapshot_objects",
        "reload_extension",
        "uninstall_extension",
        "uninstall_pwa",
    ]
    // chrome-devtools-mcp-contract:global-end

    // These schema-global tools still read upstream's shared selected page internally and cannot be routed safely.
    // chrome-devtools-mcp-contract:blocked-selected-page-begin
    static let blockedSelectedPageToolNames: Set<String> = [
        "evaluate",
        "navigate",
        "screenshot",
        "trigger_extension_action",
    ]
    // chrome-devtools-mcp-contract:blocked-selected-page-end

    static let pageTargetedToolNames = pageScopedToolNames.union(explicitPageTargetToolNames)
    static let allToolNames = pageTargetedToolNames
        .union(globalToolNames)
        .union(blockedSelectedPageToolNames)
    static let readOnlyToolNames = BrowserToolActionSemantics.readOnlyToolNames
    static let mutatingToolNames = BrowserToolActionSemantics.mutatingToolNames
    static let argumentDependentToolNames = BrowserToolActionSemantics.argumentDependentToolNames
    static let allSemanticToolNames = BrowserToolActionSemantics.allToolNames

    static func routing(for toolName: String) -> Routing? {
        if self.pageTargetedToolNames.contains(toolName) {
            return .pageTargeted
        }
        if self.globalToolNames.contains(toolName) {
            return .global
        }
        if self.blockedSelectedPageToolNames.contains(toolName) {
            return .blockedSelectedPage
        }
        return nil
    }

    static func actionSemantics(
        for toolName: String,
        arguments: [String: Any]) -> ActionSemantics?
    {
        BrowserToolActionSemantics.classify(toolName: toolName) { name in
            arguments[name] as? Bool
        }
    }

    static func unsupportedArgument(for toolName: String, arguments: [String: Any]) -> String? {
        switch toolName {
        case "evaluate_script" where arguments["sourcePath"] != nil: "sourcePath"
        case "screencast_start" where arguments["browserWindow"] != nil: "browserWindow"
        case "take_snapshot" where arguments["selector"] != nil: "selector"
        default: nil
        }
    }

    static func capabilityContract(
        for toolName: String,
        arguments: [String: Any] = [:]) -> BrowserMCPToolCapabilityContract?
    {
        guard self.routing(for: toolName) != nil,
              !self.unsupportedToolNames.contains(toolName),
              self.unsupportedArgument(for: toolName, arguments: arguments) == nil else { return nil }
        let elementInputs: [BrowserMCPToolCapabilityContract.ElementInput] = switch toolName {
        case "click", "fill", "hover", "take_screenshot", "upload_file":
            [.direct("uid")]
        case "drag":
            [.direct("from_uid"), .direct("to_uid")]
        case "fill_form":
            [.objectArray(arrayKey: "elements", elementKey: "uid")]
        case "evaluate_script":
            [.stringArray("args")]
        case "execute_3p_developer_tool":
            [.decodedSingletonObjectValues("params")]
        default:
            []
        }

        let responseProjection: BrowserMCPToolCapabilityContract.ResponseProjection = switch toolName {
        case "list_pages", "select_page", "close_page", "new_page", "navigate_page", "resize_page",
             "handle_dialog", "launch_pwa", "uninstall_pwa":
            .pages
        case "take_snapshot", "wait_for":
            .snapshotAlways
        case "click", "click_at", "drag", "fill", "fill_form", "hover", "press_key", "upload_file":
            .snapshotWhen(arguments["includeSnapshot"] as? Bool == true)
        case "execute_3p_developer_tool":
            .thirdPartySnapshot
        default:
            .none
        }

        let effect: BrowserMCPToolCapabilityContract.Effect = switch toolName {
        case "close_page":
            .removePage
        case "navigate_page":
            .navigate
        case "performance_start_trace" where arguments["reload"] as? Bool != false:
            .navigate
        case "lighthouse_audit" where arguments["mode"] as? String != "snapshot":
            .navigate
        case "install_extension", "reload_extension", "uninstall_extension", "install_pwa", "launch_pwa",
             "uninstall_pwa":
            .invalidateAllPages
        default:
            self.actionSemantics(for: toolName, arguments: arguments) == .mutating &&
                self.routing(for: toolName) == .pageTargeted
                ? .invalidateSnapshot
                : .preserve
        }
        return BrowserMCPToolCapabilityContract(
            elementInputs: elementInputs,
            responseProjection: responseProjection,
            effect: effect)
    }
}
