enum ObservationDisplayText {
    static func clipped(_ value: String, maxCharacters: Int = 240, maxBytes: Int = 1024) -> String {
        if value.utf8.count <= min(maxCharacters, maxBytes) {
            return value
        }
        let prefix = value.prefix(maxCharacters)
        if prefix.utf8.count <= maxBytes {
            return prefix.endIndex == value.endIndex ? value : String(prefix) + "..."
        }

        var end = value.startIndex
        while end < prefix.endIndex {
            let next = value.index(after: end)
            guard value[..<next].utf8.count <= maxBytes else { break }
            end = next
        }
        return String(value[..<end]) + "..."
    }
}
