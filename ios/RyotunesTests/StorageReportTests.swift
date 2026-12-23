import Foundation
import XCTest
@testable import Ryotunes

/// Pass 10 storage reporting tests (`StorageReport` byte walks and counts).
final class StorageReportTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDirectory(_ label: String = "storage") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ryotunes-storage-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    private func writeFile(_ bytes: Int, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(repeating: 0x61, count: bytes).write(to: url)
    }

    private func fileSize(_ url: URL) -> Int64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else {
            return 0
        }
        return size.int64Value
    }

    // MARK: - Usage

    func testUsageSumsRecursiveFileSizesAndDatabase() throws {
        let root = try makeTempDirectory("usage")

        let music = root.appendingPathComponent("Music", isDirectory: true)
        try writeFile(100, to: music.appendingPathComponent("a.mp3"))
        try writeFile(250, to: music.appendingPathComponent("sub/b.mp3"))

        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        try writeFile(500, to: downloads.appendingPathComponent("d.m4a"))
        try writeFile(50, to: downloads.appendingPathComponent(".staging/p.part"))

        let covers = root.appendingPathComponent("Covers", isDirectory: true)

        let logs = root.appendingPathComponent("logs", isDirectory: true)
        try writeFile(300, to: logs.appendingPathComponent("ryotunes.log"))
        try writeFile(200, to: logs.appendingPathComponent("ryotunes.log.1"))

        let dbDir = root.appendingPathComponent("db", isDirectory: true)
        try FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true)
        let dbURL = dbDir.appendingPathComponent("ryotunes.sqlite")
        let db = try AppDatabase.open(path: dbURL.path)

        let usage = StorageReport.usage(
            db: db,
            musicRoot: music,
            downloadsRoot: downloads,
            coversRoot: covers,
            logsRoot: logs
        )
        XCTAssertEqual(usage.musicBytes, 350)
        XCTAssertEqual(usage.downloadsBytes, 550)
        XCTAssertEqual(usage.coversBytes, 0)
        XCTAssertEqual(usage.logsBytes, 500)

        let expectedDatabase = fileSize(dbURL)
            + fileSize(URL(fileURLWithPath: dbURL.path + "-wal"))
            + fileSize(URL(fileURLWithPath: dbURL.path + "-shm"))
        XCTAssertGreaterThan(expectedDatabase, 0)
        XCTAssertEqual(usage.databaseBytes, expectedDatabase)
        XCTAssertEqual(usage.totalBytes, Int64(350 + 550 + 0 + 500) + expectedDatabase)
    }

    func testUsageSkipsMissingDirectories() throws {
        let root = try makeTempDirectory("missing")
        let dbURL = root.appendingPathComponent("ryotunes.sqlite")
        let db = try AppDatabase.open(path: dbURL.path)
        let missing = root.appendingPathComponent("does-not-exist", isDirectory: true)

        let usage = StorageReport.usage(
            db: db,
            musicRoot: missing,
            downloadsRoot: missing,
            coversRoot: missing,
            logsRoot: missing
        )
        XCTAssertEqual(usage.musicBytes, 0)
        XCTAssertEqual(usage.downloadsBytes, 0)
        XCTAssertEqual(usage.coversBytes, 0)
        XCTAssertEqual(usage.logsBytes, 0)
        XCTAssertGreaterThan(usage.databaseBytes, 0)
        XCTAssertEqual(usage.totalBytes, usage.databaseBytes)
    }

    func testDatabaseBytesIncludeWALAndSHMSiblings() throws {
        let root = try makeTempDirectory("siblings")
        let dbURL = root.appendingPathComponent("ryotunes.sqlite")
        let db = try AppDatabase.open(path: dbURL.path)
        let settings = SettingsStore(db: db)
        try settings.set("value", for: "storage_report_test")

        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let shmURL = URL(fileURLWithPath: dbURL.path + "-shm")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: walURL.path))
        XCTAssertGreaterThan(fileSize(walURL), 0)

        let missing = root.appendingPathComponent("missing", isDirectory: true)
        let usage = StorageReport.usage(
            db: db,
            musicRoot: missing,
            downloadsRoot: missing,
            coversRoot: missing,
            logsRoot: missing
        )
        let expected = fileSize(dbURL) + fileSize(walURL) + fileSize(shmURL)
        XCTAssertGreaterThan(expected, fileSize(dbURL))
        XCTAssertEqual(usage.databaseBytes, expected)
    }

    // MARK: - Counts

    func testCountsEmptyDatabase() throws {
        let db = try AppDatabase.inMemory()
        let counts = StorageReport.counts(db: db)
        XCTAssertEqual(counts, StorageCounts(songs: 0, downloads: 0, plays: 0, playlists: 0))
    }

    func testCountsReportsTableRows() throws {
        let db = try AppDatabase.inMemory()
        try db.dbQueue.write { database in
            for index in 0..<2 {
                try database.execute(
                    sql: """
                        INSERT INTO local_tracks
                            (id, path, title, artists_json, album, duration, mtime)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        "LOCAL:\(index).mp3",
                        "\(index).mp3",
                        "Song \(index)",
                        "[\"Artist\"]",
                        "Album",
                        120.0,
                        1.0
                    ]
                )
            }
            for index in 0..<3 {
                let codec: String? = nil
                try database.execute(
                    sql: """
                        INSERT INTO downloads
                            (track_id, track_json, file_path, file_size, codec, created_at)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                    arguments: ["t:\(index)", "{}", "\(index).m4a", 10, codec, 1]
                )
            }
            for index in 0..<4 {
                try database.execute(
                    sql: "INSERT INTO plays (track_id, played_at, song_json) VALUES (?, ?, ?)",
                    arguments: ["t:\(index)", 1_000 + index, "{}"]
                )
            }
            try database.execute(
                sql: "INSERT INTO local_playlists (id, title, created_at, updated_at) VALUES (?, ?, ?, ?)",
                arguments: ["playlist-1", "Mix", 1, 1]
            )
        }

        let counts = StorageReport.counts(db: db)
        XCTAssertEqual(counts, StorageCounts(songs: 2, downloads: 3, plays: 4, playlists: 1))
    }
}
