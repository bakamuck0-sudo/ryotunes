import Foundation
import GRDB

/// On-disk byte totals for the app's storage roots.
struct StorageUsage: Equatable, Sendable {
    let musicBytes: Int64
    let downloadsBytes: Int64
    let coversBytes: Int64
    let logsBytes: Int64
    let databaseBytes: Int64

    var totalBytes: Int64 {
        musicBytes + downloadsBytes + coversBytes + logsBytes + databaseBytes
    }
}

/// Row counts shown beside the storage facts.
struct StorageCounts: Equatable, Sendable {
    let songs: Int
    let downloads: Int
    let plays: Int
    let playlists: Int
}

/// Computes storage usage and library/history counts for diagnostics.
enum StorageReport {

    /// Recursive regular-file sizes for each root (missing paths are 0). The
    /// database total includes its SQLite `-wal` and `-shm` sidecars.
    static func usage(
        db: AppDatabase,
        musicRoot: URL,
        downloadsRoot: URL,
        coversRoot: URL,
        logsRoot: URL
    ) -> StorageUsage {
        let fileManager = FileManager.default
        return StorageUsage(
            musicBytes: directoryBytes(musicRoot, fileManager: fileManager),
            downloadsBytes: directoryBytes(downloadsRoot, fileManager: fileManager),
            coversBytes: directoryBytes(coversRoot, fileManager: fileManager),
            logsBytes: directoryBytes(logsRoot, fileManager: fileManager),
            databaseBytes: databaseBytes(for: db, fileManager: fileManager)
        )
    }

    /// `COUNT(*)` rows in `local_tracks`, `downloads`, `plays`, and
    /// `local_playlists`. Read failures count as 0.
    static func counts(db: AppDatabase) -> StorageCounts {
        StorageCounts(
            songs: count(db: db, table: "local_tracks"),
            downloads: count(db: db, table: "downloads"),
            plays: count(db: db, table: "plays"),
            playlists: count(db: db, table: "local_playlists")
        )
    }

    // MARK: - Helpers

    private static func databaseBytes(for db: AppDatabase, fileManager: FileManager) -> Int64 {
        let path = db.dbQueue.path
        guard path.hasPrefix("/") else { return 0 }
        let main = URL(fileURLWithPath: path, isDirectory: false)
        let wal = URL(fileURLWithPath: path + "-wal", isDirectory: false)
        let shm = URL(fileURLWithPath: path + "-shm", isDirectory: false)
        return regularFileBytes(main, fileManager: fileManager)
            + regularFileBytes(wal, fileManager: fileManager)
            + regularFileBytes(shm, fileManager: fileManager)
    }

    private static func directoryBytes(_ root: URL, fileManager: FileManager) -> Int64 {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return 0
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += regularFileBytes(url, fileManager: fileManager)
        }
        return total
    }

    private static func regularFileBytes(_ url: URL, fileManager: FileManager) -> Int64 {
        guard let values = try? url.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        ),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let size = values.fileSize else {
            return 0
        }
        return Int64(size)
    }

    private static func count(db: AppDatabase, table: String) -> Int {
        do {
            return try db.dbQueue.read { database in
                try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM \(table)") ?? 0
            }
        } catch {
            return 0
        }
    }
}
