import Foundation

/// A loosely typed JSON value. The wmux protocol is additive: every model is decoded from this
/// representation with lenient accessors, so unknown keys, odd types and unknown enum strings
/// never fail decoding.
public enum JSONValue: Hashable, Sendable, Codable, CustomStringConvertible {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let d = try? c.decode(Double.self) { self = .number(d); return }
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let a = try? c.decode([JSONValue].self) { self = .array(a); return }
        if let o = try? c.decode([String: JSONValue].self) { self = .object(o); return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "not a JSON value")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let d):
            if d.rounded() == d, abs(d) < 9.0e15 { try c.encode(Int64(d)) } else { try c.encode(d) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    /// Parse any JSON text; nil when it is not valid JSON.
    public static func parse(_ data: Data) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    public static func parse(_ text: String) -> JSONValue? { parse(Data(text.utf8)) }

    public var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    public var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var doubleValue: Double? { if case .number(let d) = self { return d }; return nil }

    /// Integer value of a number, or of a string holding an integer (lenient like the Kotlin client).
    public var int64Value: Int64? {
        switch self {
        case .number(let d): return d.isFinite ? Int64(exactly: d.rounded(.towardZero)) : nil
        case .string(let s): return Int64(s) ?? Double(s).flatMap { $0.isFinite ? Int64(exactly: $0.rounded(.towardZero)) : nil }
        default: return nil
        }
    }

    public var intValue: Int? { int64Value.flatMap { Int(exactly: $0) } }

    public subscript(key: String) -> JSONValue? { objectValue?[key] }

    /// Compact JSON text.
    public var jsonString: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }

    public var description: String { jsonString }
}

/// Lenient accessors over a JSON object (mirror of the Kotlin `str/long/int/bool` helpers).
public typealias JSONObject = [String: JSONValue]

extension Dictionary where Key == String, Value == JSONValue {
    /// A string value only (numbers and booleans are not strings).
    public func str(_ k: String) -> String? { self[k]?.stringValue }
    /// A string, or a number/bool rendered as text (for fields the daemon types loosely).
    public func text(_ k: String) -> String? {
        switch self[k] {
        case .string(let s)?: return s
        case .number(let d)?: return d.rounded() == d && abs(d) < 9.0e15 ? String(Int64(d)) : String(d)
        case .bool(let b)?: return String(b)
        default: return nil
        }
    }
    public func long(_ k: String) -> Int64? { self[k]?.int64Value }
    public func int(_ k: String) -> Int? { self[k]?.intValue }
    public func bool(_ k: String) -> Bool? { self[k]?.boolValue }
    public func obj(_ k: String) -> JSONObject? { self[k]?.objectValue }
    public func arr(_ k: String) -> [JSONValue]? { self[k]?.arrayValue }
    public func strings(_ k: String) -> [String]? { arr(k)?.compactMap { $0.stringValue } }
    /// Objects of an array decoded with `make`; malformed entries are skipped.
    public func list<T>(_ k: String, _ make: (JSONObject) -> T?) -> [T]? { arr(k)?.compactMap { $0.objectValue.flatMap(make) } }
}

/// Models built from a JSON object. `Decodable` conformance goes through [JSONValue].
public protocol JSONObjectDecodable: Decodable {
    init?(json: JSONObject)
}

extension JSONObjectDecodable {
    public init(from decoder: Decoder) throws {
        let v = try JSONValue(from: decoder)
        guard let o = v.objectValue, let me = Self(json: o) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "expected \(Self.self) object"))
        }
        self = me
    }

    /// Decode from raw JSON bytes; nil when not an object or required keys are missing.
    public static func decode(_ data: Data) -> Self? {
        JSONValue.parse(data)?.objectValue.flatMap { Self(json: $0) }
    }

    public static func decode(_ text: String) -> Self? { decode(Data(text.utf8)) }
}
