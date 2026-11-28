// $&* swiftc -o converter converter.swift
// $&* ./converter encode input.json output.nbf
// $&* ./converter decode input.nbf output.json

import Foundation

// MARK: - NBF Types and Errors

enum NBFType: UInt8 {
    case null = 0
    case bool = 1
    case int64 = 2
    case string = 3
    case array = 4
    case object = 5
    case stringReference = 6
    case float64 = 7
}

enum NBFError: Error {
    case invalidMagic
    case invalidType
    case unexpectedEndOfData
    case invalidUTF8
    case invalidStringReference
    case trailingData
    case encodingNotSupported
    case invalidArguments
}

// MARK: - NBF Encoder

private func appendUInt32(_ value: UInt32, to data: inout Data) {
    var bigEndian = value.bigEndian
    withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
}

final class NBFStringTable {
    private(set) var values: [Data] = []
    private var indices: [Data: UInt32] = [:]

    func intern(_ value: String) throws -> UInt32 {
        let bytes = Data(value.utf8)
        if let index = indices[bytes] { return index }
        guard let index = UInt32(exactly: values.count), index < UInt32.max,
              UInt32(exactly: bytes.count) != nil else {
            throw NBFError.encodingNotSupported
        }
        indices[bytes] = index
        values.append(bytes)
        return index
    }
}

class NBFEncoder {
    func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = _NBFEncoder()
        try value.encode(to: encoder)
        var data = Data("NBF2".utf8)
        appendUInt32(UInt32(encoder.strings.values.count), to: &data)
        for bytes in encoder.strings.values {
            appendUInt32(UInt32(bytes.count), to: &data)
            data.append(bytes)
        }
        data.append(encoder.data)
        return data
    }
}

class _NBFEncoder: Encoder {
    var codingPath: [CodingKey] = []
    var userInfo: [CodingUserInfoKey: Any] = [:]
    var data = Data()
    let strings: NBFStringTable

    init(strings: NBFStringTable = NBFStringTable()) {
        self.strings = strings
    }

    func container<Key>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> where Key: CodingKey {
        let container = NBFKeyedEncodingContainer<Key>(encoder: self)
        return KeyedEncodingContainer(container)
    }

    func unkeyedContainer() -> UnkeyedEncodingContainer {
        return NBFUnkeyedEncodingContainer(encoder: self)
    }

    func singleValueContainer() -> SingleValueEncodingContainer {
        return NBFSingleValueEncodingContainer(encoder: self)
    }
}

// MARK: - Encoding Containers

struct NBFSingleValueEncodingContainer: SingleValueEncodingContainer {
    var codingPath: [CodingKey] = []
    let encoder: _NBFEncoder

    mutating func encodeNil() throws {
        encoder.data.append(NBFType.null.rawValue)
    }

    mutating func encode(_ value: Bool) throws {
        encoder.data.append(NBFType.bool.rawValue)
        encoder.data.append(value ? 1 : 0)
    }

    mutating func encode(_ value: Int) throws {
        encoder.data.append(NBFType.int64.rawValue)
        var bigEndian = Int64(value).bigEndian
        encoder.data.append(Data(bytes: &bigEndian, count: 8))
    }

    mutating func encode(_ value: Int8) throws { try encode(Int(value)) }
    mutating func encode(_ value: Int16) throws { try encode(Int(value)) }
    mutating func encode(_ value: Int32) throws { try encode(Int(value)) }
    mutating func encode(_ value: Int64) throws {
        encoder.data.append(NBFType.int64.rawValue)
        var bigEndian = value.bigEndian
        encoder.data.append(Data(bytes: &bigEndian, count: 8))
    }

    mutating func encode(_ value: UInt) throws { try encode(Int(value)) }
    mutating func encode(_ value: UInt8) throws { try encode(Int(value)) }
    mutating func encode(_ value: UInt16) throws { try encode(Int(value)) }
    mutating func encode(_ value: UInt32) throws { try encode(Int(value)) }
    mutating func encode(_ value: UInt64) throws {
        guard let signed = Int64(exactly: value) else { throw NBFError.encodingNotSupported }
        try encode(signed)
    }

    mutating func encode(_ value: Float) throws { try encode(Double(value)) }
    mutating func encode(_ value: Double) throws {
        guard value.isFinite else { throw NBFError.encodingNotSupported }
        encoder.data.append(NBFType.float64.rawValue)
        var bits = value.bitPattern.bigEndian
        withUnsafeBytes(of: &bits) { encoder.data.append(contentsOf: $0) }
    }

