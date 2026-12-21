import Foundation
import PeekabooFoundation

extension BackgroundInputDriver {
    struct FocusedTextSelection {
        let text: String
        private let range: Range<String.Index>

        init(in text: String, selection: CFRange?) throws {
            self.text = text
            guard let selection else {
                self.range = text.endIndex..<text.endIndex
                return
            }
            guard let range = Self.scalarRange(selection, in: text) else {
                throw Self.incoherentSelection
            }
            self.range = range
        }

        static var incoherentSelection: DesktopActionFailure {
            .preDispatchRefusal(
                reason: .targetUnavailable,
                message: "The focused selection does not match the text's UTF-16 boundaries. Observe it again.")
        }

        static func scalarRange(_ selection: CFRange, in text: String) -> Range<String.Index>? {
            let units = text.utf16
            guard let range = TextSelectionRange(location: selection.location, length: selection.length),
                  range.location + range.length <= units.count
            else { return nil }

            let start = units.index(units.startIndex, offsetBy: range.location)
            let end = units.index(start, offsetBy: range.length)
            guard let lower = start.samePosition(in: text.unicodeScalars),
                  let upper = end.samePosition(in: text.unicodeScalars)
            else { return nil }
            return lower..<upper
        }

        func replacing(with replacement: String) -> (text: String, cursorLocation: Int) {
            self.replacing(self.range, with: replacement)
        }

        func deleting(forward: Bool) throws -> (text: String, cursorLocation: Int)? {
            let deletion = if forward {
                try self.range.lowerBound..<self.destination(forward: true)
            } else {
                try self.destination(forward: false)..<self.range.upperBound
            }
            guard !deletion.isEmpty else { return nil }
            return self.replacing(deletion, with: "")
        }

        func cursorLocation(forward: Bool) throws -> Int {
            try self.destination(forward: forward).utf16Offset(in: self.text)
        }

        private func destination(forward: Bool) throws -> String.Index {
            guard self.range.isEmpty else { return forward ? self.range.upperBound : self.range.lowerBound }
            guard let cursor = self.range.lowerBound.samePosition(in: self.text) else {
                throw DesktopActionFailure.preDispatchRefusal(
                    reason: .targetUnavailable,
                    message: "The focused caret is inside a composed character. Observe it again.")
            }
            if forward {
                return cursor == self.text.endIndex ? cursor : self.text.index(after: cursor)
            }
            return cursor == self.text.startIndex ? cursor : self.text.index(before: cursor)
        }

        private func replacing(
            _ range: Range<String.Index>,
            with replacement: String) -> (text: String, cursorLocation: Int)
        {
            var updated = self.text
            updated.unicodeScalars.replaceSubrange(range, with: replacement.unicodeScalars)
            return (updated, range.lowerBound.utf16Offset(in: self.text) + replacement.utf16.count)
        }
    }
}
