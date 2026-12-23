import Foundation
import XCTest
@testable import Ryotunes

final class RemoteWireTests: XCTestCase {

    // MARK: - JSONValue

    func testJSONValueRoundTripAndTypedAccessors() throws {
        let value = JSONValue.object([
            "null": .null,
            "bool": .bool(true),
            "int": .number(42),
            "double": .number(1.5),
            "string": .string("hi"),
            "array": .array([.number(1), .string("x")]),
            "nested": .object(["k": .bool(false)])
        ])

        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: data)

        XCTAssertEqual(decoded, value)
        XCTAssertEqual(decoded["null"], .null)
        XCTAssertTrue(decoded["null"]?.isNull == true)
        XCTAssertEqual(decoded["bool"]?.boolValue, true)
        XCTAssertEqual(decoded["int"]?.intValue, 42)
        XCTAssertEqual(decoded["int"]?.doubleValue, 42)
        XCTAssertEqual(decoded["double"]?.doubleValue, 1.5)
        XCTAssertNil(decoded["double"]?.intValue)
        XCTAssertEqual(decoded["string"]?.stringValue, "hi")
        XCTAssertEqual(decoded["array"]?.arrayValue?.count, 2)
        XCTAssertEqual(decoded["nested"]?["k"]?.boolValue, false)
        XCTAssertNil(decoded["missing"])
        XCTAssertNil(decoded.stringValue)
    }

    func testIntegralNumbersEncodeAsJSONIntegers() throws {
        let value = JSONValue.object(["volume": .number(40), "position": .number(1.5)])
        let data = try JSONEncoder().encode(value)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"volume\":40"), text)
        XCTAssertTrue(text.contains("\"position\":1.5"), text)
        XCTAssertFalse(text.contains("40.0"), text)
    }

    // MARK: - Wire codecs

    func testRequestRoundTripAndMissingParamsDefaultNull() throws {
        let request = RemoteRequest(
            id: 7,
            method: "play",
            params: .object(["item": .object(["video_id": .string("v1")])])
        )
        let line = try RemoteWireCodec.encodeRequest(request)
        XCTAssertEqual(line.last, 0x0A)
        XCTAssertEqual(try RemoteWireCodec.decodeRequest(Data(line.dropLast())), request)

        let missing = try RemoteWireCodec.decodeRequest(Data("{\"id\":1,\"method\":\"hello\"}".utf8))
        XCTAssertEqual(missing.id, 1)
        XCTAssertEqual(missing.method, "hello")
        XCTAssertEqual(missing.params, .null)

        let encodedMissing = try RemoteWireCodec.encodeRequest(RemoteRequest(id: 2, method: "hello"))
        let encodedText = String(decoding: encodedMissing, as: UTF8.self)
        XCTAssertTrue(encodedText.contains("\"params\":null"), encodedText)
    }

    func testResponseAndEventDecoding() throws {
        let success = RemoteResponse(id: 7, result: .object(["ok": .bool(true)]))
        let successLine = try RemoteWireCodec.encodeResponse(success)
        XCTAssertEqual(
            try RemoteWireCodec.decodeIncoming(Data(successLine.dropLast())),
            .response(success)
        )

        let failed = RemoteResponse(id: 8, error: RemoteWireError(code: "unauthorized", message: "Nope"))
        let failedLine = try RemoteWireCodec.encodeResponse(failed)
        XCTAssertEqual(
            try RemoteWireCodec.decodeIncoming(Data(failedLine.dropLast())),
            .response(failed)
        )

        let event = RemoteWireEvent(event: "position", data: .object(["position": .number(3.5)]))
        let eventLine = try RemoteWireCodec.encodeEvent(event)
        XCTAssertEqual(
            try RemoteWireCodec.decodeIncoming(Data(eventLine.dropLast())),
            .event(event)
        )

        // Go writes a null result for Null methods; it decodes as absent result.
        let nullResult = try RemoteWireCodec.decodeIncoming(Data("{\"id\":3,\"result\":null}".utf8))
        XCTAssertEqual(nullResult, .response(RemoteResponse(id: 3, result: nil, error: nil)))
    }

    // MARK: - Framer

    func testFramerHandlesFragmentedAndMultipleLines() throws {
        let line1 = Data("{\"id\":1,\"method\":\"hello\",\"params\":null}\n".utf8)
        let line2 = Data("{\"event\":\"volume\",\"data\":50}\n".utf8)
        let bytes = [UInt8](line1)

        var framer = RemoteLineFramer()
        XCTAssertTrue(framer.append(Data(bytes[0..<7])).isEmpty)
        XCTAssertTrue(framer.append(Data(bytes[7..<21])).isEmpty)
        var combined = Data(bytes[21...])
        combined.append(line2)
        let lines = framer.append(combined)
        XCTAssertEqual(lines, [Data(line1.dropLast()), Data(line2.dropLast())])
        XCTAssertFalse(framer.overflowed)
    }

    func testFramerTrimsCRLFAndFlushesEOF() throws {
        var framer = RemoteLineFramer()
        let lines = framer.append(Data("{\"a\":1}\r\n{\"b\":2}\n".utf8))
        XCTAssertEqual(lines, [Data("{\"a\":1}".utf8), Data("{\"b\":2}".utf8)])

        XCTAssertTrue(framer.append(Data("tail".utf8)).isEmpty)
        XCTAssertEqual(framer.finish(), Data("tail".utf8))
        XCTAssertNil(framer.finish())
    }

    func testFramerRejectsOversizedLineAndRecovers() throws {
        var framer = RemoteLineFramer()
        let huge = Data(repeating: 0x61, count: RemoteLineFramer.maxLineSize + 1)
        var hugeWithNewline = huge
        hugeWithNewline.append(0x0A)
        let output = framer.append(hugeWithNewline)
        XCTAssertTrue(output.isEmpty)
        XCTAssertTrue(framer.overflowed)

        let after = framer.append(Data("{\"ok\":true}\n".utf8))
        XCTAssertEqual(after, [Data("{\"ok\":true}".utf8)])

        // Oversized line split across chunks without a newline in the first chunk.
        var fragmented = RemoteLineFramer()
        XCTAssertTrue(fragmented.append(huge).isEmpty)
        XCTAssertTrue(fragmented.overflowed)
        XCTAssertTrue(fragmented.append(Data("more\n".utf8)).isEmpty)
        XCTAssertEqual(
            fragmented.append(Data("{\"ok\":true}\n".utf8)),
            [Data("{\"ok\":true}".utf8)]
        )
    }

    func testMalformedIncomingLinesThrowFramingErrors() throws {
        XCTAssertThrowsError(try RemoteWireCodec.decodeIncoming(Data("not json".utf8))) { error in
            XCTAssertEqual(error as? RemoteError, .framing("Malformed message."))
        }
        XCTAssertThrowsError(try RemoteWireCodec.decodeIncoming(Data("[1,2]".utf8))) { error in
            XCTAssertEqual(error as? RemoteError, .framing("Expected a JSON object."))
        }
        XCTAssertThrowsError(try RemoteWireCodec.decodeIncoming(Data("{\"foo\":1}".utf8))) { error in
            XCTAssertEqual(error as? RemoteError, .framing("Unknown message shape."))
        }
    }

    // MARK: - Error mapping

    func testErrorMappingDistinguishesUnauthorized() throws {
        XCTAssertEqual(
            RemoteError.map(RemoteWireError(code: "unauthorized", message: "Nope")),
            .unauthorized("Nope")
        )
        XCTAssertEqual(
            RemoteError.map(RemoteWireError(code: "failed", message: "Bad")),
            .server(code: "failed", message: "Bad")
        )
        XCTAssertEqual(
            RemoteError.map(RemoteWireError(code: "spotify", message: "Sign in")),
            .server(code: "spotify", message: "Sign in")
        )
        XCTAssertEqual(RemoteError.unauthorized("x").code, "unauthorized")
        XCTAssertEqual(RemoteError.server(code: "spotify", message: "y").code, "spotify")
        XCTAssertEqual(RemoteError.server(code: "spotify", message: "y").message, "y")
        XCTAssertTrue(RemoteError.unauthorized("x").isUnauthorized)
        XCTAssertFalse(RemoteError.server(code: "failed", message: "x").isUnauthorized)
    }

    func testHandshakeWireShapesDecode() throws {
        let pair = try JSONDecoder().decode(
            RemotePairResult.self,
            from: Data("{\"token\":\"abc\",\"protocol\":1,\"name\":\"studio\"}".utf8)
        )
        XCTAssertEqual(pair.token, "abc")
        XCTAssertEqual(pair.protocolVersion, 1)
        XCTAssertEqual(pair.name, "studio")

        let hello = try JSONDecoder().decode(
            RemoteHello.self,
            from: Data("{\"ok\":true,\"protocol\":1,\"name\":\"studio\"}".utf8)
        )
        XCTAssertTrue(hello.ok)
        XCTAssertEqual(hello.name, "studio")

        let status = try JSONDecoder().decode(
            RemoteStatus.self,
            from: Data("{\"enabled\":true,\"port\":8765,\"code\":\"\",\"name\":\"studio\",\"addresses\":[\"192.168.1.2:8765\"],\"clients\":1,\"protocol\":1}".utf8)
        )
        XCTAssertTrue(status.enabled)
        XCTAssertEqual(status.port, 8765)
        XCTAssertEqual(status.addresses, ["192.168.1.2:8765"])
        XCTAssertEqual(status.clients, 1)
        XCTAssertEqual(status.protocolVersion, 1)
    }
}
