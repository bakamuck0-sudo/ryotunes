import Foundation
import XCTest
@testable import Ryotunes

/// Pass 8 recent-search persistence tests (`SearchRecents` over SettingsStore).
final class SearchRecentsTests: XCTestCase {

    private func makeSettings() throws -> SettingsStore {
        SettingsStore(db: try AppDatabase.inMemory())
    }

    func testLoadMissingReturnsEmpty() throws {
        let settings = try makeSettings()
        XCTAssertTrue(SearchRecents.load(from: settings).isEmpty)
    }

    func testRecordNormalizesWhitespaceAndPersistsJSON() throws {
        let settings = try makeSettings()

        let result = SearchRecents.record("  hello \t\n world  ", in: settings)
        XCTAssertEqual(result, ["hello world"])
        XCTAssertEqual(SearchRecents.load(from: settings), ["hello world"])

        let raw = try XCTUnwrap(settings.string(SearchRecents.key))
        let decoded = try JSONDecoder().decode([String].self, from: Data(raw.utf8))
        XCTAssertEqual(decoded, ["hello world"])
    }

    func testRecordPrependsAndDedupesCaseInsensitively() throws {
        let settings = try makeSettings()

        XCTAssertEqual(SearchRecents.record("Alpha", in: settings), ["Alpha"])
        XCTAssertEqual(SearchRecents.record("beta", in: settings), ["beta", "Alpha"])
        XCTAssertEqual(SearchRecents.record("ALPHA", in: settings), ["ALPHA", "beta"])
        XCTAssertEqual(SearchRecents.record("  BETA ", in: settings), ["BETA", "ALPHA"])
        XCTAssertEqual(SearchRecents.load(from: settings), ["BETA", "ALPHA"])
    }

    func testRecordCapsAtEight() throws {
        let settings = try makeSettings()

        for index in 1...10 {
            SearchRecents.record("q\(index)", in: settings)
        }

        let expected = (3...10).reversed().map { "q\($0)" }
        XCTAssertEqual(SearchRecents.load(from: settings), expected)
        XCTAssertEqual(expected.count, SearchRecents.maxCount)
        XCTAssertEqual(SearchRecents.maxCount, 8)
    }

    func testRecordIgnoresEmptyQuery() throws {
        let settings = try makeSettings()

        XCTAssertEqual(SearchRecents.record("   \t\n ", in: settings), [])
        XCTAssertNil(settings.string(SearchRecents.key))

        XCTAssertEqual(SearchRecents.record("keep", in: settings), ["keep"])
        XCTAssertEqual(SearchRecents.record("\n\t", in: settings), ["keep"])
        XCTAssertEqual(SearchRecents.load(from: settings), ["keep"])
    }

    func testCorruptJSONReadsAsEmpty() throws {
        let settings = try makeSettings()

        try settings.set("{not json", for: SearchRecents.key)
        XCTAssertEqual(SearchRecents.load(from: settings), [])

        try settings.set("\"just a string\"", for: SearchRecents.key)
        XCTAssertEqual(SearchRecents.load(from: settings), [])

        try settings.set("[]", for: SearchRecents.key)
        XCTAssertEqual(SearchRecents.load(from: settings), [])

        XCTAssertEqual(SearchRecents.record("fresh", in: settings), ["fresh"])
        XCTAssertEqual(SearchRecents.load(from: settings), ["fresh"])
    }

    func testClearRemovesStoredRecents() throws {
        let settings = try makeSettings()
        SearchRecents.record("a", in: settings)
        SearchRecents.record("b", in: settings)
        XCTAssertEqual(SearchRecents.load(from: settings), ["b", "a"])

        SearchRecents.clear(in: settings)
        XCTAssertTrue(SearchRecents.load(from: settings).isEmpty)
        XCTAssertNil(settings.string(SearchRecents.key))
    }
}
