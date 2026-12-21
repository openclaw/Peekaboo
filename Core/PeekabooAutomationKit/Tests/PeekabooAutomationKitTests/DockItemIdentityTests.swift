import AppKit
import AXorcist
import Foundation
import PeekabooFoundation
import Testing
@testable import PeekabooAutomationKit

@MainActor
struct DockItemIdentityTests {
    private let tile = Element(AXUIElementCreateApplication(951_060))
    private let dock = DockTestApplication("Dock", "com.apple.dock")
    private let safari = DockTestApplication("Safari", "com.apple.Safari")
    private let preview = DockTestApplication("Safari Technology Preview", "com.apple.SafariTechnologyPreview")

    @Test
    func `only one exact regular application can identify a tile without a URL`() throws {
        let helper = DockTestApplication("Safari", "com.example.helper", policy: .prohibited)
        for apps in [[self.preview, self.safari, helper], [self.safari, self.preview], [helper, self.safari]] {
            let item = try self.item("Safari", applications: apps)
            #expect(item.bundleIdentifier == "com.apple.Safari")
        }
        let duplicate = DockTestApplication("Safari", "com.example.other")
        #expect(try self.item("Safari", applications: [self.safari, duplicate]).bundleIdentifier == nil)
        let similar = DockTestApplication("Fixture Preview", "com.example.preview")
        #expect(try self.item("Fixture", applications: [similar]).bundleIdentifier == nil)
    }

    @Test
    func `unknown running state cannot resolve conflicting installed and running bundles`() {
        let index = DockApplicationIndex([self.safari])
        let installed = { (_: String) in ["com.example.other"] }
        #expect(index.bundleIdentifier(for: "Safari", running: nil, installedIdentifiers: installed) == nil)
        #expect(index
            .bundleIdentifier(for: "Safari", running: true, installedIdentifiers: installed) == "com.apple.Safari")
        #expect(index
            .bundleIdentifier(for: "Safari", running: false, installedIdentifiers: installed) == "com.example.other")
    }

    @Test
    func `a running tile needs a running match even when an installed file has its name`() {
        let index = DockApplicationIndex([])
        let installed = { (_: String) in ["com.example.stopped"] }
        #expect(index.bundleIdentifier(for: "Editor", running: true, installedIdentifiers: installed) == nil)
    }

    @Test
    func `the bundle at a renamed inactive tile wins even when another app has its title`() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).app")
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let info = ["CFBundleIdentifier": "com.example.renamed", "CFBundlePackageType": "APPL"]
        try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
        let item = try self.item("Safari", applications: [self.safari], url: url, running: false)
        #expect(item.isRunning == false)
        #expect(item.bundleIdentifier == "com.example.renamed")
        let evidence = try self.launchEvidence(url: url)
        #expect(evidence.selectedIdentifier == item.bundleIdentifier)
        #expect(try self.launchEvidence(url: nil).selectedIdentifier == nil)
        let missing = url.appendingPathComponent("Missing.app")
        #expect(try self.item("Safari", applications: [self.safari], url: missing).bundleIdentifier == nil)
    }

    @Test(arguments: [true, false])
    func `one inventory and one batch per tile preserve sparse values and original indices`(includeAll: Bool) throws {
        var inventories = 0
        var batches = 0
        var missing = AXError.noValue
        let sparse = try #require(AXValueCreate(.axError, &missing))
        var point = CGPoint(x: 100, y: 20)
        var size = CGSize(width: 40, height: 40)
        let position = try #require(AXValueCreate(.cgPoint, &point))
        let dimensions = try #require(AXValueCreate(.cgSize, &size))
        let items = try DockService().listDockItemsImpl(
            includeAll: includeAll,
            runningApplications: {
                inventories += 1
                return [self.dock, self.preview, self.safari]
            },
            dockElements: { _ in Array(repeating: self.tile, count: 36) },
            copyAttributes: { _, names in
                defer { batches += 1 }
                #expect(names == ["AXTitle", "AXSubrole", "AXPosition", "AXSize", "AXIsApplicationRunning", "AXURL"])
                switch batches {
                case 32...34: return ["", "AXSeparatorDockItem", sparse, sparse, sparse, sparse]
                case 35: return ["Trash", "AXTrashDockItem", position, dimensions, true, sparse]
                default: return ["Safari", "AXApplicationDockItem", sparse, sparse, sparse, sparse]
                }
            })
        #expect(inventories == 1)
        #expect(batches == 36)
        #expect(items.map(\.index) == (includeAll ? Array(0..<36) : Array(0..<32) + [35]))
        #expect(items.filter { $0.itemType == .separator }.count == (includeAll ? 3 : 0))
        #expect(items.first == DockItem(
            index: 0,
            title: "Safari",
            itemType: .application,
            bundleIdentifier: "com.apple.Safari"))
        #expect(items.last == DockItem(index: 35, title: "Trash", itemType: .trash, position: point, size: size))
    }

    private func launchEvidence(url: URL?) throws -> DesktopSelectedLeafEvidence {
        let snapshot = DockLeafSnapshot(
            element: self.tile,
            index: 0,
            title: "Safari",
            identifier: "com.example.ax-identifier",
            role: "AXDockItem",
            subrole: "AXApplicationDockItem",
            frame: CGRect(x: 0, y: 0, width: 40, height: 40),
            url: url)
        let selection = try DockService.selectDockLeaf(named: "Saf", snapshots: [snapshot])
        return try DockService.dockLeafEvidence(
            selection: selection,
            processIdentity: ApplicationProcessIdentity(processIdentifier: 42, processStartIdentity: 420),
            kind: .dockItem,
            forLaunch: true)
    }

    private func item(
        _ title: String,
        applications: [NSRunningApplication],
        url: URL? = nil,
        running: Bool = true) throws -> DockItem
    {
        let items = try DockService().listDockItemsImpl(
            includeAll: true,
            runningApplications: { [self.dock] + applications },
            dockElements: { _ in [self.tile] },
            copyAttributes: { _, _ in
                [title, "AXApplicationDockItem", NSNull(), NSNull(), running, url as Any]
            })
        return try #require(items.first)
    }
}

private final class DockTestApplication: NSRunningApplication, @unchecked Sendable {
    private let name: String
    private let identifier: String
    private let policy: NSApplication.ActivationPolicy

    init(_ name: String, _ identifier: String, policy: NSApplication.ActivationPolicy = .regular) {
        self.name = name
        self.identifier = identifier
        self.policy = policy
        super.init()
    }

    override var localizedName: String? {
        self.name
    }

    override var bundleIdentifier: String? {
        self.identifier
    }

    override var activationPolicy: NSApplication.ActivationPolicy {
        self.policy
    }

    override var isTerminated: Bool {
        false
    }
}
