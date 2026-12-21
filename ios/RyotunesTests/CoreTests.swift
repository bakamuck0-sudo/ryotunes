import AVFoundation
import XCTest
@testable import Ryotunes

final class CoreTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDirectory(_ label: String = "core") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ryotunes-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @MainActor
    private func makeLibrary(
        tempRoot: URL
    ) throws -> (db: AppDatabase, settings: SettingsStore, library: LibraryStore, musicRoot: URL) {
        let dbURL = tempRoot.appendingPathComponent("ryotunes.sqlite")
        let db = try AppDatabase.open(path: dbURL.path)
        let settings = SettingsStore(db: db)
        let musicRoot = tempRoot.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicRoot, withIntermediateDirectories: true)
        let library = LibraryStore(db: db, settings: settings, musicRoot: musicRoot)
        return (db, settings, library, musicRoot)
    }

    /// Writes a small 16-bit PCM sine-wave WAV using only AVAudioFile /
    /// AVAudioPCMBuffer, so it works in the simulator with no audio hardware.
    private func writeTestWAV(to url: URL, duration: Double = 0.25, sampleRate: Double = 44100) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let format = file.processingFormat
        let frameCount = AVAudioFrameCount(max(1, Int(sampleRate * duration)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw NSError(
                domain: "CoreTests",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Could not allocate audio buffer"]
            )
        }
        buffer.frameLength = frameCount
        if let channels = buffer.floatChannelData {
            let channelCount = Int(format.channelCount)
            for channel in 0..<channelCount {
                let samples = channels[channel]
                for frame in 0..<Int(frameCount) {
                    let phase = Float(frame) * 2 * Float.pi * 440 / Float(sampleRate)
                    samples[frame] = sinf(phase) * 0.1
                }
            }
        }
        try file.write(from: buffer)
    }

    // MARK: - Database and settings

    func testMigrationCreatesTablesAndSettingsRoundtrip() throws {
        let root = try makeTempDirectory("migration")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try AppDatabase.open(path: root.appendingPathComponent("ryotunes.sqlite").path)

        let tables = try db.dbQueue.read { database in
            try String.fetchAll(database, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        for table in ["settings", "local_tracks", "plays", "local_playlists", "local_playlist_tracks"] {
            XCTAssertTrue(tables.contains(table), "missing table \(table)")
        }

        let indexes = try db.dbQueue.read { database in
            try String.fetchAll(database, sql: "SELECT name FROM sqlite_master WHERE type = 'index'")
        }
        for index in ["local_tracks_title", "plays_played_at", "local_playlist_tracks_position"] {
            XCTAssertTrue(indexes.contains(index), "missing index \(index)")
        }

        // Re-running migrations is a no-op.
        XCTAssertNoThrow(try db.migrate())

        let settings = SettingsStore(db: db)
        XCTAssertNil(settings.string("volume"))
        XCTAssertNil(settings.int("volume"))
        XCTAssertNil(settings.bool("autoplay"))

        try settings.set("80", for: "volume")
        XCTAssertEqual(settings.string("volume"), "80")
        XCTAssertEqual(settings.int("volume"), 80)
        try settings.set("90", for: "volume")
        XCTAssertEqual(settings.int("volume"), 90)

        try settings.set("true", for: "autoplay")
        XCTAssertEqual(settings.bool("autoplay"), true)
        try settings.set("false", for: "autoplay")
        XCTAssertEqual(settings.bool("autoplay"), false)
        try settings.setBool(true, for: "prevent_duplicates")
        XCTAssertEqual(settings.bool("prevent_duplicates"), true)
        try settings.setInt(42, for: "queue_index")
        XCTAssertEqual(settings.int("queue_index"), 42)

        // nil deletes the row.
        try settings.set(nil, for: "volume")
        XCTAssertNil(settings.string("volume"))
        XCTAssertNil(settings.int("volume"))
        // Deleting a missing key is a no-op.
        try settings.set(nil, for: "never_written")

        // Invalid stored values read as nil.
        try settings.set("not-a-number", for: "volume")
        XCTAssertEqual(settings.string("volume"), "not-a-number")
        XCTAssertNil(settings.int("volume"))
        try settings.set("maybe", for: "autoplay")
        XCTAssertNil(settings.bool("autoplay"))

        // In-memory database applies the same schema.
        let memoryDB = try AppDatabase.inMemory()
        let memorySettings = SettingsStore(db: memoryDB)
        XCTAssertNil(memorySettings.string("volume"))
        try memorySettings.set("55", for: "volume")
        XCTAssertEqual(memorySettings.int("volume"), 55)
    }

    // MARK: - Import

    @MainActor
    func testImportWAVCopiesScansAndPersists() async throws {
        let root = try makeTempDirectory("import")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeLibrary(tempRoot: root)

        let sourceDir = root.appendingPathComponent("Source", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let source = sourceDir.appendingPathComponent("Test Song.wav")
        try writeTestWAV(to: source)

        let result = await env.library.importURLs([source])
        XCTAssertEqual(result.imported, 1)
        XCTAssertTrue(result.failures.isEmpty, "unexpected failures: \(result.failures)")
        XCTAssertFalse(env.library.isImporting)
        XCTAssertEqual(env.library.tracks.count, 1)

        let track = try XCTUnwrap(env.library.tracks.first)
        XCTAssertEqual(track.title, "Test Song")
        XCTAssertEqual(track.artists, ["Unknown Artist"])
        XCTAssertEqual(track.album, "Unknown Album")
        XCTAssertEqual(track.source, .local)
        XCTAssertEqual(track.rating, .none)
        XCTAssertTrue(track.id.hasPrefix("LOCAL:"))
        XCTAssertEqual(track.id, "LOCAL:Test Song.wav")
        XCTAssertEqual(track.localPath, "Test Song.wav")
        XCTAssertNil(track.trackNumber)
        XCTAssertNil(track.discNumber)
        XCTAssertNil(track.thumbnailURL)
        XCTAssertGreaterThan(track.duration, 0.05)

        let importedURL = env.musicRoot.appendingPathComponent("Test Song.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: importedURL.path))
        // The original picked file is left untouched.
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))

        // No staging leftovers under Music/.
        let hiddenLeftovers = try FileManager.default.contentsOfDirectory(atPath: env.musicRoot.path)
            .filter { $0.hasPrefix(".") }
        XCTAssertTrue(hiddenLeftovers.isEmpty, "unexpected hidden files: \(hiddenLeftovers)")

        // mtime and file size are recorded.
        let storedMtime = try await env.db.dbQueue.read { database in
            try Double.fetchOne(database, sql: "SELECT mtime FROM local_tracks WHERE id = ?", arguments: [track.id])
        }
        let storedSize = try await env.db.dbQueue.read { database in
            try Int.fetchOne(database, sql: "SELECT file_size FROM local_tracks WHERE id = ?", arguments: [track.id])
        }
        let mtime = try XCTUnwrap(storedMtime)
        let size = try XCTUnwrap(storedSize)
        XCTAssertGreaterThan(mtime, 0)
        XCTAssertGreaterThan(size, 0)

        // Reload through a fresh store backed by the same database and folder.
        let second = LibraryStore(db: env.db, settings: env.settings, musicRoot: env.musicRoot)
        try second.reload()
        XCTAssertEqual(second.tracks.count, 1)
        XCTAssertEqual(second.tracks.first?.id, track.id)
        XCTAssertEqual(second.tracks.first?.title, "Test Song")
        XCTAssertEqual(second.tracks.first?.duration ?? 0, track.duration, accuracy: 0.0001)
        XCTAssertEqual(second.tracks.first?.localPath, "Test Song.wav")
    }

    @MainActor
    func testImportNonexistentURLReportsFailure() async throws {
        let root = try makeTempDirectory("missing")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeLibrary(tempRoot: root)

        let missing = root.appendingPathComponent("Does Not Exist.wav")
        let result = await env.library.importURLs([missing])
        XCTAssertEqual(result.imported, 0)
        XCTAssertFalse(result.failures.isEmpty)
        XCTAssertTrue(result.failures.contains { $0.contains("Does Not Exist.wav") })
        XCTAssertTrue(env.library.tracks.isEmpty)
        XCTAssertFalse(env.library.isImporting)
    }

    @MainActor
    func testImportUnsupportedFileReportsFailureAndContinues() async throws {
        let root = try makeTempDirectory("mixed")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeLibrary(tempRoot: root)

        let unsupported = root.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: unsupported)
        let missing = root.appendingPathComponent("Missing.wav")
        let wav = root.appendingPathComponent("Good.wav")
        try writeTestWAV(to: wav)

        let result = await env.library.importURLs([unsupported, missing, wav])
        XCTAssertEqual(result.imported, 1)
        XCTAssertEqual(result.failures.count, 2)
        XCTAssertTrue(result.failures.contains { $0.contains("notes.txt") })
        XCTAssertTrue(result.failures.contains { $0.contains("Missing.wav") })
        XCTAssertEqual(env.library.tracks.count, 1)
        XCTAssertEqual(env.library.tracks.first?.title, "Good")
    }

    @MainActor
    func testImportNameCollisionAddsDeterministicSuffix() async throws {
        let root = try makeTempDirectory("collision")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeLibrary(tempRoot: root)

        let dirA = root.appendingPathComponent("A", isDirectory: true)
        let dirB = root.appendingPathComponent("B", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let first = dirA.appendingPathComponent("Same.wav")
        let second = dirB.appendingPathComponent("Same.wav")
        try writeTestWAV(to: first)
        try writeTestWAV(to: second)

        let result = await env.library.importURLs([first, second])
        XCTAssertEqual(result.imported, 2)
        XCTAssertTrue(result.failures.isEmpty, "unexpected failures: \(result.failures)")
        XCTAssertEqual(env.library.tracks.count, 2)

        let localPaths = Set(env.library.tracks.compactMap { $0.localPath })
        XCTAssertEqual(localPaths, ["Same.wav", "Same (2).wav"])
        for track in env.library.tracks {
            let localPath = try XCTUnwrap(track.localPath)
            XCTAssertEqual(track.id, "LOCAL:\(localPath)")
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: env.musicRoot.appendingPathComponent(localPath).path
            ))
        }
    }

    @MainActor
    func testImportFolderRecursivelySkipsNonAudioAndDotfiles() async throws {
        let root = try makeTempDirectory("folder")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeLibrary(tempRoot: root)

        let folder = root.appendingPathComponent("Picked", isDirectory: true)
        let nested = folder.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try writeTestWAV(to: nested.appendingPathComponent("Nested.wav"))
        try Data("not audio".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        try writeTestWAV(to: folder.appendingPathComponent(".hidden.wav"))
        try writeTestWAV(to: nested.appendingPathComponent(".hidden2.wav"))

        let result = await env.library.importURLs([folder])
        XCTAssertEqual(result.imported, 1)
        XCTAssertTrue(result.failures.isEmpty, "unexpected failures: \(result.failures)")
        XCTAssertEqual(env.library.tracks.count, 1)
        let track = try XCTUnwrap(env.library.tracks.first)
        XCTAssertEqual(track.title, "Nested")
        XCTAssertEqual(track.localPath, "Nested.wav")
        XCTAssertEqual(track.id, "LOCAL:Nested.wav")
    }

    // MARK: - Delete

    @MainActor
    func testDeleteRemovesFileAndRow() async throws {
        let root = try makeTempDirectory("delete")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeLibrary(tempRoot: root)

        let source = root.appendingPathComponent("Gone.wav")
        try writeTestWAV(to: source)
        let result = await env.library.importURLs([source])
        XCTAssertEqual(result.imported, 1)

        let track = try XCTUnwrap(env.library.tracks.first)
        let localPath = try XCTUnwrap(track.localPath)
        let storedURL = env.musicRoot.appendingPathComponent(localPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storedURL.path))

        try env.library.delete(track)
        XCTAssertTrue(env.library.tracks.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storedURL.path))

        let remainingRows = try await env.db.dbQueue.read { database in
            try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM local_tracks") ?? -1
        }
        XCTAssertEqual(remainingRows, 0)

        // Deleting again is a harmless no-op.
        XCTAssertNoThrow(try env.library.delete(track))
        XCTAssertTrue(env.library.tracks.isEmpty)
    }

    // MARK: - Reload

    @MainActor
    func testReloadPreservesFullTrackFields() async throws {
        let root = try makeTempDirectory("lossless")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeLibrary(tempRoot: root)

        let source = root.appendingPathComponent("Lossless.wav")
        try writeTestWAV(to: source)
        let result = await env.library.importURLs([source])
        XCTAssertEqual(result.imported, 1)
        let imported = try XCTUnwrap(env.library.tracks.first)
        let localPath = try XCTUnwrap(imported.localPath)

        try await env.db.dbQueue.write { database in
            try database.execute(
                sql: """
                    UPDATE local_tracks
                    SET title = ?, artists_json = ?, artist_id = ?, album = ?,
                        album_id = ?, thumbnail_url = ?, rating = ?, track_no = ?,
                        disc_no = ?
                    WHERE id = ?
                    """,
                arguments: [
                    "Edited Title",
                    "[\"Artist One\",\"Artist Two\"]",
                    "artist-1",
                    "Edited Album",
                    "album-1",
                    "file:///tmp/cover.jpg",
                    "liked",
                    7,
                    2,
                    imported.id
                ]
            )
        }

        let reloaded = LibraryStore(db: env.db, settings: env.settings, musicRoot: env.musicRoot)
        try reloaded.reload()
        XCTAssertEqual(reloaded.tracks.count, 1)
        let track = try XCTUnwrap(reloaded.tracks.first)

        XCTAssertEqual(track.id, imported.id)
        XCTAssertEqual(track.title, "Edited Title")
        XCTAssertEqual(track.artists, ["Artist One", "Artist Two"])
        XCTAssertEqual(track.artistID, "artist-1")
        XCTAssertEqual(track.album, "Edited Album")
        XCTAssertEqual(track.albumID, "album-1")
        XCTAssertEqual(track.thumbnailURL, "file:///tmp/cover.jpg")
        XCTAssertEqual(track.rating, .liked)
        XCTAssertEqual(track.trackNumber, 7)
        XCTAssertEqual(track.discNumber, 2)
        XCTAssertEqual(track.source, .local)
        XCTAssertEqual(track.localPath, localPath)
        XCTAssertEqual(track.duration, imported.duration, accuracy: 0.0001)

        // Disliked also round-trips.
        try await env.db.dbQueue.write { database in
            try database.execute(
                sql: "UPDATE local_tracks SET rating = ? WHERE id = ?",
                arguments: ["disliked", imported.id]
            )
        }
        try reloaded.reload()
        XCTAssertEqual(reloaded.tracks.first?.rating, .disliked)
    }

    @MainActor
    func testReloadDropsRowsForMissingFiles() async throws {
        let root = try makeTempDirectory("reconcile")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeLibrary(tempRoot: root)

        let source = root.appendingPathComponent("Vanishing.wav")
        try writeTestWAV(to: source)
        let result = await env.library.importURLs([source])
        XCTAssertEqual(result.imported, 1)
        let track = try XCTUnwrap(env.library.tracks.first)
        let localPath = try XCTUnwrap(track.localPath)
        let storedURL = env.musicRoot.appendingPathComponent(localPath)

        try FileManager.default.removeItem(at: storedURL)
        try env.library.reload()

        XCTAssertTrue(env.library.tracks.isEmpty)
        let remainingRows = try await env.db.dbQueue.read { database in
            try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM local_tracks") ?? -1
        }
        XCTAssertEqual(remainingRows, 0)
    }

    // MARK: - Sanitisation and path containment

    func testSanitizeFilename() {
        XCTAssertEqual(LocalScanner.sanitizeFilename("Test Song.wav"), "Test Song.wav")
        XCTAssertEqual(LocalScanner.sanitizeFilename("folder/sub/song.mp3"), "song.mp3")
        XCTAssertEqual(LocalScanner.sanitizeFilename("  ..weird:name\u{0}\n.wav  "), "weirdname.wav")
        XCTAssertEqual(LocalScanner.sanitizeFilename("..."), "Untitled")
        XCTAssertEqual(LocalScanner.sanitizeFilename(""), "Untitled")
        XCTAssertEqual(LocalScanner.sanitizeFilename("Song .wav"), "Song.wav")
        // NFC normalisation: decomposed "Cafe\u{301}" becomes "Caf\u{00E9}".
        XCTAssertEqual(LocalScanner.sanitizeFilename("Cafe\u{301}.wav"), "Caf\u{00E9}.wav")
        // Long base names are capped while keeping the extension.
        let longName = String(repeating: "a", count: 200) + ".mp3"
        let sanitized = LocalScanner.sanitizeFilename(longName)
        XCTAssertTrue(sanitized.hasSuffix(".mp3"))
        XCTAssertLessThanOrEqual((sanitized as NSString).deletingPathExtension.count, 120)
    }

    func testTrackHelpersAndScannerParsing() {
        XCTAssertEqual(Track.localID(relativePath: "Album/01 Song.m4a"), "LOCAL:Album/01 Song.m4a")
        XCTAssertEqual(Track.relativePath(fromLocalID: "LOCAL:Album/01 Song.m4a"), "Album/01 Song.m4a")
        XCTAssertNil(Track.relativePath(fromLocalID: "dQw4w9WgXcQ"))
        XCTAssertNil(Track.relativePath(fromLocalID: "LOCAL:"))

        XCTAssertEqual(LocalScanner.leadingInteger("3/12"), 3)
        XCTAssertEqual(LocalScanner.leadingInteger(" 7 "), 7)
        XCTAssertNil(LocalScanner.leadingInteger("0/12"))
        XCTAssertNil(LocalScanner.leadingInteger("A/1"))
        XCTAssertNil(LocalScanner.leadingInteger(""))

        // Cover name is the SHA-256 of the track id plus .jpg (64 hex chars).
        let coverName = LocalScanner.coverFilename(forTrackID: "LOCAL:Song.wav")
        XCTAssertTrue(coverName.hasSuffix(".jpg"))
        XCTAssertEqual((coverName as NSString).deletingPathExtension.count, 64)
        XCTAssertEqual(coverName, coverName.lowercased())
    }

    func testLocalPathsContainment() throws {
        let root = try makeTempDirectory("containment")
        defer { try? FileManager.default.removeItem(at: root) }
        let music = root.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)

        XCTAssertTrue(LocalPaths.isContained(music.appendingPathComponent("a.wav"), in: music))
        XCTAssertTrue(LocalPaths.isContained(music.appendingPathComponent("Sub/a.wav"), in: music))
        XCTAssertFalse(LocalPaths.isContained(music.appendingPathComponent("../escape.wav"), in: music))
        XCTAssertFalse(LocalPaths.isContained(root.appendingPathComponent("Music2/a.wav"), in: music))

        XCTAssertEqual(LocalPaths.relativePath(of: music.appendingPathComponent("Sub/a.wav"), under: music), "Sub/a.wav")
        XCTAssertNil(LocalPaths.relativePath(of: root.appendingPathComponent("Other/a.wav"), under: music))

        XCTAssertNotNil(LocalPaths.resolve(relativePath: "Sub/a.wav", under: music))
        XCTAssertNil(LocalPaths.resolve(relativePath: "../escape.wav", under: music))
        XCTAssertNil(LocalPaths.resolve(relativePath: "/etc/passwd", under: music))

        // A symlink inside Music pointing outside must not be treated as contained.
        let outside = root.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data([0]).write(to: outside.appendingPathComponent("a.wav"))
        let link = music.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertFalse(LocalPaths.isContained(link.appendingPathComponent("a.wav"), in: music))
        XCTAssertNil(LocalPaths.resolve(relativePath: "link/a.wav", under: music))
    }
}
