import Foundation
import PeekabooAutomationKit
import Testing
@testable import PeekabooBridge

struct ChromeLocalProfileNamesTests {
    private static func localState(_ infoCache: [String: [String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": infoCache]])
    }

    @Test
    func `every display form chrome can append is reported`() throws {
        let data = try Self.localState([
            "Default": ["name": "Work", "is_using_default_name": false],
            "Profile 1": [
                "name": "Person 1",
                "gaia_given_name": "Ana",
                "gaia_name": "Ana Example",
                "user_name": "ana@example.com",
            ],
            "Profile 2": ["name": "Shared", "enterprise_label": "Acme", "gaia_name": "Ben Example"],
        ])
        #expect(ChromeLocalProfileNames.names(fromLocalState: data) == [
            "Work",
            "Person 1", "Ana", "ana@example.com", "Ana (Person 1)",
            "Acme", "Ben Example", "Ben Example (Acme)",
        ])
    }

    /// Chromium adds no profile decoration with a single profile.
    @Test
    func `a single profile reports no names`() throws {
        let data = try Self.localState(["Default": ["name": "Work"]])
        #expect(ChromeLocalProfileNames.names(fromLocalState: data).isEmpty)
    }

    @Test
    func `empty names and malformed local state report no names`() throws {
        let blank = try Self.localState([
            "Default": ["name": "  ", "gaia_name": ""],
            "Profile 1": ["name": "Personal"],
        ])
        #expect(ChromeLocalProfileNames.names(fromLocalState: blank) == ["Personal"])
        #expect(ChromeLocalProfileNames.names(fromLocalState: Data("{".utf8)).isEmpty)
        #expect(ChromeLocalProfileNames.names(fromLocalState: Data("[]".utf8)).isEmpty)
        #expect(ChromeLocalProfileNames.names(
            fromLocalState: Data(#"{"profile":{"info_cache":[]}}"#.utf8)).isEmpty)
    }

    @Test
    func `current reads stable chrome local state through the stable reader`() throws {
        let data = try Self.localState(["Default": ["name": "Work"], "Profile 1": ["name": "Personal"]])
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let reader = StableRegularFileReader { url, limit in
            #expect(url.path == "/Users/example/Library/Application Support/Google/Chrome/Local State")
            #expect(limit == ChromeLocalProfileNames.maximumLocalStateByteCount)
            return data
        }
        #expect(ChromeLocalProfileNames.current(homeDirectory: home, reader: reader) == ["Work", "Personal"])
    }

    @Test
    func `an unreadable local state reports no names`() {
        let reader = StableRegularFileReader { url, _ in
            throw StableRegularFileReadError.unavailable(url.path)
        }
        #expect(ChromeLocalProfileNames.current(
            homeDirectory: URL(fileURLWithPath: "/Users/example", isDirectory: true),
            reader: reader).isEmpty)
    }
}
