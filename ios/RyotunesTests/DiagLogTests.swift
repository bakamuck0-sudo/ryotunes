import Foundation
import XCTest
@testable import Ryotunes

/// Pass 10 diagnostics log tests (`DiagLog` ring, filters, files, rotation).
final class DiagLogTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDirectory(_ label: String = "diag") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ryotunes-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    private func logURL(_ root: URL) -> URL {
        root.appendingPathComponent(DiagLog.fileName, isDirectory: false)
    }

    private func readLog(_ root: URL) throws -> String {
        try String(contentsOf: logURL(root), encoding: .utf8)
    }

    private func fileSize(_ url: URL) -> Int64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else {
            return 0
        }
        return size.int64Value
    }

    // MARK: - Ring

    func testRingKeepsNewestEntries() {
        let log = DiagLog()
        for index in 1...2005 {
            log.info(source: "app", target: "t\(index)", "m\(index)")
        }
        let result = log.query(level: "all", limit: 2000)
        XCTAssertEqual(result.total, DiagLog.ringCapacity)
        XCTAssertEqual(result.entries.count, DiagLog.ringCapacity)
        XCTAssertEqual(result.entries.first?.message, "m2005")
        XCTAssertEqual(result.entries.last?.message, "m6")
        XCTAssertEqual(result.path, "")
        XCTAssertEqual(result.fileBytes, 0)
    }

    func testInMemoryLoggingWithoutConfigure() {
        let log = DiagLog()
        log.debug(source: "app", target: "a", "one")
        log.warn(source: "app", target: "b", "two")
        let result = log.query(level: "all")
        XCTAssertEqual(result.entries.count, 2)
        XCTAssertEqual(result.entries.first?.message, "two")
        XCTAssertEqual(result.total, 2)
        XCTAssertEqual(result.warnings, 1)
        XCTAssertEqual(result.errors, 0)
        XCTAssertEqual(result.path, "")
        XCTAssertEqual(result.fileBytes, 0)
        XCTAssertTrue(log.exportText().contains("[WARN] app b: two"))
    }

    // MARK: - Filters, search, counts, limits

    func testFiltersSearchAndCounts() {
        let log = DiagLog()
        log.debug(source: "app", target: "t1", "debug hello")
        log.info(source: "playback", target: "track-1", "Started playing")
        log.warn(source: "downloads", target: "track-2", "Network down")
        log.error(source: "auth", target: "youtube", "Session rejected; signed out")
        log.warn(source: "downloads", target: "Track-XYZ", "retry soon")

        let all = log.query()
        XCTAssertEqual(all.total, 5)
        XCTAssertEqual(all.warnings, 2)
        XCTAssertEqual(all.errors, 1)
        XCTAssertEqual(all.entries.count, 5)
        XCTAssertEqual(all.entries.map(\.level), ["warn", "error", "warn", "info", "debug"])
        XCTAssertEqual(all.entries.first?.target, "Track-XYZ")
        XCTAssertEqual(all.entries.last?.message, "debug hello")

        let warnings = log.query(level: "warn")
        XCTAssertEqual(warnings.entries.count, 3)
        XCTAssertFalse(warnings.entries.contains { $0.level == "info" || $0.level == "debug" })
        XCTAssertEqual(warnings.total, 5)

        let errors = log.query(level: "error")
        XCTAssertEqual(errors.entries.count, 1)
        XCTAssertEqual(errors.entries.first?.source, "auth")

        let downloads = log.query(source: "downloads")
        XCTAssertEqual(downloads.entries.count, 2)

        let targetMatch = log.query(query: "track-xyz")
        XCTAssertEqual(targetMatch.entries.count, 1)
        XCTAssertEqual(targetMatch.entries.first?.target, "Track-XYZ")

        let messageMatch = log.query(query: "SESSION rejected")
        XCTAssertEqual(messageMatch.entries.count, 1)
        XCTAssertEqual(messageMatch.entries.first?.level, "error")

        let combined = log.query(level: "warn", source: "downloads", query: "network")
        XCTAssertEqual(combined.entries.count, 1)

        XCTAssertEqual(log.query(limit: 2).entries.count, 2)
        XCTAssertEqual(log.query(limit: -5).entries.count, 1)
        XCTAssertEqual(log.query(limit: 0).entries.count, 5)
        XCTAssertEqual(log.query(limit: 99_999).entries.count, 5)
        XCTAssertEqual(log.query(level: "something-else").entries.count, 5)
    }

    // MARK: - File writing, formatting, truncation

    func testFileWriteFormatAndConfigureLoadsTail() throws {
        let root = try makeTempDirectory("write")
        let log = DiagLog()
        log.configure(logsRoot: root)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))

        log.info(source: "app", target: "launch", "Hello\nWorld\r\nAgain\rEnd")
        let content = try readLog(root)
        XCTAssertTrue(content.hasSuffix("\n"))
        let line = String(content.dropLast())
        XCTAssertFalse(line.contains("\n"))
        XCTAssertFalse(line.contains("\r"))
        XCTAssertTrue(line.hasSuffix(" [INFO] app launch: Hello World Again End"))
        let pattern = #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z \[INFO\] app launch: Hello World Again End$"#
        XCTAssertNotNil(line.range(of: pattern, options: .regularExpression))
        XCTAssertEqual(log.query(level: "all").fileBytes, fileSize(logURL(root)))
        XCTAssertEqual(log.query(level: "all").path, logURL(root).path)

        log.warn(source: "downloads", target: "track-9", "Retry failed")
        log.error(source: "auth", target: "tidal", "Session rejected; signed out")

        let reloaded = DiagLog()
        reloaded.configure(logsRoot: root)
        let result = reloaded.query(level: "all")
        XCTAssertEqual(result.entries.count, 3)
        XCTAssertEqual(result.total, 3)
        XCTAssertEqual(result.warnings, 1)
        XCTAssertEqual(result.errors, 1)
        XCTAssertEqual(result.entries.map(\.level), ["error", "warn", "info"])
        XCTAssertEqual(result.entries[1].source, "downloads")
        XCTAssertEqual(result.entries[1].target, "track-9")
        XCTAssertEqual(result.entries[2].message, "Hello World Again End")
        XCTAssertEqual(result.fileBytes, fileSize(logURL(root)))
    }

    func testConfigureToleratesMissingFileAndCreatesDirectory() throws {
        let root = try makeTempDirectory("missing")
        let nested = root.appendingPathComponent("a/b/logs", isDirectory: true)
        let log = DiagLog()
        log.configure(logsRoot: nested)
        let empty = log.query(level: "all")
        XCTAssertTrue(empty.entries.isEmpty)
        XCTAssertEqual(empty.total, 0)
        XCTAssertEqual(empty.fileBytes, 0)
        XCTAssertEqual(empty.path, nested.appendingPathComponent(DiagLog.fileName).path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: nested.path))

        log.info(source: "app", target: "", "created on demand")
        XCTAssertTrue(FileManager.default.fileExists(atPath: logURL(nested).path))
        XCTAssertEqual(log.query(level: "all").entries.count, 1)
    }

    func testMessageAndTargetCaps() {
        let log = DiagLog()
        let longMessage = String(repeating: "m", count: 2500)
        let longTarget = String(repeating: "t", count: 200)
        log.warn(source: "app", target: longTarget, longMessage)
        let entry = log.query(level: "all").entries[0]
        XCTAssertEqual(entry.message.count, DiagLog.messageLimit)
        XCTAssertTrue(entry.message.hasSuffix("…"))
        XCTAssertEqual(entry.target.count, DiagLog.targetLimit)
        XCTAssertTrue(entry.target.hasSuffix("…"))
    }

    // MARK: - Rotation

    func testRotationAtFileLimit() throws {
        let root = try makeTempDirectory("rotation")
        let active = logURL(root)
        let rotated = root.appendingPathComponent(DiagLog.rotatedFileName, isDirectory: false)
        // Seed a file already at the 2 MiB limit (unparseable filler).
        try Data(repeating: 0x78, count: Int(DiagLog.fileLimit)).write(to: active)

        let log = DiagLog()
        log.configure(logsRoot: root)
        XCTAssertEqual(log.query(level: "all").fileBytes, Int64(DiagLog.fileLimit))

        log.info(source: "app", target: "rotate", "after limit")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rotated.path))
        XCTAssertEqual(fileSize(rotated), Int64(DiagLog.fileLimit))
        let content = try readLog(root)
        XCTAssertTrue(content.contains("after limit"))
        XCTAssertEqual(log.query(level: "all").fileBytes, Int64(content.utf8.count))
        XCTAssertLessThan(log.query(level: "all").fileBytes, Int64(DiagLog.fileLimit))
    }

    func testRotationWhenNextLineWouldOverflow() throws {
        let root = try makeTempDirectory("rotation-near")
        let active = logURL(root)
        let rotated = root.appendingPathComponent(DiagLog.rotatedFileName, isDirectory: false)
        let seeded = Int(DiagLog.fileLimit) - 10
        try Data(repeating: 0x78, count: seeded).write(to: active)

        let log = DiagLog()
        log.configure(logsRoot: root)
        log.warn(source: "app", target: "near", "this line overflows the limit")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rotated.path))
        XCTAssertEqual(fileSize(rotated), Int64(seeded))
        let content = try readLog(root)
        XCTAssertTrue(content.contains("this line overflows the limit"))
        XCTAssertEqual(log.query(level: "all").fileBytes, Int64(content.utf8.count))
    }

    // MARK: - Clear and export

    func testClearEmptiesRingAndRemovesFiles() throws {
        let root = try makeTempDirectory("clear")
        let log = DiagLog()
        log.configure(logsRoot: root)
        log.info(source: "app", target: "a", "one")
        log.warn(source: "app", target: "b", "two")
        let rotated = root.appendingPathComponent(DiagLog.rotatedFileName, isDirectory: false)
        try Data("old".utf8).write(to: rotated)
        XCTAssertTrue(FileManager.default.fileExists(atPath: logURL(root).path))

        log.clear()
        let result = log.query(level: "all")
        XCTAssertTrue(result.entries.isEmpty)
        XCTAssertEqual(result.total, 0)
        XCTAssertEqual(result.errors, 0)
        XCTAssertEqual(result.warnings, 0)
        XCTAssertEqual(result.fileBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: logURL(root).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: rotated.path))

        log.info(source: "app", target: "c", "three")
        XCTAssertTrue(FileManager.default.fileExists(atPath: logURL(root).path))
        XCTAssertEqual(log.query(level: "all").entries.count, 1)
    }

    func testExportTextNewestFirst() throws {
        let root = try makeTempDirectory("export")
        let log = DiagLog()
        log.configure(logsRoot: root)
        log.info(source: "app", target: "a", "first")
        log.warn(source: "downloads", target: "b", "second")
        log.error(source: "auth", target: "youtube", "third")
        log.debug(source: "app", target: "d", "fourth")

        let exported = log.exportText()
        XCTAssertFalse(exported.hasSuffix("\n"))
        let lines = exported.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        XCTAssertEqual(lines.count, 4)
        XCTAssertTrue(lines[0].hasSuffix(" [DEBUG] app d: fourth"))
        XCTAssertTrue(lines[1].hasSuffix(" [ERROR] auth youtube: third"))
        XCTAssertTrue(lines[2].hasSuffix(" [WARN] downloads b: second"))
        XCTAssertTrue(lines[3].hasSuffix(" [INFO] app a: first"))
    }

    // MARK: - Thread safety

    func testConcurrentLoggingIsSerialized() throws {
        let root = try makeTempDirectory("threads")
        let log = DiagLog()
        log.configure(logsRoot: root)
        let iterations = 100
        DispatchQueue.concurrentPerform(iterations: iterations) { index in
            let level: DiagLevel = index % 2 == 0 ? .info : .error
            log.log(level: level, source: "app", target: "t\(index)", message: "message \(index)")
        }
        let result = log.query(level: "all", limit: 2000)
        XCTAssertEqual(result.total, iterations)
        XCTAssertEqual(result.entries.count, iterations)
        XCTAssertEqual(result.errors, iterations / 2)
        XCTAssertEqual(result.warnings, 0)
        let content = try readLog(root)
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, iterations)

        let reloaded = DiagLog()
        reloaded.configure(logsRoot: root)
        XCTAssertEqual(reloaded.query(level: "all").total, iterations)
    }
}
