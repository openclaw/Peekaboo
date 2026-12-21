import Foundation
import PeekabooFoundation
import Testing
@testable import PeekabooAutomationKit

enum SpaceDisplayFixture {
    static let primary = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
    static let secondary = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"

    static func mapping(secondaryIdentifier: String = secondary, current: Int = 21) -> SpaceDisplayMapping {
        SpaceDisplayMapping(
            managedSpaces: [
                self.display(secondaryIdentifier, current: current, spaces: [21, 22]),
                self.display(self.primary, current: 11, spaces: [11, 12]),
            ],
            activeSpace: 11,
            mainDisplay: 101,
            displays: [(101, self.primary), (202, self.secondary)])
    }

    static func display(_ identifier: String, current: Int, spaces: [Int]) -> [String: Any] {
        [
            "Display Identifier": identifier,
            "Current Space": ["ManagedSpaceID": current],
            "Spaces": spaces.map { ["ManagedSpaceID": NSNumber(value: $0)] },
        ]
    }
}

struct SpaceDisplayMappingTests {
    @Test
    func `managed displays keep separate inventories and current Spaces`() {
        let grouped = SpaceDisplayFixture.mapping(current: 22).spacesByDisplay
        #expect(grouped.count == 2)
        #expect(grouped[101]?.map(\.id) == [11, 12])
        #expect(grouped[202]?.map(\.id) == [21, 22])
        #expect(grouped[101]?.filter(\.isActive).map(\.id) == [11])
        #expect(grouped[202]?.filter(\.isActive).map(\.id) == [22])
    }

    @Test
    func `flat records keep numbering duplicates and metadata while joining by ID`() throws {
        let identifier = SpaceDisplayFixture.secondary.lowercased()
        let mapping = SpaceDisplayFixture.mapping(secondaryIdentifier: identifier, current: 22)
        let ids: [CGSSpaceID] = [12, 22, 11, 99, 21, 22]
        let spaces = mapping.spaces(for: ids) { (kCGSSpaceTiled, "Desktop \($0)", [42]) }
        #expect(spaces.map(\.id) == ids)
        #expect(spaces.map(\.displayID) == [101, 202, 101, nil, 202, 202])
        #expect(spaces.filter(\.isActive).map(\.id) == [22, 11, 22])
        #expect(spaces[1].name == "Desktop 22")
        #expect(spaces[1].type == .tiled)
        #expect(spaces[1].ownerPIDs == [42])
        #expect(try mapping.route(for: 22).identifier == identifier)
    }

    @Test
    func `main sentinel uses the main ID while unknown displays stay unassigned`() throws {
        let mapping = SpaceDisplayMapping(
            managedSpaces: [
                ["Display Identifier": "Main", "Spaces": [["id64": 11]]],
                SpaceDisplayFixture.display("unknown", current: 33, spaces: [33]),
            ],
            activeSpace: 11,
            mainDisplay: 101,
            displays: [(202, SpaceDisplayFixture.secondary), (101, nil)])
        #expect(mapping.spacesByDisplay.count == 1)
        #expect(mapping.spacesByDisplay[101]?.first?.isActive == true)
        #expect(try mapping.route(for: 11) == .init(displayID: 101, identifier: "Main"))
        let spaces = mapping.spaces(for: [33, 11]) { _ in (0, nil, []) }
        #expect(spaces.map(\.displayID) == [nil, 101])
        #expect(spaces.filter(\.isActive).map(\.id) == [33, 11])
        #expect(throws: DesktopActionFailure.self) { try mapping.route(for: 33) }
    }

    @Test
    func `conflicting ownership and duplicate display UUIDs cannot route a switch`() {
        let mapping = SpaceDisplayMapping(
            managedSpaces: [
                SpaceDisplayFixture.display("Main", current: 11, spaces: [11, 22]),
                SpaceDisplayFixture.display(SpaceDisplayFixture.secondary, current: 22, spaces: [22, 23]),
            ],
            activeSpace: 11,
            mainDisplay: 101,
            displays: [(101, nil), (202, SpaceDisplayFixture.secondary), (303, SpaceDisplayFixture.secondary)])
        #expect(mapping.spacesByDisplay[101]?.map(\.id) == [11])
        #expect(throws: DesktopActionFailure.self) { try mapping.route(for: 22) }
        #expect(throws: DesktopActionFailure.self) { try mapping.route(for: 23) }
    }
}
