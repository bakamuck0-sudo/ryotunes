import Foundation

/// Recent search queries persisted as a JSON array of strings under the
/// `search_recents` setting key (pass 8): newest first, whitespace-normalized,
/// case-insensitive dedupe, capped at 8. Corrupt JSON reads as empty.
enum SearchRecents {

    static let key = "search_recents"
    static let maxCount = 8

    /// Reads the stored recent queries, or `[]` when absent or corrupt.
    static func load(from settings: SettingsStore) -> [String] {
        guard let raw = settings.string(key),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return decoded
    }

    /// Normalizes `query`, prepends it to the stored list, drops
    /// case-insensitive duplicates, caps at `maxCount`, persists the JSON
    /// array, and returns the resulting list. An empty/whitespace query leaves
    /// the list unchanged.
    @discardableResult
    static func record(_ query: String, in settings: SettingsStore) -> [String] {
        let normalized = normalize(query)
        guard !normalized.isEmpty else { return load(from: settings) }
        let existing = load(from: settings)

        var result: [String] = [normalized]
        var seen: Set<String> = [normalized.lowercased()]
        for item in existing {
            let folded = item.lowercased()
            if seen.contains(folded) { continue }
            seen.insert(folded)
            result.append(item)
            if result.count >= maxCount { break }
        }
        if result.count > maxCount {
            result = Array(result.prefix(maxCount))
        }

        if let data = try? JSONEncoder().encode(result),
           let json = String(data: data, encoding: .utf8) {
            try? settings.set(json, for: key)
        }
        return result
    }

    /// Removes the stored recent queries.
    static func clear(in settings: SettingsStore) {
        try? settings.set(nil, for: key)
    }

    private static func normalize(_ query: String) -> String {
        query.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
