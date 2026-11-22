import Foundation

/// A flat compatibility key bound to a typed domain member. Decoding overlays
/// present values on the domain's own defaults; encoding never changes nesting
/// or silently starts requiring fields added in a later app version.
struct ConfigField<Root: Sendable>: Sendable {
    struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ value: String) { stringValue = value }
        init?(stringValue: String) { self.init(stringValue) }
        init?(intValue: Int) { return nil }
    }

    let name: String
    private let read: @Sendable (inout Root, KeyedDecodingContainer<Key>, Key) throws -> Void
    private let write: @Sendable (Root, inout KeyedEncodingContainer<Key>, Key) throws -> Void

    init<Value: Codable & Sendable>(_ name: String, _ path: WritableKeyPath<Root, Value> & Sendable) {
        self.name = name
        read = { value, container, key in
            if let decoded = try container.decodeIfPresent(Value.self, forKey: key) {
                value[keyPath: path] = decoded
            }
        }
        write = { value, container, key in try container.encode(value[keyPath: path], forKey: key) }
    }

    static func decode(_ fields: [Self], into value: inout Root, from decoder: Decoder,
                       renaming: [String: String] = [:]) throws {
        let container = try decoder.container(keyedBy: Key.self)
        for field in fields {
            try field.read(&value, container, Key(renaming[field.name] ?? field.name))
        }
    }

    static func encode(_ fields: [Self], value: Root, to encoder: Encoder,
                       renaming: [String: String] = [:]) throws {
        var container = encoder.container(keyedBy: Key.self)
        for field in fields {
            try field.write(value, &container, Key(renaming[field.name] ?? field.name))
        }
    }
}
