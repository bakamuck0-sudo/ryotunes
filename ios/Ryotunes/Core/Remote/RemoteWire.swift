import Foundation

/// A lossless-ish JSON value used for RPC params, results and event payloads.
/// Mirrors Go's `json.RawMessage` / generic JSON shapes without needing a
/// separate struct for every wire message.
enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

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
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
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
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            // Emit integral numbers as JSON integers so Go's `int` fields
            // decode cleanly (Go's json.Unmarshal rejects `40.0` into int).
            if value.isFinite, value == value.rounded(),
               value >= Double(Int.min), value <= Double(Int.max) {
                try container.encode(Int(value))
            } else {
                try container.encode(value)
            }
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    // MARK: - Typed accessors

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        guard case .number(let value) = self, value.isFinite else { return nil }
        return Int(exactly: value)
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    subscript(key: String) -> JSONValue? {
        guard case .object(let value) = self else { return nil }
        return value[key]
    }

    static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null):
            return true
        case (.bool(let left), .bool(let right)):
            return left == right
        case (.number(let left), .number(let right)):
            return left == right
        case (.string(let left), .string(let right)):
            return left == right
        case (.array(let left), .array(let right)):
            return left == right
        case (.object(let left), .object(let right)):
            return left == right
        default:
            return false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .null:
            hasher.combine(0)
        case .bool(let value):
            hasher.combine(1)
            hasher.combine(value)
        case .number(let value):
            hasher.combine(2)
            hasher.combine(value)
        case .string(let value):
            hasher.combine(3)
            hasher.combine(value)
        case .array(let value):
            hasher.combine(4)
            hasher.combine(value.count)
            for item in value {
                hasher.combine(item)
            }
        case .object(let value):
            hasher.combine(5)
            for key in value.keys.sorted() {
                hasher.combine(key)
                if let item = value[key] {
                    hasher.combine(item)
                }
            }
        }
    }

    /// Decodes this JSON value into a typed model.
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let data = try JSONEncoder().encode(self)
        return try JSONDecoder().decode(type, from: data)
    }
}

// MARK: - Wire envelopes

/// Typed wire error carried by a response.
struct RemoteWireError: Codable, Equatable, Error, LocalizedError, Sendable {
    var code: String
    var message: String

    var errorDescription: String? { message }
}

/// One client RPC request: `{"id":1,"method":"play","params":{...}}`.
struct RemoteRequest: Codable, Equatable, Sendable {
    var id: UInt64
    var method: String
    var params: JSONValue

    init(id: UInt64, method: String, params: JSONValue = .null) {
        self.id = id
        self.method = method
        self.params = params
    }

    private enum CodingKeys: String, CodingKey {
        case id, method, params
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UInt64.self, forKey: .id)
        method = try container.decode(String.self, forKey: .method)
        params = try container.decodeIfPresent(JSONValue.self, forKey: .params) ?? .null
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(method, forKey: .method)
        try container.encode(params, forKey: .params)
    }
}

/// One daemon response: `{"id":1,"result":...}` or `{"id":1,"error":{...}}`.
struct RemoteResponse: Codable, Equatable, Sendable {
    var id: UInt64
    var result: JSONValue?
    var error: RemoteWireError?

    init(id: UInt64, result: JSONValue? = nil, error: RemoteWireError? = nil) {
        self.id = id
        self.result = result
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case id, result, error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UInt64.self, forKey: .id)
        result = try container.decodeIfPresent(JSONValue.self, forKey: .result)
        error = try container.decodeIfPresent(RemoteWireError.self, forKey: .error)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        if let result {
            try container.encode(result, forKey: .result)
        }
        if let error {
            try container.encode(error, forKey: .error)
        }
    }
}

/// One daemon broadcast: `{"event":"position","data":{...}}`.
struct RemoteWireEvent: Codable, Equatable, Sendable {
    var event: String
    var data: JSONValue

