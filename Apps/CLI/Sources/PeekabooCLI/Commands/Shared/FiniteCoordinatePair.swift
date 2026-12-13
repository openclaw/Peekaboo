import CoreGraphics
import Foundation

enum FiniteCoordinatePair {
    static func parse(_ coords: String) -> CGPoint? {
        let parts = coords.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2,
              let x = Double(parts[0]),
              let y = Double(parts[1]),
              x.isFinite,
              y.isFinite
        else {
            return nil
        }
        return CGPoint(x: x, y: y)
    }
}