    mutating func encode(_ value: String) throws {
        let index = try encoder.strings.intern(value)
        encoder.data.append(NBFType.stringReference.rawValue)
        appendUInt32(index, to: &encoder.data)
    }

    mutating func encode<T>(_ value: T) throws where T: Encodable {
        try value.encode(to: encoder)
    }
}

struct NBFUnkeyedEncodingContainer: UnkeyedEncodingContainer {
    var codingPath: [CodingKey] = []
    var count: Int = 0
    let encoder: _NBFEncoder
    private let countOffset: Int

    init(encoder: _NBFEncoder) {
        self.encoder = encoder
        encoder.data.append(NBFType.array.rawValue)
        countOffset = encoder.data.count
        encoder.data.append(contentsOf: [0, 0, 0, 0])
    }

    private func updateCount() {
        var value = UInt32(count).bigEndian
        withUnsafeBytes(of: &value) { bytes in
            encoder.data.replaceSubrange(countOffset..<countOffset + 4, with: bytes)
        }
    }

    mutating func encodeNil() throws {
        encoder.data.append(NBFType.null.rawValue)
        count += 1
        updateCount()
    }

    mutating func encode<T>(_ value: T) throws where T: Encodable {
        let itemEncoder = _NBFEncoder(strings: encoder.strings)
        try value.encode(to: itemEncoder)
        encoder.data.append(itemEncoder.data)
        count += 1
        updateCount()
    }

    mutating func nestedContainer<NestedKey>(keyedBy keyType: NestedKey.Type) -> KeyedEncodingContainer<NestedKey> where NestedKey: CodingKey {
        let nested = _NBFEncoder(strings: encoder.strings)
        count += 1
        updateCount()
        return KeyedEncodingContainer(NBFKeyedEncodingContainer<NestedKey>(encoder: nested))
    }

    mutating func nestedUnkeyedContainer() -> UnkeyedEncodingContainer {
        let nested = _NBFEncoder(strings: encoder.strings)
        count += 1
        updateCount()
        return NBFUnkeyedEncodingContainer(encoder: nested)
    }

    mutating func superEncoder() -> Encoder {
        return encoder
    }
}

struct NBFKeyedEncodingContainer<Key: CodingKey>: KeyedEncodingContainerProtocol {
    var codingPath: [CodingKey] = []
    let encoder: _NBFEncoder
    private let countOffset: Int
    private var count: Int = 0

    init(encoder: _NBFEncoder) {
        self.encoder = encoder
        encoder.data.append(NBFType.object.rawValue)
        countOffset = encoder.data.count
        encoder.data.append(contentsOf: [0, 0, 0, 0])
    }

    private func updateCount() {
        var value = UInt32(count).bigEndian
        withUnsafeBytes(of: &value) { bytes in
            encoder.data.replaceSubrange(countOffset..<countOffset + 4, with: bytes)
        }
    }

    private mutating func encodeKey(_ key: Key) {
        let keyString = key.stringValue
        let utf8 = Data(keyString.utf8)
        var length = UInt32(utf8.count).bigEndian
        encoder.data.append(Data(bytes: &length, count: 4))
        encoder.data.append(utf8)
    }

    mutating func encodeNil(forKey key: Key) throws {
        encodeKey(key)
        encoder.data.append(NBFType.null.rawValue)
        count += 1
        updateCount()
    }

    mutating func encode<T>(_ value: T, forKey key: Key) throws where T: Encodable {
        encodeKey(key)
        let itemEncoder = _NBFEncoder(strings: encoder.strings)
        try value.encode(to: itemEncoder)
        encoder.data.append(itemEncoder.data)
        count += 1
        updateCount()
    }

    mutating func nestedContainer<NestedKey>(keyedBy keyType: NestedKey.Type, forKey key: Key) -> KeyedEncodingContainer<NestedKey> where NestedKey: CodingKey {
        encodeKey(key)
        let nested = _NBFEncoder(strings: encoder.strings)
        count += 1
        updateCount()
        return KeyedEncodingContainer(NBFKeyedEncodingContainer<NestedKey>(encoder: nested))
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> UnkeyedEncodingContainer {
        encodeKey(key)
        let nested = _NBFEncoder(strings: encoder.strings)
        count += 1
        updateCount()
        return NBFUnkeyedEncodingContainer(encoder: nested)
    }

    mutating func superEncoder() -> Encoder {
        return encoder
    }

    mutating func superEncoder(forKey key: Key) -> Encoder {
        return encoder
    }
}

// MARK: - NBF Decoder

class NBFDecoder {
    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let magic = String(data: data.prefix(4), encoding: .ascii)
        guard magic == "NBF1" || magic == "NBF2" else {
            throw NBFError.invalidMagic
        }
        let decoder = _NBFDecoder(data: Data(data.dropFirst(4)))
        if magic == "NBF2" {
            let count = try decoder.readUInt32()
            for _ in 0..<count {
                let length = try decoder.readUInt32()
                let bytes = try decoder.readBytes(Int(length))
                guard let string = String(data: bytes, encoding: .utf8) else {
                    throw NBFError.invalidUTF8
                }
                decoder.strings.append(string)
            }
        }
        let value = try T(from: decoder)
        guard decoder.index == decoder.data.count else { throw NBFError.trailingData }
        return value
    }
}

