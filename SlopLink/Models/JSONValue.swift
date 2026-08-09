import Foundation

/// A lossless JSON value used at the host boundary. Keeping the wire format
/// untyped here lets SlopLink tolerate newer host events while typed models
/// remain the app-facing API.
enum JSONValue: Codable, Sendable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    subscript(key: String) -> JSONValue? {
        guard case .object(let object) = self else { return nil }
        return object[key]
    }

    var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    var intValue: Int? {
        guard case .number(let value) = self else { return nil }
        return Int(exactly: value)
    }
}

extension JSONValue {
    static func encode<T: Encodable & Sendable>(_ value: T) throws -> JSONValue {
        let data = try CodexJSON.encoder.encode(value)
        return try CodexJSON.decoder.decode(JSONValue.self, from: data)
    }

    func decode<T: Decodable & Sendable>(_ type: T.Type) throws -> T {
        let data = try CodexJSON.encoder.encode(self)
        return try CodexJSON.decoder.decode(type, from: data)
    }
}

enum CodexJSON {
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // `convertFromSnakeCase` maps `request_id` to `requestId`, which does
        // not match idiomatic Swift initialisms such as `requestID`. This is
        // the same conversion with the protocol's common initialisms restored.
        decoder.keyDecodingStrategy = .custom { codingPath in
            let source = codingPath.last?.stringValue ?? ""
            let components = source.split(separator: "_", omittingEmptySubsequences: false)
            guard components.count > 1 else { return CodexCodingKey(source) }
            var converted = String(components[0])
            for component in components.dropFirst() {
                converted += component.prefix(1).uppercased() + component.dropFirst()
            }
            if converted.hasSuffix("Ids") {
                converted.replaceSubrange(converted.index(converted.endIndex, offsetBy: -3)..., with: "IDs")
            } else if converted.hasSuffix("Id") {
                converted.replaceSubrange(converted.index(converted.endIndex, offsetBy: -2)..., with: "ID")
            } else if converted.hasSuffix("Url") {
                converted.replaceSubrange(converted.index(converted.endIndex, offsetBy: -3)..., with: "URL")
            } else if converted.hasSuffix("Ms") {
                converted.replaceSubrange(converted.index(converted.endIndex, offsetBy: -2)..., with: "MS")
            }
            return CodexCodingKey(converted)
        }
        return decoder
    }
}

private struct CodexCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init(_ string: String) {
        stringValue = string
        intValue = nil
    }

    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}
