import AXorcist
import PeekabooFoundation

/// AppKit can expose an NSOpenPanel as a nonmodal standard window. Its title and
/// identifier alone are not enough to grant button actions on a document window.
@MainActor
final class DialogNativePanel {
    let root: Element
    private(set) var hierarchy: DialogMetadataReader.PanelChildren = [:]
    private(set) var buttons: [Element] = []
    private var columns: Set<Element> = []
    private var columnContents: [Element: Element] = [:]
    private var controls: [Element: [String]] = [:]

    init(root: Element) {
        self.root = root
    }

    nonisolated static func matches(_ evidence: DialogElementEvidence) -> Bool {
        (evidence.role == "AXSheet" ||
            (evidence.role == "AXWindow" && evidence.subrole == "AXStandardWindow")) &&
            (evidence.identifier == "open-panel" || evidence.identifier == "save-panel")
    }

    var hasActionPair: Bool {
        guard self.controls.count == 1, let identifiers = self.controls.values.first else { return false }
        return identifiers.filter { $0 == "CancelButton" }.count == 1 &&
            identifiers.filter { $0 == "OKButton" }.count == 1
    }

    func isColumnContent(_ element: Element, parent: Element?) -> Bool {
        guard let parent else { return false }
        return self.columnContents[element] == parent
    }

    func record(
        _ element: Element,
        parent: Element?,
        node: DialogHierarchyNode,
        readers: DialogDiscoveryReaders,
        owner: ApplicationProcessIdentity,
        budget: DialogOperationDeadline) async throws
    {
        switch node.evidence.role {
        case "AXSplitGroup" where parent == self.root:
            self.controls[element] = []
        case "AXButton":
            self.buttons.append(element)
            if let parent, self.controls[parent] != nil {
                let identifier = try await readers.panelIdentifier(element, owner, budget)
                self.controls[parent]?.append(identifier)
            }
        case "AXBrowser":
            if try await readers.panelIdentifier(element, owner, budget) == "ColumnView" {
                let columns = try await readers.panelElements(element, "AXColumns", owner, budget)
                self.columns.formUnion(columns)
            }
        case "AXScrollArea" where self.columns.contains(element):
            let contents = try await readers.panelElements(element, "AXContents", owner, budget)
            if contents.count == 1, let list = contents.first {
                self.columnContents[list] = element
            }
        default:
            break
        }
        self.hierarchy[DialogAXReadIdentity(element: element.underlyingElement)] = node.children.map {
            DialogAXReadIdentity(element: $0.underlyingElement)
        }
    }
}

extension DialogService {
    /// AXFocusedWindow may publish an attached sheet as a separate inventory row.
    /// Keep the document receipt for app selection, never merge distinct children.
    static func removingSheetAliases<Candidate>(
        _ candidates: [Candidate],
        window: (Candidate) -> Element,
        panel: (Candidate) -> Element?) -> [Candidate]
    {
        let attached = Set(candidates.filter { window($0) != panel($0) }.compactMap(panel))
        return candidates.filter { window($0) != panel($0) || !attached.contains(window($0)) }
    }
}
