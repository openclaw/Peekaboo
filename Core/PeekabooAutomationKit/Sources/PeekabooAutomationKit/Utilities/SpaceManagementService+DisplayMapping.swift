import AppKit
import Foundation
import PeekabooFoundation

struct SpaceDisplayMapping {
    struct Route: Equatable {
        let displayID: CGDirectDisplayID
        let identifier: String
    }

    let activeSpace: CGSSpaceID
    private var order: [CGSSpaceID] = []
    private var destinations: [CGSSpaceID: (route: Route, info: SpaceInfo)] = [:]

    var spacesByDisplay: [CGDirectDisplayID: [SpaceInfo]] {
        var groups: [CGDirectDisplayID: [SpaceInfo]] = [:]
        for id in self.order {
            guard let destination = self.destinations[id] else { continue }
            groups[destination.route.displayID, default: []].append(destination.info)
        }
        return groups
    }

    init(
        managedSpaces: NSArray,
        activeSpace: CGSSpaceID,
        mainDisplay: CGDirectDisplayID,
        displays: [(id: CGDirectDisplayID, uuid: String?)])
    {
        self.activeSpace = activeSpace
        var displayIDs: [String: Set<CGDirectDisplayID>] = [:]
        for display in displays where display.id != 0 {
            if let uuid = display.uuid {
                displayIDs[uuid.uppercased(), default: []].insert(display.id)
            }
            if display.id == mainDisplay {
                displayIDs[kCGSPackagesMainDisplayIdentifier as String] = [display.id]
            }
        }

        var seen: Set<CGSSpaceID> = []
        for case let display as [String: Any] in managedSpaces {
            guard let spaces = display["Spaces"] as? [Any] else { continue }
            let identifier = display["Display Identifier"] as? String
            let route = identifier.flatMap { identifier -> Route? in
                let matches = displayIDs[identifier] ?? displayIDs[identifier.uppercased()]
                guard let matches, matches.count == 1, let id = matches.first else { return nil }
                return Route(displayID: id, identifier: identifier)
            }
            let current = display["Current Space"].flatMap(SpaceManagementService.spaceID(from:)) ?? activeSpace
            for case let fields as [String: Any] in spaces {
                guard let id = SpaceManagementService.spaceID(from: fields), id != 0 else { continue }
                guard seen.insert(id).inserted else {
                    self.destinations[id] = nil
                    continue
                }
                guard let route else { continue }
                self.order.append(id)
                self.destinations[id] = (route, SpaceInfo(
                    id: id,
                    type: Self.spaceType(fields["type"] as? Int ?? kCGSSpaceUser),
                    isActive: id == current,
                    displayID: route.displayID,
                    name: fields["name"] as? String ?? fields["Name"] as? String,
                    ownerPIDs: fields["ownerPIDs"] as? [Int] ?? fields["Owners"] as? [Int] ?? []))
            }
        }
    }

    func route(for id: CGSSpaceID, receipt: DesktopActionTargetReceipt? = nil) throws -> Route {
        guard let route = self.destinations[id]?.route else {
            throw DesktopActionFailure.preDispatchRefusal(
                reason: .targetUnavailable,
                message: "Could not identify a unique active display for the destination Space.",
                hint: "Refresh the Space inventory before retrying.")
                .attributed(to: receipt)
        }
        return route
    }

    func isActive(_ id: CGSSpaceID) -> Bool {
        self.destinations[id]?.info.isActive ?? (id == self.activeSpace)
    }

    func spaces(
        for ids: [CGSSpaceID],
        metadata: (CGSSpaceID) -> (type: Int, name: String?, ownerPIDs: [Int])) -> [SpaceInfo]
    {
        ids.map { id in
            let details = metadata(id)
            return SpaceInfo(
                id: id,
                type: Self.spaceType(details.type),
                isActive: self.isActive(id),
                displayID: self.destinations[id]?.route.displayID,
                name: details.name,
                ownerPIDs: details.ownerPIDs)
        }
    }

    private static func spaceType(_ rawValue: Int) -> SpaceInfo.SpaceType {
        switch rawValue {
        case kCGSSpaceUser: .user
        case kCGSSpaceFullscreen: .fullscreen
        case kCGSSpaceSystem: .system
        case kCGSSpaceTiled: .tiled
        default: .unknown
        }
    }
}

extension SpaceManagementService {
    func displayMapping(connection: CGSConnectionID) -> SpaceDisplayMapping {
        let activeSpace = connection == 0 ? 0 : CGSGetActiveSpace(connection)
        guard connection != 0, let records = CGSCopyManagedDisplaySpaces(connection) else {
            return SpaceDisplayMapping(managedSpaces: [], activeSpace: activeSpace, mainDisplay: 0, displays: [])
        }
        let displays = NSScreen.screens.map(\.displayID).filter { $0 != 0 }.map { id in
            let uuid = CGDisplayCreateUUIDFromDisplayID(id).map {
                CFUUIDCreateString(nil, $0.takeRetainedValue()) as String
            }
            return (id: id, uuid: uuid)
        }
        return SpaceDisplayMapping(
            managedSpaces: records as NSArray,
            activeSpace: activeSpace,
            mainDisplay: CGMainDisplayID(),
            displays: displays)
    }
}
