import AppKit
@preconcurrency import AXorcist
import Foundation
import PeekabooFoundation

@MainActor
extension DockService {
    func listDockItemsImpl(
        includeAll: Bool,
        runningApplications: () -> [NSRunningApplication] = { NSWorkspace.shared.runningApplications },
        dockElements: @MainActor (NSRunningApplication) throws -> [Element] = DockService.dockElements,
        copyAttributes: @MainActor (Element, [String]) -> [Any]? = DockService.copyDockAttributes) throws -> [DockItem]
    {
        let applications = runningApplications()
        guard let dock = applications.first(where: { $0.bundleIdentifier == "com.apple.dock" }) else {
            throw PeekabooError.operationError(message: "Dock application not found or not running.")
        }
        let elements = try dockElements(dock)
        lazy var index = DockApplicationIndex(applications)
        func bundleIdentifier(for item: DockItemAttributes) -> String? {
            if let url = item.url {
                return Self.applicationBundleIdentifier(at: url)
            }
            return index.bundleIdentifier(for: item.title, running: item.running)
        }

        return elements.indexed().compactMap { offset, element in
            let attributes = DockItemAttributes(element: element, copyAttributes: copyAttributes)
            let type = Self.dockItemType(subrole: attributes.subrole)
            guard includeAll || type != .separator else { return nil }
            let isApplication = type == .application
            return DockItem(
                index: offset,
                title: attributes.title,
                itemType: type,
                isRunning: isApplication ? attributes.running : nil,
                bundleIdentifier: isApplication ? bundleIdentifier(for: attributes) : nil,
                position: attributes.position,
                size: attributes.size)
        }
    }

    private static func dockElements(in application: NSRunningApplication) throws -> [Element] {
        let dock = AXApp(application).element
        guard let list = dock.children()?.first(where: { $0.role() == "AXList" }) else {
            throw PeekabooError.operationError(message: "Dock item list not found.")
        }
        return list.children() ?? []
    }

    private static func copyDockAttributes(from element: Element, names: [String]) -> [Any]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(
            element.underlyingElement, names as CFArray, [], &values) == .success
        else { return nil }
        return values as? [Any]
    }

    func findDockItemImpl(name: String) async throws -> DockItem {
        let items = try await listDockItems(includeAll: false)
        let candidates = items.map { item in
            DeterministicDesktopLeafSelector.Candidate(
                value: item,
                index: item.index,
                displayName: item.title,
                matchFields: [item.title],
                stableIdentity: DeterministicDesktopLeafSelector.stableIdentity([
                    item.title,
                    item.itemType.rawValue,
                    item.bundleIdentifier,
                    item.position.map { "\($0.x),\($0.y)" },
                    item.size.map { "\($0.width),\($0.height)" },
                ]))
        }
        do {
            return try DeterministicDesktopLeafSelector.select(named: name, from: candidates).candidate.value
        } catch let error as DesktopLeafSelectionError {
            switch error {
            case .notFound, .invalidIndex:
                throw DockError.itemNotFound(name)
            case let .ambiguous(_, matches):
                throw PeekabooError.invalidInput(
                    "Dock item selector '\(name)' is ambiguous: \(matches.joined(separator: ", ")). " +
                        "Use the exact Dock item title shown by 'peekaboo dock list'.")
            }
        }
    }

    nonisolated static func dockItemType(subrole: String) -> DockItemType {
        switch subrole {
        case "AXApplicationDockItem":
            .application
        case "AXFolderDockItem":
            .folder
        case "AXFileDockItem":
            .file
        case "AXURLDockItem":
            .url
        case "AXMinimizedWindowDockItem":
            .minimizedWindow
        case "AXSeparatorDockItem":
            .separator
        case "AXTrashDockItem":
            .trash
        default:
            .unknown
        }
    }

    nonisolated static func applicationBundleIdentifier(at url: URL) -> String? {
        guard url.isFileURL, let identifier = Bundle(url: url)?.bundleIdentifier, !identifier.isEmpty else {
            return nil
        }
        return identifier
    }
}

private struct DockItemAttributes {
    let title: String
    let subrole: String
    let position: CGPoint?
    let size: CGSize?
    let running: Bool?
    let url: URL?

    private static let names = [
        kAXTitleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute,
        "AXIsApplicationRunning", kAXURLAttribute,
    ]

    @MainActor
    init(element: Element, copyAttributes: @MainActor (Element, [String]) -> [Any]?) {
        guard let values = copyAttributes(element, Self.names), values.count == Self.names.count else {
            self.title = element.title() ?? ""
            self.subrole = element.subrole() ?? ""
            self.position = element.position()
            self.size = element.size()
            self.running = element.attribute(Attribute<Bool>("AXIsApplicationRunning"))
            self.url = element.url()
            return
        }
        self.title = values[0] as? String ?? ""
        self.subrole = values[1] as? String ?? ""
        self.position = AXDescriptorReader.cgPointValue(values[2])
        self.size = AXDescriptorReader.cgSizeValue(values[3])
        self.running = values[4] as? Bool
        self.url = values[5] as? URL
    }
}

struct DockApplicationIndex {
    private let byName: [String: [NSRunningApplication]]

    init(_ applications: [NSRunningApplication]) {
        var byName: [String: [NSRunningApplication]] = [:]
        for app in applications where !app.isTerminated && app.activationPolicy == .regular {
            guard let name = app.localizedName else { continue }
            byName[name, default: []].append(app)
        }
        self.byName = byName
    }

    func bundleIdentifier(
        for title: String,
        running: Bool?,
        installedIdentifiers: (String) -> [String] = DockApplicationIndex.installedIdentifiers) -> String?
    {
        guard !title.isEmpty else { return nil }
        if running != false, let matches = self.byName[title] {
            guard matches.count == 1, let identifier = matches.first?.bundleIdentifier, !identifier.isEmpty else {
                return nil
            }
            if running == nil, installedIdentifiers(title).contains(where: { $0 != identifier }) {
                return nil
            }
            return identifier
        }
        guard running != true else { return nil }
        let identifiers = installedIdentifiers(title)
        return identifiers.count == 1 ? identifiers.first : nil
    }

    private static func installedIdentifiers(for title: String) -> [String] {
        guard !title.contains("/") else { return [] }
        let name = title.hasSuffix(".app") ? title : "\(title).app"
        let directories = ["/Applications", "/System/Applications", "/Applications/Utilities", "~/Applications"]
        return directories.compactMap { directory -> String? in
            let path = (directory as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(name, isDirectory: true)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return DockService.applicationBundleIdentifier(at: url)
        }
    }
}
