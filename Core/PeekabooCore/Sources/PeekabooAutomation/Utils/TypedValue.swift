import Foundation

@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, visionOS 1.0, *)
public enum TypedValue: Codable, Sendable, Equatable, Hashable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([TypedValue])
    case object([String: TypedValue])

    public enum ValueType: String, Codable, Sendable {
        case null
        case boolean
        case integer
        case number
        case string
        case array
        case object
    }

    public var valueType: ValueType {
        switch self {
        case .null: .null
        case .bool: .boolean
        case .int: .integer
        case .double: .number
        case .string: .string
        case .array: .array
        case .object: .object
        }
    }

    public var boolValue: Bool? {
        if case let .bool(value) = self {
            return value
        }
        return nil
    }

    public var intValue: Int? {
        if case let .int(value) = self {
            return value
        }
        return nil
    }

    /// Returns the value as a Double, converting from Int if needed
    public var doubleValue: Double? {
        switch self {
        case let .double(value): value
        case let .int(value): Double(value)
        default: nil
        }
    }

    public var stringValue: String? {
        if case let .string(value) = self {
            return value
        }
        return nil
    }

    public var arrayValue: [TypedValue]? {
        if case let .array(value) = self {
            return value
        }
        return nil
    }

    public var objectValue: [String: TypedValue]? {
        if case let .object(value) = self {
            return value
        }
        return nil
    }

    public var isNull: Bool {
        if case .null = self {
            return true
        }
        return false
    }

    /// Convert to a JSON-compatible Any type
    public func toJSON() -> Any {
        switch self {
        case .null:
            NSNull()
        case let .bool(value):
            value
        case let .int(value):
            value
        case let .double(value):
            value
        case let .string(value):
            value
        case let .array(values):
            values.map { $0.toJSON() }
        case let .object(dict):
            dict.mapValues { $0.toJSON() }
        }
    }

    /// Create from a JSON-compatible Any type
    public static func fromJSON(_ json: Any) throws -> TypedValue {
        switch json {
        case is NSNull:
            return .null
        case let bool as Bool:
            return .bool(bool)
        case let int as Int:
            return .int(int)
        case let double as Double:
            return Self.number(double)
        case let string as String:
            return .string(string)
        case let array as [Any]:
            let values = try array.map { try TypedValue.fromJSON($0) }
            return .array(values)
        case let dict as [String: Any]:
            let values = try dict.mapValues { try TypedValue.fromJSON($0) }
            return .object(values)
        default:
            throw TypedValueError.unsupportedType(type: String(describing: type(of: json)))
        }
    }

    private static func number(_ double: Double) -> Self {
        Int(exactly: double).map(int) ?? .double(double)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()

        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int.self) {
            self = .int(int)
        } else if let double = try? container.decode(Double.self) {
            self = Self.number(double)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([TypedValue].self) {
            self = .array(array)
        } else if let dict = try? container.decode([String: TypedValue].self) {
            self = .object(dict)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unable to decode TypedValue from container")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()

        switch self {
        case .null:
            try container.encodeNil()
        case let .bool(value):
            try container.encode(value)
        case let .int(value):
            try container.encode(value)
        case let .double(value):
            try container.encode(value)
        case let .string(value):
            try container.encode(value)
        case let .array(values):
            try container.encode(values)
        case let .object(dict):
            try container.encode(dict)
        }
    }
}

public enum TypedValueError: LocalizedError {
    case unsupportedType(type: String)
    case conversionFailed(from: String, to: String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedType(type):
            "Unsupported type for TypedValue: \(type)"
        case let .conversionFailed(from, to):
            "Failed to convert from \(from) to \(to)"
        }
    }
}

extension TypedValue {
    /// Create from a dictionary with string keys
    public static func fromDictionary(_ dict: [String: Any]) throws -> TypedValue {
        try self.fromJSON(dict)
    }

    /// Convert to dictionary if this is an object type
    public func toDictionary() throws -> [String: Any] {
        guard case let .object(dict) = self else {
            throw TypedValueError.conversionFailed(from: "\(self.valueType)", to: "dictionary")
        }
        return dict.mapValues { $0.toJSON() }
    }
}

extension TypedValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) {
        self = .null
    }
}

extension TypedValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) {
        self = .bool(value)
    }
}

extension TypedValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) {
        self = .int(value)
    }
}

extension TypedValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) {
        self = .double(value)
    }
}

extension TypedValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self = .string(value)
    }
}

extension TypedValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: TypedValue...) {
        self = .array(elements)
    }
}

extension TypedValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, TypedValue)...) {
        self = .object(Dictionary(uniqueKeysWithValues: elements))
    }
}
