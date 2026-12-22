import Foundation
import GRDB
import Observation

/// Outcome of an import batch. `failures` holds one human-readable string per
/// failed file ("<filename>: <reason>"); a failure never aborts the batch.
struct ImportResult: Sendable, Equatable {
    var imported: Int
    var failures: [String]

    static let empty = ImportResult(imported: 0, failures: [])
}

/// Errors raised while importing a single file. Descriptions are user-facing
/// and end up in `ImportResult.failures`.
enum LocalImportError: LocalizedError {
    case destinationOutsideMusicRoot
    case copyFailed(String)
    case moveFailed(String)
    case databaseFailed(String)
    case tooManyCollisions

    var errorDescription: String? {
        switch self {
        case .destinationOutsideMusicRoot:
            return "destination is outside the music folder"
        case .copyFailed(let reason):
            return "copy failed: \(reason)"
        case .moveFailed(let reason):
            return "could not finalize file: \(reason)"
        case .databaseFailed(let reason):
            return "database error: \(reason)"
        case .tooManyCollisions:
            return "too many files with the same name"
        }
    }
}

/// Nonisolated import pipeline: stage-copy, AVFoundation scan, sanitized final
/// rename with deterministic collision suffix, cover extraction, and DB upsert.
/// Runs entirely off the main actor; the caller owns security-scoped access to
/// the source URLs for the whole duration of the call.
enum LocalImporter {

    /// Processes one user-picked URL: a single audio file, or a folder that is
    /// enumerated recursively. Never throws; per-file failures are returned as
    /// strings alongside the imported count.
    static func processSource(
        url: URL,
        db: AppDatabase,
        musicRoot: URL
    ) async -> (imported: Int, failures: [String]) {
        let fileManager = FileManager.default
        let displayName = url.lastPathComponent.isEmpty ? "Item" : url.lastPathComponent

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return (0, ["\(displayName): file not found"])
        }

        if isDirectory.boolValue {
            let files = LocalScanner.enumerateAudioFiles(in: url)
            if files.isEmpty {
                return (0, ["\(displayName): no supported audio files found"])
            }
            var imported = 0
            var failures: [String] = []
            for file in files {
                do {
                    _ = try await importFile(source: file, db: db, musicRoot: musicRoot)
                    imported += 1
                } catch {
                    failures.append("\(file.lastPathComponent): \(describe(error))")
                }
            }
            return (imported, failures)
        }

        guard LocalScanner.isAudioFile(url) else {
            return (0, ["\(displayName): unsupported file type"])
        }

