import CoreGraphics
import Foundation
import PeekabooCore
import PeekabooFoundation

@MainActor
extension SeeCommand {
    func menuBarRect() throws -> CGRect {
        let screens = self.services.screens.listScreens()
        guard let mainScreen = screens.first(where: \.isPrimary) ?? screens.first else {
            throw PeekabooError.captureFailed("No main screen found")
        }

        return GlobalScreenCoordinateGeometry.globalDisplayRect(
            fromAppKit: ObservationTargetResolver.menuBarBounds(for: mainScreen),
            primaryScreenFrame: mainScreen.frame
        )
    }
}