    init(event: String, data: JSONValue = .null) {
        self.event = event
        self.data = data
    }

    private enum CodingKeys: String, CodingKey {
        case event, data
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        event = try container.decode(String.self, forKey: .event)
        data = try container.decodeIfPresent(JSONValue.self, forKey: .data) ?? .null
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(event, forKey: .event)
        try container.encode(data, forKey: .data)
    }
}

/// A decoded inbound line from the computer.
enum RemoteIncoming: Equatable, Sendable {
    case response(RemoteResponse)
    case event(RemoteWireEvent)
}

// MARK: - Handshake wire shapes

/// Result of `remote_pair`.
struct RemotePairResult: Codable, Equatable, Sendable {
    var token: String
    var protocolVersion: Int
    var name: String

    init(token: String, protocolVersion: Int = 1, name: String = "") {
        self.token = token
        self.protocolVersion = protocolVersion
        self.name = name
    }

    private enum CodingKeys: String, CodingKey {
        case token
        case protocolVersion = "protocol"
        case name
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        token = try container.decodeIfPresent(String.self, forKey: .token) ?? ""
        protocolVersion = try container.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? 1
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
    }
}

/// Result of `remote_auth`.
struct RemoteHello: Codable, Equatable, Sendable {
    var ok: Bool
    var protocolVersion: Int
    var name: String

    init(ok: Bool = true, protocolVersion: Int = 1, name: String = "") {
        self.ok = ok
        self.protocolVersion = protocolVersion
        self.name = name
    }

    private enum CodingKeys: String, CodingKey {
        case ok
        case protocolVersion = "protocol"
        case name
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        protocolVersion = try container.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? 1
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
    }
}

/// Result of `remote_status` (used by tests and diagnostics; the phone never
/// receives the pairing code because the daemon redacts it remotely).
struct RemoteStatus: Codable, Equatable, Sendable {
    var enabled: Bool
    var port: Int
    var code: String
    var name: String
    var addresses: [String]
    var clients: Int
    var protocolVersion: Int

    private enum CodingKeys: String, CodingKey {
        case enabled, port, code, name, addresses, clients
        case protocolVersion = "protocol"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? 8765
        code = try container.decodeIfPresent(String.self, forKey: .code) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        addresses = try container.decodeIfPresent([String].self, forKey: .addresses) ?? []
        clients = try container.decodeIfPresent(Int.self, forKey: .clients) ?? 0
        protocolVersion = try container.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? 1
    }
}

// MARK: - Errors

/// Client-facing error mapped from wire errors and transport failures.
enum RemoteError: Error, Equatable, LocalizedError, Sendable {
    case unauthorized(String)
    case server(code: String, message: String)
    case disconnected(String)
    case timeout(String)
    case framing(String)
    case invalidResponse(String)
    case connection(String)

    static func map(_ wire: RemoteWireError) -> RemoteError {
        if wire.code == "unauthorized" {
            return .unauthorized(wire.message)
        }
        return .server(code: wire.code, message: wire.message)
    }

    var code: String? {
        switch self {
        case .unauthorized:
            return "unauthorized"
        case .server(let code, _):
            return code
        case .disconnected:
            return "disconnected"
        case .timeout:
            return "timeout"
        case .framing:
            return "bad_request"
        case .invalidResponse:
            return "invalid_response"
        case .connection:
            return "connection"
        }
    }

    var message: String {
        switch self {
        case .unauthorized(let message),
             .disconnected(let message),
             .timeout(let message),
             .framing(let message),
             .invalidResponse(let message),
             .connection(let message):
            return message
        case .server(_, let message):
            return message
        }
    }

    var isUnauthorized: Bool {
        if case .unauthorized = self { return true }
        return false
    }

    var errorDescription: String? { message }
}

// MARK: - Line framing and codecs

/// Incremental NDJSON line framer matching Go `protocol.ReadLine`:
/// bounded at 8 MB including the newline, tolerant of fragmented chunks,
/// strips CR/LF, and drops an oversized line through its newline.
struct RemoteLineFramer {
    static let maxLineSize = 8 << 20