        do {
            _ = try await importFile(source: url, db: db, musicRoot: musicRoot)
            return (1, [])
        } catch {
            return (0, ["\(displayName): \(describe(error))"])
        }
    }

    /// Copies one audio file into `musicRoot`, scans it, and upserts its row.
    ///
    /// Steps: copy to `musicRoot/.<uuid>.part`, scan the staged file with
    /// AVFoundation, rename to a sanitized non-colliding name inside
    /// `musicRoot`, extract artwork (best effort), then upsert the DB row. On
    /// any failure the staging file and/or final copy are removed.
    static func importFile(
        source: URL,
        db: AppDatabase,
        musicRoot: URL
    ) async throws -> Track {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: musicRoot, withIntermediateDirectories: true)

        // Never copy symlinks into the library: a link could point outside
        // musicRoot and would break the relative-path/containment invariants.
        if let sourceValues = try? source.resourceValues(forKeys: [.isSymbolicLinkKey]),
           sourceValues.isSymbolicLink == true {
            throw LocalImportError.copyFailed("symbolic links are not supported")
        }

        let fallbackTitle = source.deletingPathExtension().lastPathComponent

        // 1. Stage the copy under a hidden, unique name inside musicRoot.
        let stagedURL = musicRoot.appendingPathComponent(".\(UUID().uuidString.lowercased()).part", isDirectory: false)
        guard LocalPaths.isContained(stagedURL, in: musicRoot) else {
            throw LocalImportError.destinationOutsideMusicRoot
        }
        do {
            try fileManager.copyItem(at: source, to: stagedURL)
        } catch {
            throw LocalImportError.copyFailed(error.localizedDescription)
        }
        // Cleans up the staging file on every failure path; after a successful
        // rename this is a harmless no-op.
        defer { try? fileManager.removeItem(at: stagedURL) }
        LocalPaths.excludeFromBackup(stagedURL)

        // 2. Scan metadata from the staged copy. AVFoundation may not recognise
        // the `.part` extension, so the scanner falls back to the original
        // source (still inside the caller's security scope) if the staged scan
        // finds nothing.
        let scan = await LocalScanner.scan(
            primaryURL: stagedURL,
            fallbackURL: source,
            fallbackTitle: fallbackTitle
        )

        // 3. Rename to a sanitized, deterministic non-colliding name.
        let filename = LocalScanner.sanitizeFilename(source.lastPathComponent)
        let finalURL = try moveStagedFile(
            stagedURL: stagedURL,
            filename: filename,
            musicRoot: musicRoot,
            fileManager: fileManager
        )
        LocalPaths.excludeFromBackup(finalURL)

        // 4. Derive relative path / id; reject anything outside musicRoot.
        guard let relativePath = LocalPaths.relativePath(of: finalURL, under: musicRoot) else {
            try? fileManager.removeItem(at: finalURL)
            throw LocalImportError.destinationOutsideMusicRoot
        }

        let trackID = Track.localID(relativePath: relativePath)
        let thumbnailURL = writeCover(artwork: scan.artworkData, trackID: trackID)

        let values = try? finalURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        let fileSize = Int64(values?.fileSize ?? 0)

        let track = Track(
            id: trackID,
            title: scan.title,
            artists: scan.artists,
            artistID: nil,
            album: scan.album,
            albumID: nil,
            duration: scan.duration,
            thumbnailURL: thumbnailURL,
            rating: .none,
            trackNumber: scan.trackNumber,
            discNumber: scan.discNumber,
            source: .local,
            localPath: relativePath
        )

        // 5. Upsert; delete the final copy (and any cover we just wrote) if the
        // database rejects the row.
        do {
            try upsert(track, mtime: mtime, fileSize: fileSize, db: db)
        } catch {
            try? fileManager.removeItem(at: finalURL)
            if thumbnailURL != nil {
                let coverURL = LocalPaths.coversRoot.appendingPathComponent(
                    LocalScanner.coverFilename(forTrackID: trackID),
                    isDirectory: false
                )
                try? fileManager.removeItem(at: coverURL)
            }
            throw LocalImportError.databaseFailed(error.localizedDescription)
        }

        return track
    }

    // MARK: - Steps

    /// Moves the staged file to its final name inside `musicRoot`.
    /// Collisions use the deterministic suffix `"name (2).ext"`, `"name (3).ext"`,
    /// etc. Every candidate is verified to be contained in `musicRoot`.
    private static func moveStagedFile(
        stagedURL: URL,
        filename: String,
        musicRoot: URL,
        fileManager: FileManager
    ) throws -> URL {
        let nsName = filename as NSString
        let ext = nsName.pathExtension
        let base = ext.isEmpty ? filename : nsName.deletingPathExtension

        var counter = 1
        while counter <= 10_000 {
            let candidateName: String
            if counter == 1 {
                candidateName = filename
            } else if ext.isEmpty {
                candidateName = "\(base) (\(counter))"
            } else {
                candidateName = "\(base) (\(counter)).\(ext)"
            }

            let candidateURL = musicRoot.appendingPathComponent(candidateName, isDirectory: false)
            guard LocalPaths.isContained(candidateURL, in: musicRoot) else {
                throw LocalImportError.destinationOutsideMusicRoot
            }

            if fileManager.fileExists(atPath: candidateURL.path) {
                counter += 1
                continue
            }

            do {
                try fileManager.moveItem(at: stagedURL, to: candidateURL)
                return candidateURL
            } catch {
                // A concurrent import may have claimed the name between the
                // existence check and the move; try the next suffix. Any other
                // failure is reported.
                if fileManager.fileExists(atPath: candidateURL.path) {
                    counter += 1
                    continue
                }
                throw LocalImportError.moveFailed(error.localizedDescription)
            }
        }
        throw LocalImportError.tooManyCollisions
    }

    /// Writes embedded artwork to `dataRoot/Covers/<sha256(trackID)>.jpg` and
    /// returns the file URL string. Best effort: returns `nil` when there is no
    /// artwork or the write fails.
    private static func writeCover(artwork: Data?, trackID: String) -> String? {
        guard let artwork, !artwork.isEmpty else { return nil }
        let fileManager = FileManager.default
        let coversRoot = LocalPaths.coversRoot
        do {
            try fileManager.createDirectory(at: coversRoot, withIntermediateDirectories: true)
            let coverURL = coversRoot.appendingPathComponent(
                LocalScanner.coverFilename(forTrackID: trackID),
                isDirectory: false
            )
            try artwork.write(to: coverURL, options: .atomic)
            LocalPaths.excludeFromBackup(coverURL)
            return coverURL.absoluteString
        } catch {
            return nil
        }
    }

    /// Upserts the row keyed by `path`. On conflict the existing `rating` is
    /// deliberately preserved (re-importing the same path must not reset a
    /// user's like/dislike).
    private static func upsert(_ track: Track, mtime: Double, fileSize: Int64, db: AppDatabase) throws {
        let artistsData = try JSONEncoder().encode(track.artists)
        let artistsJSON = String(data: artistsData, encoding: .utf8) ?? "[]"
        let path = track.localPath ?? Track.relativePath(fromLocalID: track.id) ?? ""

        let sql = """
            INSERT INTO local_tracks (
                id, path, title, artists_json, artist_id, album, album_id,
                duration, thumbnail_url, rating, track_no, disc_no, mtime, file_size
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(path) DO UPDATE SET
                id = excluded.id,
                title = excluded.title,
                artists_json = excluded.artists_json,
                artist_id = excluded.artist_id,
                album = excluded.album,
                album_id = excluded.album_id,
                duration = excluded.duration,
                thumbnail_url = excluded.thumbnail_url,
                track_no = excluded.track_no,
                disc_no = excluded.disc_no,
                mtime = excluded.mtime,
                file_size = excluded.file_size
            """

        try db.dbQueue.write { database in
            try database.execute(sql: sql, arguments: [
                track.id,
                path,
                track.title,
                artistsJSON,
                track.artistID,
                track.album,
                track.albumID,
                track.duration,
                track.thumbnailURL,
                track.rating.rawValue,
                track.trackNumber,
                track.discNumber,
                mtime,
                fileSize
            ])
        }
    }

    private static func describe(_ error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return description
        }
        return (error as NSError).localizedDescription
    }
}

