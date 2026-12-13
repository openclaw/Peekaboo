import Foundation

// MARK: - JSON Formatting Helpers

public func formatJSON(_ jsonString: String, indent: String = "   ") -> String? {
    guard let data = jsonString.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data),
          let prettyData = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]),
          let prettyString = String(data: prettyData, encoding: .utf8) else {
        return nil
    }

    return prettyString
        .split(separator: "\n")
        .map { indent + $0 }
        .joined(separator: "\n")
}

public func parseArguments(_ arguments: String) -> [String: Any] {
    parseResult(arguments) ?? [:]
}

public func parseResult(_ rawResult: String) -> [String: Any]? {
    guard let data = rawResult.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return nil
    }
    return json
}
