import CoreGraphics
import Foundation

public enum CoordinatePair {
    public enum ParseError: Error {
        case invalidFormat
        case invalidNumber
        case nonFinite
    }

    public static func parse(_ raw: String) -> CGPoint? {
        try? self.parseResult(raw).get()
    }

    public static func parseResult(_ raw: String) -> Result<CGPoint, ParseError> {
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return .failure(.invalidFormat)
        }
        guard let x = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let y = Double(parts[1].trimmingCharacters(in: .whitespaces))
        else {
            return .failure(.invalidNumber)
        }
        guard x.isFinite, y.isFinite else {
            return .failure(.nonFinite)
        }
        return .success(CGPoint(x: x, y: y))
    }
}