/// Observable library of imported local tracks, backed by SQLite
/// (`local_tracks`) and the files under `musicRoot`.
///
/// `reload()` reconciles the database with the filesystem (rows whose files
/// vanished are deleted). `importURLs(_:)` copies, scans, and upserts files off
/// the main actor and only mutates observable state on the main actor.
@MainActor
@Observable
final class LibraryStore {

    private(set) var tracks: [Track] = []
    private(set) var isImporting: Bool = false

    private let db: AppDatabase
    private let settings: SettingsStore
    private let musicRoot: URL

    init(db: AppDatabase, settings: SettingsStore, musicRoot: URL = LocalPaths.musicRoot) {
        self.db = db
        self.settings = settings
        self.musicRoot = musicRoot.standardizedFileURL
    }

    // MARK: - Loading

    /// Loads all local tracks ordered by title (case-insensitive) then id, and
    /// deletes rows whose file no longer exists under `musicRoot`. Also sweeps
    /// leftover `.<uuid>.part` staging copies from interrupted imports.
    func reload() throws {
        let musicRoot = self.musicRoot
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: musicRoot.path) {
            try? fileManager.createDirectory(at: musicRoot, withIntermediateDirectories: true)
        }
        Self.sweepStaleStagingFiles(in: musicRoot, fileManager: fileManager)

        let loaded: [Track] = try db.dbQueue.write { database in
            let rows = try Row.fetchAll(database, sql: """
                SELECT id, path, title, artists_json, artist_id, album, album_id,
                       duration, thumbnail_url, rating, track_no, disc_no
                FROM local_tracks
                ORDER BY title COLLATE NOCASE ASC, id ASC
                """)

            var result: [Track] = []
            result.reserveCapacity(rows.count)
            var missingIDs: [String] = []

            for row in rows {
                let relativePath: String = row["path"]
                let id: String = row["id"]
                if let fileURL = LocalPaths.resolve(relativePath: relativePath, under: musicRoot),
                   FileManager.default.fileExists(atPath: fileURL.path) {
                    result.append(Self.track(from: row))
                } else {
                    missingIDs.append(id)
                }
            }

            for id in missingIDs {
                try database.execute(sql: "DELETE FROM local_tracks WHERE id = ?", arguments: [id])
            }

            return result
        }