class _NBFDecoder: Decoder {
    var codingPath: [CodingKey] = []
    var userInfo: [CodingUserInfoKey: Any] = [:]
    let data: Data
    var index: Int = 0
    var strings: [String]

    init(data: Data, strings: [String] = []) {
        self.data = data
        self.strings = strings
    }

    func readUInt32() throws -> UInt32 {
        let bytes = try readBytes(4)
        return bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
    }

    func readStringReference() throws -> String {
        let index = Int(try readUInt32())
        guard index < strings.count else { throw NBFError.invalidStringReference }
        return strings[index]
    }

    func container<Key>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> where Key: CodingKey {
        let container = try NBFKeyedDecodingContainer<Key>(decoder: self)
        return KeyedDecodingContainer(container)
    }

    func unkeyedContainer() throws -> UnkeyedDecodingContainer {
        return try NBFUnkeyedDecodingContainer(decoder: self)
    }

    func singleValueContainer() throws -> SingleValueDecodingContainer {
        return NBFSingleValueDecodingContainer(decoder: self)
    }

    func peekByte() -> UInt8? {
        index < data.count ? data[index] : nil
    }

    func readByte() throws -> UInt8 {
        guard index < data.count else {
            throw NBFError.unexpectedEndOfData
        }
        let byte = data[index]
        index += 1
        return byte
    }

    func readBytes(_ count: Int) throws -> Data {
        guard index + count <= data.count else {
            throw NBFError.unexpectedEndOfData
        }
        let bytes = data.subdata(in: index..<index + count)
        index += count
        return bytes
    }
}

// MARK: - Decoding Containers

struct NBFSingleValueDecodingContainer: SingleValueDecodingContainer {
    var codingPath: [CodingKey] = []
    let decoder: _NBFDecoder

    func decodeNil() -> Bool {
        guard decoder.peekByte() == NBFType.null.rawValue else { return false }
        _ = try? decoder.readByte()
        return true
    }

    func decode(_ type: Bool.Type) throws -> Bool {
        guard decoder.peekByte() == NBFType.bool.rawValue else {
            throw NBFError.invalidType
        }
        _ = try decoder.readByte()
        let value = try decoder.readByte()
        return value != 0
    }

    func decode(_ type: Int.Type) throws -> Int {
        return Int(try decode(Int64.self))
    }

    func decode(_ type: Int8.Type) throws -> Int8 { Int8(try decode(Int64.self)) }
    func decode(_ type: Int16.Type) throws -> Int16 { Int16(try decode(Int64.self)) }
    func decode(_ type: Int32.Type) throws -> Int32 { Int32(try decode(Int64.self)) }
    func decode(_ type: Int64.Type) throws -> Int64 {
        guard decoder.peekByte() == NBFType.int64.rawValue else {
            throw NBFError.invalidType
        }
        _ = try decoder.readByte()
        let bytes = try decoder.readBytes(8)
        return bytes.withUnsafeBytes { $0.loadUnaligned(as: Int64.self).bigEndian }
    }

