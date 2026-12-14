import CoreGraphics
import PeekabooAutomationKit
import Testing
@testable import PeekabooBridge

struct ChromeTabGroupTitleTests {
    private let page = "Notes – Site"
    private let grouped = "Notes – Site – Part of group Research – Q4"
    private let content = CGRect(x: 0, y: 90, width: 800, height: 600)

    private func tab(_ title: String, selected: Bool = true, inPage: Bool = false) -> DetectedElement {
        DetectedElement(
            id: "tab",
            type: .radioButton,
            bounds: inPage ? self.content : CGRect(x: 220, y: 10, width: 150, height: 30),
            isSelected: selected,
            attributes: ["role": "AXRadioButton", "title": title])
    }

    private func header(
        _ name: String = "Research – Q4",
        tabs: String = "1 Tab, •  Notes – Site",
        inPage: Bool = false) -> DetectedElement
    {
        DetectedElement(
            id: "group",
            type: .group,
            bounds: inPage ? self.content : CGRect(x: 10, y: 10, width: 80, height: 30),
            attributes: ["role": "AXTabGroup", "title": " group \(name) – \(tabs) – Expanded"])
    }

    private func web(_ title: String) -> DetectedElement {
        DetectedElement(
            id: "page",
            type: .other,
            bounds: self.content,
            attributes: ["role": "AXWebArea", "title": title])
    }

    private func agrees(
        _ title: String,
        _ rows: [DetectedElement],
        app: String = "Google Chrome",
        method: String = "AXorcist",
        truncation: DetectionTruncationInfo? = nil) -> Bool
    {
        PeekabooBridgeDesktopObservationBinding.windowTitlesAgree(
            title,
            self.page,
            applicationName: app,
            detection: ElementDetectionResult(
                snapshotId: "snapshot",
                screenshotPath: "",
                elements: DetectedElements(other: rows),
                metadata: DetectionMetadata(
                    detectionTime: 0,
                    elementCount: rows.count,
                    method: method,
                    truncationInfo: truncation)),
            chromeProfileNames: { ["Work", "Personal"] })
    }

    @Test
    func `en-GB group comes from the selected tab and the profile from the menu`() {
        let rows = [self.header(), self.tab(self.grouped), self.web(self.page)]
        let strip = DetectedElement(
            id: "strip",
            type: .group,
            bounds: CGRect(x: 0, y: 0, width: 490, height: 45),
            attributes: ["role": "AXTabGroup", "title": "Tab strip"])
        #expect(self.agrees(self.grouped, [strip] + rows))
        let incomplete = DetectionTruncationInfo(incompleteAccessibilityRead: true)
        #expect(!self.agrees(self.grouped, rows, truncation: incomplete))
        #expect(self.agrees(self.grouped, rows))
        #expect(self.agrees(self.grouped + " – Work", rows))
        #expect(!self.agrees(self.grouped + " – Unknown", rows))
        #expect(!self.agrees(self.page + " – Part of group Other – Work", rows))
        #expect(!self.agrees(self.grouped, rows, app: "Safari"))
        #expect(!self.agrees(self.grouped, rows, method: "AXorcist (cached)"))
    }

    @Test
    func `a literal group label needs a matching native header at the selected tab position`() {
        let tab = self.tab(self.grouped)
        let web = self.web(self.page)
        #expect(!self.agrees(self.grouped, [tab, web]))
        #expect(!self.agrees(self.grouped, [self.header("Research"), tab, web]))
        #expect(!self.agrees(self.grouped, [self.header("Research – Q4 – Draft"), tab, web]))
        #expect(!self.agrees(self.grouped, [self.header(inPage: true), tab, web]))
        let first = DetectedElement(
            id: "first",
            type: .radioButton,
            bounds: CGRect(x: 95, y: 10, width: 120, height: 30),
            isSelected: false,
            attributes: ["role": "AXRadioButton", "title": "Other – Part of group Research – Q4"])
        let group = self.header(tabs: "2 Tabs, •  Other, •  Notes – Site")
        #expect(self.agrees(self.grouped, [group, first, tab, web]))
        #expect(!self.agrees(self.grouped, [group, tab, web]))
        #expect(!self.agrees(self.grouped, [self.header(), first, tab, web]))
    }

    @Test
    func `a page or control imitating a grouped title is insufficient`() {
        let tab = self.tab(self.grouped)
        let web = self.web(self.page)
        let header = self.header()
        for rows in [[web], [tab], [tab, web, web], [tab, tab, web]] {
            #expect(!self.agrees(self.grouped, [header] + rows))
        }
        #expect(!self.agrees(self.grouped, [header, self.tab(self.grouped, selected: false), web]))
        #expect(!self.agrees(self.grouped, [header, self.tab(self.grouped, inPage: true), web]))
        #expect(!self.agrees(self.grouped, [header, tab, self.web(self.grouped)]))
        let blank = self.page + " – Part of group  "
        #expect(!self.agrees(blank, [self.tab(blank), web]))
        let memory = self.tab(self.grouped + " – Memory usage: 120 MB")
        #expect(!self.agrees(self.grouped, [header, memory, web]))
        let site = self.page + " – Example"
        #expect(!self.agrees(site, [self.tab(site), web]))
    }
}
