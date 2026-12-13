func toolArgumentsEqual(_ previous: [String: Any], _ current: [String: Any]) -> Bool {
    guard previous.count == current.count else { return false }
    for (key, value) in previous {
        guard let updated = current[key], toolValuesEqual(value, updated) else { return false }
    }
    return true
}

func toolArgumentChanges(
    from previous: [String: Any]?,
    to current: [String: Any],
    render: (Any) -> String
) -> String? {
    guard let previous else { return nil }
    var changes: [String] = []
    for (key, value) in current {
        if let original = previous[key] {
            if toolValuesEqual(original, value) {
                continue
            }
            changes.append("\(key): \(render(value))")
        } else {
            changes.append("+\(key)")
        }
        if changes.count == 3 {
            break
        }
    }
    return changes.isEmpty ? nil : changes.joined(separator: ", ")
}

private func toolValuesEqual(_ lhs: Any, _ rhs: Any) -> Bool {
    switch (lhs, rhs) {
    case let (left as String, right as String): left == right
    case let (left as Int, right as Int): left == right
    case let (left as Double, right as Double): left == right
    case let (left as Bool, right as Bool): left == right
    default: false
    }
}
