import Foundation
import PeekabooAutomation
import PeekabooFoundation

extension DragTool {
    func resolveLocation(
        target: DragLocationInput,
        snapshotId: String?,
        parameterName: String,
        background: Bool = false) async throws -> DragPointDescription
    {
        switch target {
        case let .coordinates(raw):
            let point = try self.parseCoordinates(raw, parameterName: parameterName, background: background)
            return DragPointDescription(point: point, description: "(\(point.x), \(point.y))")
        case let .element(query):
            guard let snapshot = await self.getSnapshot(id: snapshotId) else {
                throw CoordinateParseError(
                    message: "No active snapshot. Run 'see' or 'inspect_ui' first to capture UI state.")
            }
            let screenshotMetadata = await snapshot.screenshotMetadata
            let windowID = screenshotMetadata?.windowInfo?.windowID
            if let element = await snapshot.getElement(byId: query) {
                guard !element.isOCRSemanticEvidence else {
                    throw CoordinateParseError(message: OCRSemanticEvidencePolicy.interactionRefusalMessage)
                }
                return DragPointDescription(
                    point: element.dragCenterPoint,
                    description: "element \(query) (\(element.dragHumanDescription))",
                    targetApp: snapshot.applicationName,
                    windowTitle: snapshot.windowTitle,
                    windowID: windowID,
                    elementRole: element.summaryRole,
                    elementLabel: element.summaryLabel)
            }

            let elements = await snapshot.uiElements
            let matches = elements.filter { element in
                let searchText = query.lowercased()
                return element.title?.lowercased().contains(searchText) ?? false ||
                    element.label?.lowercased().contains(searchText) ?? false ||
                    element.value?.lowercased().contains(searchText) ?? false
            }

            guard !matches.isEmpty else {
                throw CoordinateParseError(message: "No elements found matching '\(query)' for \(parameterName)")
            }

            guard let element = SnapshotElementQuerySelector.preferred(in: matches) else {
                throw CoordinateParseError(message: OCRSemanticEvidencePolicy.interactionRefusalMessage)
            }
            return DragPointDescription(
                point: element.dragCenterPoint,
                description: element.dragHumanDescription,
                targetApp: snapshot.applicationName,
                windowTitle: snapshot.windowTitle,
                windowID: windowID,
                elementRole: element.summaryRole,
                elementLabel: element.summaryLabel)
        }
    }

    func parseCoordinates(_ coordString: String, parameterName: String, background: Bool = false) throws -> CGPoint {
        switch CoordinatePair.parseResult(coordString) {
        case let .success(point):
            guard background || ((-20000...20000).contains(point.x) && (-20000...20000).contains(point.y)) else {
                throw CoordinateParseError(
                    message: "Invalid \(parameterName) coordinates. Both x and y must be between -20000 and 20000")
            }
            return point
        case .failure(.invalidFormat):
            throw CoordinateParseError(
                message: "Invalid \(parameterName) coordinates format. Use 'x,y' (e.g., '100,200')")
        case .failure(.invalidNumber), .failure(.nonFinite):
            throw CoordinateParseError(
                message: "Invalid \(parameterName) coordinates. Both x and y must be valid numbers")
        }
    }

    func getSnapshot(id: String?) async -> UISnapshot? {
        await self.context.uiSnapshots.getSnapshot(id: id)
    }
}
