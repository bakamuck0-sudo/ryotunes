import Foundation
import GRDB

/// Key/value settings persisted in the `settings` table.
///
/// Schema parity with `docs/PERSISTENCE.md`: every value is a string even when
/// its logical type is boolean, integer, or JSON. Reads never throw: missing
/// rows and values that do not parse return `nil`. Writes throw on database
/// errors; passing `nil` to `set(_:for:)` deletes the row.
final class SettingsStore: Sendable {

    private let db: AppDatabase

    init(db: AppDatabase) {
        self.db = db
    }

    // MARK: - Reads

    func string(_ key: String) -> String? {
        do {
            return try db.dbQueue.read { database in
                try String.fetchOne(
                    database,
                    sql: "SELECT value FROM settings WHERE key = ?",
                    arguments: [key]
                )
            }
        } catch {
            return nil
        }
    }

    /// Parses the stored string as a base-10 integer. Returns `nil` when the
    /// row is missing or not an integer.
    func int(_ key: String) -> Int? {
        guard let raw = string(key)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return Int(raw)
    }

    /// Parses the stored string as a boolean. Accepts `"true"`/`"false"`
    /// (the Go convention) as well as `"1"`/`"0"`. Returns `nil` when the row is
    /// missing or not a recognised boolean.
    func bool(_ key: String) -> Bool? {
        guard let raw = string(key)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return nil
        }
        switch raw {
        case "true", "1":
            return true
        case "false", "0":
            return false
        default:
            return nil
        }
    }

    // MARK: - Writes

    /// Sets `key` to `value`, or deletes the row when `value` is `nil`.
    func set(_ value: String?, for key: String) throws {
        try db.dbQueue.write { database in
            if let value {
                try database.execute(
                    sql: """
                        INSERT INTO settings (key, value) VALUES (?, ?)
                        ON CONFLICT(key) DO UPDATE SET value = excluded.value
                        """,
                    arguments: [key, value]
                )
            } else {
                try database.execute(
                    sql: "DELETE FROM settings WHERE key = ?",
                    arguments: [key]
                )
            }
        }
    }

    /// Convenience: stores `value` as a decimal string, or deletes the row when
    /// `value` is `nil`.
    func setInt(_ value: Int?, for key: String) throws {
        try set(value.map { String($0) }, for: key)
    }

    /// Convenience: stores `value` as `"true"`/`"false"`, or deletes the row
    /// when `value` is `nil`.
    func setBool(_ value: Bool?, for key: String) throws {
        try set(value.map { $0 ? "true" : "false" }, for: key)
    }
}
