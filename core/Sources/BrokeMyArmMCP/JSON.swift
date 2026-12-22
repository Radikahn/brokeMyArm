import Foundation

/// Any JSON value. Literals work, so a tool's answer reads like the JSON it becomes.
public enum JSON: Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    /// An object without the fields that are nil.
    public static func fields(_ fields: KeyValuePairs<String, JSON?>) -> JSON {
        .object(Dictionary(fields.compactMap { key, value in value.map { (key, $0) } }) { $1 })
    }

    public static func strings(_ strings: some Sequence<String>) -> JSON { .array(strings.map(JSON.string)) }
    /// In the Mac's time zone, because models repeat it to the person as it is.
    public static func date(_ date: Date) -> JSON { .string(date.formatted(Date.ISO8601FormatStyle(timeZone: .current))) }

    public subscript(key: String) -> JSON? { if case .object(let fields) = self { fields[key] } else { nil } }
    public var text: String? { if case .string(let text) = self { text } else { nil } }
    public var number: Int? {
        switch self {
        case .int(let number): number
        case .double(let number): Int(exactly: number)
        default: nil
        }
    }
    public var flag: Bool? { if case .bool(let flag) = self { flag } else { nil } }
    public var items: [JSON]? { if case .array(let items) = self { items } else { nil } }
    public var members: [String: JSON]? { if case .object(let members) = self { members } else { nil } }

    public init(parsing data: Data) throws { self = try JSONDecoder().decode(JSON.self, from: data) }

    /// On one line, with the keys in a fixed order.
    public var data: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Only a number that isn't finite could fail, and no tool has one.
        return (try? encoder.encode(self)) ?? Data("null".utf8)
    }
    public var line: String { String(decoding: data, as: UTF8.self) }
}

extension JSON: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int.self) { self = .int(value) }
        else if let value = try? container.decode(Double.self) { self = .double(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSON].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

extension JSON: ExpressibleByStringInterpolation, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(arrayLiteral elements: JSON...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements) { $1 }) }
}
