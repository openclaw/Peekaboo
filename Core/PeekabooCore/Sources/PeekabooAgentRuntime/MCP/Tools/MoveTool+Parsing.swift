import CoreGraphics
import Foundation
import PeekabooFoundation
import TachikomaMCP

extension MoveTool {
    func parseCoordinates(_ coordString: String, parameterName: String) throws -> CGPoint {
        switch CoordinatePair.parseResult(coordString) {
        case let .success(point) where (-20000...20000).contains(point.x) && (-20000...20000).contains(point.y):
            return point
        case .success, .failure(.nonFinite):
            throw CoordinateParseError(
                message: "Invalid \(parameterName). Both x and y must be between -20000 and 20000")
        case .failure(.invalidFormat):
            throw CoordinateParseError(
                message: "Invalid \(parameterName) format. Use 'x,y' (e.g., '100,200') or 'center'")
        case .failure(.invalidNumber):
            throw CoordinateParseError(message: "Invalid \(parameterName). Both x and y must be valid numbers")
        }
    }

    func parseRequest(arguments: ToolArguments) throws -> MoveRequest {
        guard arguments.getBool("foreground") == true else {
            throw MoveToolValidationError(
                "move changes the shared physical cursor and requires foreground=true.")
        }
        let target = try self.parseTarget(from: arguments)
        let snapshotId = arguments.getString("snapshot")
        let profileName = (arguments.getString("profile") ?? "linear").lowercased()
        guard let profile = MovementProfileOption(rawValue: profileName) else {
            throw MoveToolValidationError("Invalid profile '\(profileName)'. Use 'linear' or 'human'.")
        }
        let smooth = profile == .human ? true : (arguments.getBool("smooth") ?? false)

        let durationOverride = try arguments.validatedInt("duration")
        let stepsOverride = try arguments.validatedInt("steps")

        if smooth {
            let durationToValidate = durationOverride ?? 500
            let stepsToValidate = stepsOverride ?? 10
            try self.validateSmoothParameters(duration: durationToValidate, steps: stepsToValidate)
        }

        return MoveRequest(
            target: target,
            snapshotId: snapshotId,
            smooth: smooth,
            durationOverride: durationOverride,
            stepsOverride: stepsOverride,
            profile: profile)
    }

    func parseTarget(from arguments: ToolArguments) throws -> MoveTarget {
        if arguments.getBool("center") ?? false {
            return .center
        }

        if let elementId = arguments.getString("id") {
            return .element(elementId)
        }

        if let coordinate = arguments.getString("to") ?? arguments.getString("coordinates") {
            return coordinate.lowercased() == "center" ? .center : .coordinates(coordinate)
        }

        throw MoveToolValidationError("Must specify either 'to', 'coordinates', 'id', or 'center'")
    }

    func validateSmoothParameters(duration: Int, steps: Int) throws {
        guard duration > 0 else {
            throw MoveToolValidationError("Duration must be greater than 0")
        }
        guard duration <= 30000 else {
            throw MoveToolValidationError("Duration must be 30 seconds or less to prevent excessive delays")
        }
        guard steps > 0 else {
            throw MoveToolValidationError("Steps must be greater than 0")
        }
        guard steps <= 100 else {
            throw MoveToolValidationError("Steps must be 100 or less to prevent excessive processing")
        }
    }
}
