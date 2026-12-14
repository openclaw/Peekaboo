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
        shared: Bool = false,
        inPage: Bool = false) -> DetectedElement
    {
        let state = shared ? "Shared" : ""
        return DetectedElement(
            id: "group",
            type: .group,
            bounds: inPage ? self.content : CGRect(x: 10, y: 10, width: 80, height: 30),
            attributes: ["role": "AXTabGroup", "title": "\(state) group \(name) – \(tabs) – Expanded"])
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
        page: String? = nil,
        app: String = "Google Chrome",
        method: String = "AXorcist",
        truncation: DetectionTruncationInfo? = nil) -> Bool
    {
        PeekabooBridgeDesktopObservationBinding.windowTitlesAgree(
            title,
            page ?? self.page,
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
    func `shared groups still need the exact group name`() {
        let tab = self.tab(self.grouped)
        let web = self.web(self.page)
        #expect(self.agrees(self.grouped, [self.header(shared: true), tab, web]))
        #expect(!self.agrees(self.grouped, [self.header("Research", shared: true), tab, web]))
    }

    @Test
    func `only the header can shorten a long title at Chrome's limit`() {
        let page = "Monthly report on customer satisfaction scores and reviews"
        let title = page + " – Part of group Research – Q4"
        let header = self.header(tabs: "1 Tab, •  Monthly report on customer satisfaction scores…")
        let tab = self.tab(title)
        let web = self.web(page)
        #expect(self.agrees(title, [header, tab, web], page: page))
        let short = self.header(tabs: "1 Tab, •  Monthly report…")
        #expect(!self.agrees(title, [short, tab, web], page: page))
        #expect(!self.agrees(title, [header, tab, self.web(page + " draft")], page: page))
    }

    @Test
    func `header truncation counts UTF-16 units and trims the space before the ellipsis`() {
        let page = "📚 Monthly log on customer satisfaction score and feedback"
        let title = page + " – Part of group Research – Q4"
        let header = self.header(tabs: "1 Tab, •  📚 Monthly log on customer satisfaction score…")
        #expect(self.agrees(title, [header, self.tab(title), self.web(page)], page: page))
    }

    @Test(arguments: [
        (": A📚 review", ": A\u{FFFD}…"),
        (" 葛\u{E0100}飾区 review", " 葛\u{E0100}…"),
    ])
    func `header cutoff uses UTF-16 code units`(suffix: String, shortened: String) {
        let prefix = "Monthly project report and approval for Q4"
        let page = prefix + suffix
        let title = page + " – Part of group Research – Q4"
        let header = self.header(tabs: "1 Tab, •  " + prefix + shortened)
        #expect(self.agrees(title, [header, self.tab(title), self.web(page)], page: page))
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
