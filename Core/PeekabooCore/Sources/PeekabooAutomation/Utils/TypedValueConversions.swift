import Foundation

@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, visionOS 1.0, *)
extension TypedValue {
    public func matches(_ type: (some Any).Type) -> Bool {
        switch self {
        case .bool where type == Bool.self:
            true
        case .int where type == Int.self:
            true
        case .double where type == Double.self || type == Float.self:
            true
        case .string where type == String.self:
            true
        case .array where type == [TypedValue].self || type == [Any].self:
            true
        case .object where type == [String: TypedValue].self || type == [String: Any].self:
            true
        case .null where type == NSNull.self || type == Void.self:
            true
        default:
            false
        }
    }

    public func cast<T>(to type: T.Type) -> T? {
        switch self {
        case let .bool(v) where type == Bool.self:
            v as? T
        case let .int(v) where type == Int.self:
            v as? T
        case let .double(v) where type == Double.self:
            v as? T
        case let .string(v) where type == String.self:
            v as? T
        case let .array(v) where type == [TypedValue].self:
            v as? T
        case let .object(v) where type == [String: TypedValue].self:
            v as? T
        default:
            nil
        }
    }
}