        self.tracks = loaded
    }

    // MARK: - Import

    /// Imports the given file or folder URLs. Security-scoped access is held
    /// for each URL's entire processing lifetime, including awaits. Copy, scan,
    /// and DB upsert run off the main actor. Per-file errors are collected in
    /// `ImportResult.failures` and never abort the batch.
    @discardableResult
    func importURLs(_ urls: [URL]) async -> ImportResult {
        isImporting = true
        defer { isImporting = false }

        guard !urls.isEmpty else {
            return .empty
        }

        let musicRoot = self.musicRoot
        do {
            try FileManager.default.createDirectory(at: musicRoot, withIntermediateDirectories: true)
        } catch {
            return ImportResult(imported: 0, failures: ["Music folder: \(error.localizedDescription)"])
        }

        var imported = 0
        var failures: [String] = []

        for url in urls {
            // Files-picker URLs are security scoped. Hold access until this
            // URL (file or folder tree) has been fully processed.
            let didStart = url.startAccessingSecurityScopedResource()
            defer {
                if didStart {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            let outcome = await LocalImporter.processSource(url: url, db: db, musicRoot: musicRoot)
            imported += outcome.imported
            failures.append(contentsOf: outcome.failures)
        }

        if imported > 0 {
            do {
                try reload()
            } catch {
                failures.append("Library reload: \(error.localizedDescription)")
            }
        }

        return ImportResult(imported: imported, failures: failures)
    }

    // MARK: - Delete

    /// Deletes the track's file under `musicRoot` (if present), its extracted
    /// cover, and its database row. Idempotent: deleting an already-deleted
    /// track is a no-op apart from reloading `tracks`.
    func delete(_ track: Track) throws {
        let fileManager = FileManager.default
        let musicRoot = self.musicRoot
        let localPath = track.localPath ?? Track.relativePath(fromLocalID: track.id)

        if track.source == .local, let localPath {
            if let fileURL = LocalPaths.resolve(relativePath: localPath, under: musicRoot),
               fileManager.fileExists(atPath: fileURL.path) {
                do {
                    try fileManager.removeItem(at: fileURL)
                } catch {
                    // Tolerate a file that vanished concurrently; propagate any
                    // real removal failure so the row is kept in sync.
                    if fileManager.fileExists(atPath: fileURL.path) {
                        throw error
                    }
                }
            }
            let coverURL = LocalPaths.coversRoot.appendingPathComponent(
                LocalScanner.coverFilename(forTrackID: track.id),
                isDirectory: false
            )
            if fileManager.fileExists(atPath: coverURL.path) {
                try? fileManager.removeItem(at: coverURL)
            }
        }

        try db.dbQueue.write { database in
            try database.execute(sql: "DELETE FROM local_tracks WHERE id = ?", arguments: [track.id])
            if let localPath {
                try database.execute(sql: "DELETE FROM local_tracks WHERE path = ?", arguments: [localPath])
            }
        }

        try reload()
    }

    // MARK: - Row decoding

    /// Best-effort removal of abandoned staging files (`.<uuid>.part`) directly
    /// under `musicRoot`, left behind when an import was killed mid-copy. Only
    /// regular files with that exact dot-prefixed, `.part`-suffixed name are
    /// touched; anything else in the folder is left alone.
    private nonisolated static func sweepStaleStagingFiles(in musicRoot: URL, fileManager: FileManager) {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: musicRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else {
            return
        }
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix("."), name.hasSuffix(".part"), name.count > 5 else {
                continue
            }
            guard let values = try? entry.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true else {
                continue
            }
            try? fileManager.removeItem(at: entry)
        }
    }

    private nonisolated static func track(from row: Row) -> Track {
        let id: String = row["id"]
        let path: String = row["path"]
        let title: String = row["title"]
        let artistsJSON: String = row["artists_json"]
        let artistID: String? = row["artist_id"]
        let album: String = row["album"]
        let albumID: String? = row["album_id"]
        let duration: Double = row["duration"]
        let thumbnailURL: String? = row["thumbnail_url"]
        let ratingRaw: String = row["rating"]
        let trackNumber: Int? = row["track_no"]
        let discNumber: Int? = row["disc_no"]

        return Track(
            id: id,
            title: title,
            artists: decodeArtists(artistsJSON),
            artistID: artistID,
            album: album,
            albumID: albumID,
            duration: duration,
            thumbnailURL: thumbnailURL,
            rating: Rating(rawValue: ratingRaw) ?? .none,
            trackNumber: trackNumber,
            discNumber: discNumber,
            source: .local,
            localPath: path
        )
    }

    private nonisolated static func decodeArtists(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let artists = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return artists
    }
}