    func decode(_ type: UInt.Type) throws -> UInt { UInt(try decode(Int64.self)) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { UInt8(try decode(Int64.self)) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { UInt16(try decode(Int64.self)) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { UInt32(try decode(Int64.self)) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { UInt64(try decode(Int64.self)) }

    func decode(_ type: Float.Type) throws -> Float { Float(try decode(Double.self)) }
    func decode(_ type: Double.Type) throws -> Double {
        if decoder.peekByte() == NBFType.int64.rawValue {
            return Double(try decode(Int64.self))
        }
        guard decoder.peekByte() == NBFType.float64.rawValue else { throw NBFError.invalidType }
        _ = try decoder.readByte()
        let bytes = try decoder.readBytes(8)
        let bits = bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian }
        let value = Double(bitPattern: bits)
        guard value.isFinite else { throw NBFError.invalidType }
        return value
    }

    func decode(_ type: String.Type) throws -> String {
        if decoder.peekByte() == NBFType.stringReference.rawValue {
            _ = try decoder.readByte()
            return try decoder.readStringReference()
        }
        guard decoder.peekByte() == NBFType.string.rawValue else {
            throw NBFError.invalidType
        }
        _ = try decoder.readByte()
        let lengthBytes = try decoder.readBytes(4)
        let length = lengthBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
        let stringBytes = try decoder.readBytes(Int(length))
        guard let string = String(data: stringBytes, encoding: .utf8) else {
            throw NBFError.invalidUTF8
        }
        return string
    }

    func decode<T>(_ type: T.Type) throws -> T where T: Decodable {
        return try T(from: decoder)
    }
}

struct NBFUnkeyedDecodingContainer: UnkeyedDecodingContainer {
    var codingPath: [CodingKey] = []
    var count: Int?
    var isAtEnd: Bool { currentIndex >= (count ?? 0) }
    var currentIndex: Int = 0
    let decoder: _NBFDecoder

    init(decoder: _NBFDecoder) throws {
        self.decoder = decoder
        guard decoder.peekByte() == NBFType.array.rawValue else {
            throw NBFError.invalidType
        }
        _ = try decoder.readByte()
        let countBytes = try decoder.readBytes(4)
        let count = countBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
        self.count = Int(count)
    }

    mutating func decodeNil() throws -> Bool {
        guard !isAtEnd else { throw NBFError.unexpectedEndOfData }
        let savedIndex = decoder.index
        if (try? decoder.readByte()) == NBFType.null.rawValue {
            currentIndex += 1
            return true
        }
        decoder.index = savedIndex
        return false
    }

    mutating func decode<T>(_ type: T.Type) throws -> T where T: Decodable {
        guard !isAtEnd else { throw NBFError.unexpectedEndOfData }
        let value = try T(from: decoder)
        currentIndex += 1
        return value
    }

    mutating func nestedContainer<NestedKey>(keyedBy type: NestedKey.Type) throws -> KeyedDecodingContainer<NestedKey> where NestedKey: CodingKey {
        guard !isAtEnd else { throw NBFError.unexpectedEndOfData }
        currentIndex += 1
        return try decoder.container(keyedBy: type)
    }

    mutating func nestedUnkeyedContainer() throws -> UnkeyedDecodingContainer {
        guard !isAtEnd else { throw NBFError.unexpectedEndOfData }
        currentIndex += 1
        return try decoder.unkeyedContainer()
    }

    mutating func superDecoder() throws -> Decoder {
        return decoder
    }
}

struct NBFKeyedDecodingContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {
    var codingPath: [CodingKey] = []
    var allKeys: [Key] = []
    let decoder: _NBFDecoder
    var values: [String: Data] = [:]

    init(decoder: _NBFDecoder) throws {
        self.decoder = decoder
        guard decoder.peekByte() == NBFType.object.rawValue else {
            throw NBFError.invalidType
        }
        _ = try decoder.readByte()
        let countBytes = try decoder.readBytes(4)
        let count = countBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }

        for _ in 0..<count {
            // Read key
            let keyLengthBytes = try decoder.readBytes(4)
            let keyLength = keyLengthBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
            let keyBytes = try decoder.readBytes(Int(keyLength))
            guard let keyString = String(data: keyBytes, encoding: .utf8) else {
                throw NBFError.invalidUTF8
            }

            if let key = Key(stringValue: keyString) {
                allKeys.append(key)
            }

            // Read value type and capture its data
            let startIndex = decoder.index
            try skipValue()
            let valueData = decoder.data.subdata(in: startIndex..<decoder.index)
            values[keyString] = valueData
        }
    }

    private func skipValue() throws {
        let typeTag = try decoder.readByte()
        guard let type = NBFType(rawValue: typeTag) else {
            throw NBFError.invalidType
        }

        switch type {
        case .null:
            break
        case .bool:
            _ = try decoder.readByte()
        case .int64, .float64:
            _ = try decoder.readBytes(8)
        case .string:
            let lengthBytes = try decoder.readBytes(4)
            let length = lengthBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
            _ = try decoder.readBytes(Int(length))
        case .stringReference:
            _ = try decoder.readStringReference()
        case .array:
            let countBytes = try decoder.readBytes(4)
            let count = countBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
            for _ in 0..<count {
                try skipValue()
            }
        case .object:
            let countBytes = try decoder.readBytes(4)
            let count = countBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
            for _ in 0..<count {
                // Skip key
                let keyLengthBytes = try decoder.readBytes(4)
                let keyLength = keyLengthBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
                _ = try decoder.readBytes(Int(keyLength))
                // Skip value
                try skipValue()
            }
        }
    }

    func contains(_ key: Key) -> Bool {
        return values[key.stringValue] != nil
    }

    func decodeNil(forKey key: Key) throws -> Bool {
        guard let valueData = values[key.stringValue] else {
            throw DecodingError.keyNotFound(key, DecodingError.Context(codingPath: codingPath, debugDescription: "Key not found"))
        }
        return valueData.first == NBFType.null.rawValue
    }

    func decode<T>(_ type: T.Type, forKey key: Key) throws -> T where T: Decodable {
        guard let valueData = values[key.stringValue] else {
            throw DecodingError.keyNotFound(key, DecodingError.Context(codingPath: codingPath, debugDescription: "Key not found"))
        }
        let valueDecoder = _NBFDecoder(data: valueData, strings: decoder.strings)
        return try T(from: valueDecoder)
    }

    func nestedContainer<NestedKey>(keyedBy type: NestedKey.Type, forKey key: Key) throws -> KeyedDecodingContainer<NestedKey> where NestedKey: CodingKey {
        guard let valueData = values[key.stringValue] else {
            throw DecodingError.keyNotFound(key, DecodingError.Context(codingPath: codingPath, debugDescription: "Key not found"))
        }
        let valueDecoder = _NBFDecoder(data: valueData, strings: decoder.strings)
        return try valueDecoder.container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> UnkeyedDecodingContainer {
        guard let valueData = values[key.stringValue] else {
            throw DecodingError.keyNotFound(key, DecodingError.Context(codingPath: codingPath, debugDescription: "Key not found"))
        }
        let valueDecoder = _NBFDecoder(data: valueData, strings: decoder.strings)
        return try valueDecoder.unkeyedContainer()
    }

    func superDecoder() throws -> Decoder {
        return decoder
    }

    func superDecoder(forKey key: Key) throws -> Decoder {
        return decoder
    }
}

// MARK: - JSON Value Type

enum JSONValue: Codable {
    case null
    case bool(Bool)
    case number(Int64)
    case real(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: JSONCodingKeys.self) {
            var dict: [String: JSONValue] = [:]
            for key in container.allKeys {
                dict[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
            }
            self = .object(dict)
        } else if var container = try? decoder.unkeyedContainer() {
            var arr: [JSONValue] = []
            while !container.isAtEnd {
                arr.append(try container.decode(JSONValue.self))
            }
            self = .array(arr)
        } else {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let value = try? container.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? container.decode(Int64.self) {
                self = .number(value)
            } else if let value = try? container.decode(Double.self) {
                self = .real(value)
            } else {
                self = .string(try container.decode(String.self))
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .null:
            var container = encoder.singleValueContainer()
            try container.encodeNil()
        case .bool(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .number(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .real(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .string(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .array(let array):
            var container = encoder.unkeyedContainer()
            for item in array {
                try container.encode(item)
            }
        case .object(let dict):
            var container = encoder.container(keyedBy: JSONCodingKeys.self)
            for (key, value) in dict {
                try container.encode(value, forKey: JSONCodingKeys(stringValue: key)!)
            }
        }
    }
}

struct JSONCodingKeys: CodingKey {
    var stringValue: String
    var intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = "\(intValue)"
        self.intValue = intValue
    }
}

// MARK: - Main CLI

guard CommandLine.arguments.count >= 4 else {
    print("Usage: converter <encode|decode> <input> <output>")
    exit(1)
}

let mode = CommandLine.arguments[1]
let inputPath = CommandLine.arguments[2]
let outputPath = CommandLine.arguments[3]

do {
    switch mode {
    case "encode":
        let jsonData = try Data(contentsOf: URL(fileURLWithPath: inputPath))
        let jsonDecoder = JSONDecoder()
        let value = try jsonDecoder.decode(JSONValue.self, from: jsonData)

        let nbfEncoder = NBFEncoder()
        let nbfData = try nbfEncoder.encode(value)
        try nbfData.write(to: URL(fileURLWithPath: outputPath))

    case "decode":
        let nbfData = try Data(contentsOf: URL(fileURLWithPath: inputPath))
        let nbfDecoder = NBFDecoder()
        let value = try nbfDecoder.decode(JSONValue.self, from: nbfData)

        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonData = try jsonEncoder.encode(value)
        try jsonData.write(to: URL(fileURLWithPath: outputPath))

    default:
        print("Invalid mode. Use 'encode' or 'decode'")
        exit(1)
    }
} catch {
    print("Error: \(error)")
    exit(1)
}