    private var buffer = Data()
    private var discarding = false
    private(set) var overflowed = false

    mutating func append(_ chunk: Data) -> [Data] {
        guard !chunk.isEmpty else { return [] }
        var lines: [Data] = []
        var index = chunk.startIndex
        while index < chunk.endIndex {
            let newlineIndex = chunk[index...].firstIndex(of: 0x0A)
            let end = newlineIndex ?? chunk.endIndex
            let segment = chunk[index..<end]
            if discarding {
                if let newlineIndex {
                    discarding = false
                    index = chunk.index(after: newlineIndex)
                    continue
                }
                break
            }
            let projected = buffer.count + segment.count + (newlineIndex != nil ? 1 : 0)
            if projected > Self.maxLineSize {
                buffer.removeAll(keepingCapacity: false)
                overflowed = true
                if let newlineIndex {
                    index = chunk.index(after: newlineIndex)
                    continue
                }
                discarding = true
                break
            }
            buffer.append(contentsOf: segment)
            if let newlineIndex {
                lines.append(Self.trimLineEnd(buffer))
                buffer.removeAll(keepingCapacity: true)
                index = chunk.index(after: newlineIndex)
            } else {
                break
            }
        }
        return lines
    }

    /// Flushes a trailing line without a newline at EOF, mirroring Go.
    mutating func finish() -> Data? {
        guard !buffer.isEmpty else { return nil }
        let line = Self.trimLineEnd(buffer)
        buffer.removeAll(keepingCapacity: false)
        return line
    }

    mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
        discarding = false
        overflowed = false
    }

    private static func trimLineEnd(_ line: Data) -> Data {
        var end = line.endIndex
        if end > line.startIndex, line[end - 1] == 0x0A {
            end -= 1
        }
        if end > line.startIndex, line[end - 1] == 0x0D {
            end -= 1
        }
        return Data(line[line.startIndex..<end])
    }
}

/// Compact NDJSON encode/decode helpers matching Go `protocol.Request`,
/// `Response` and `Event`.
enum RemoteWireCodec {
    static func encodeLine<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = []
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    static func encodeRequest(_ request: RemoteRequest) throws -> Data {
        try encodeLine(request)
    }

    static func encodeResponse(_ response: RemoteResponse) throws -> Data {
        try encodeLine(response)
    }

    static func encodeEvent(_ event: RemoteWireEvent) throws -> Data {
        try encodeLine(event)
    }

    static func decodeRequest(_ line: Data) throws -> RemoteRequest {
        do {
            return try JSONDecoder().decode(RemoteRequest.self, from: line)
        } catch {
            throw RemoteError.framing("Malformed request.")
        }
    }

    static func decodeResponse(_ line: Data) throws -> RemoteResponse {
        do {
            return try JSONDecoder().decode(RemoteResponse.self, from: line)
        } catch {
            throw RemoteError.framing("Malformed response.")
        }
    }

    static func decodeEvent(_ line: Data) throws -> RemoteWireEvent {
        do {
            return try JSONDecoder().decode(RemoteWireEvent.self, from: line)
        } catch {
            throw RemoteError.framing("Malformed event.")
        }
    }

    static func decodeIncoming(_ line: Data) throws -> RemoteIncoming {
        let value: JSONValue
        do {
            value = try JSONDecoder().decode(JSONValue.self, from: line)
        } catch {
            throw RemoteError.framing("Malformed message.")
        }
        guard let object = value.objectValue else {
            throw RemoteError.framing("Expected a JSON object.")
        }
        if object["event"] != nil {
            return .event(try decodeEvent(line))
        }
        if object["id"] != nil || object["result"] != nil || object["error"] != nil {
            return .response(try decodeResponse(line))
        }
        throw RemoteError.framing("Unknown message shape.")
    }
}
