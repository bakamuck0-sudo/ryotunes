import Foundation

/// Severity of a diagnostics entry.
enum DiagLevel: String, Codable, Sendable {
    case debug, info, warn, error
}

/// One diagnostics record, mirroring Go `model.LogEntry`.
struct DiagEntry: Codable, Equatable, Sendable {
    /// UTC timestamp `"yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"`.
    let timestamp: String
    /// `"debug"` | `"info"` | `"warn"` | `"error"`.
    let level: String
    /// app, playback, downloads, remote, auth, lyrics, providers, settings, share
    let source: String
    let target: String
    let message: String
}

/// Result of a diagnostics query: newest-first entries plus ring counters.
struct LogsResult: Equatable, Sendable {
    let entries: [DiagEntry]
    let total: Int
    let errors: Int
    let warnings: Int
    let path: String
    let fileBytes: Int64
}

/// In-memory diagnostics ring and rotating on-disk log.
///
/// Mirrors Go `internal/diag/diag.go`: a ring of the last 2000 entries, a
/// single-line text file `logsRoot/ryotunes.log` that rotates to
/// `ryotunes.log.1` at 2 MiB, and a newest-first filtered query. All state and
/// file writes are serialized by one lock, so the log is safe to use from any
/// thread. When `configure(logsRoot:)` has not been called the log still works
/// in memory (its reported path stays empty).
final class DiagLog: @unchecked Sendable {

    // MARK: - Constants

    static let shared = DiagLog()
    static let ringCapacity = 2000
    /// Rotate to `ryotunes.log.1` once the active file would exceed 2 MiB.
    static let fileLimit = 2 << 20
    static let fileName = "ryotunes.log"
    static let rotatedFileName = "ryotunes.log.1"
    static let messageLimit = 2000
    static let targetLimit = 120
    static let defaultQueryLimit = 500

    // MARK: - State

    private let lock = NSLock()
    private let fileManager: FileManager
    private let now: @Sendable () -> Date
    private var entries: [DiagEntry] = []
    private var path: String = ""
    private var rotatedPath: String = ""
    private var bytes: Int64 = 0

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return formatter
    }()

    // MARK: - Init

    init(fileManager: FileManager = .default, now: @escaping @Sendable () -> Date = { Date() }) {
        self.fileManager = fileManager
        self.now = now
    }

    // MARK: - Configuration

    /// Creates `logsRoot` if needed and loads the existing log tail into the
    /// ring. Missing directories/files are tolerated.
    func configure(logsRoot: URL) {
        let logURL = logsRoot.appendingPathComponent(Self.fileName, isDirectory: false)
        let rotatedURL = logsRoot.appendingPathComponent(Self.rotatedFileName, isDirectory: false)
        try? fileManager.createDirectory(at: logsRoot, withIntermediateDirectories: true)

        lock.lock()
        defer { lock.unlock() }
        path = logURL.path
        rotatedPath = rotatedURL.path
        entries.removeAll(keepingCapacity: true)
        bytes = 0

        if let attributes = try? fileManager.attributesOfItem(atPath: logURL.path),
           let size = attributes[.size] as? NSNumber {
            bytes = size.int64Value
        }
        guard let data = try? Data(contentsOf: logURL),
              let content = String(data: data, encoding: .utf8) else {
            return
        }
        let trimmed = content.hasSuffix("\n") ? String(content.dropLast()) : content
        guard !trimmed.isEmpty else { return }
        let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        for line in lines.suffix(Self.ringCapacity) {
            if let entry = Self.parseLine(line) {
                appendToRing(entry)
            }
        }
    }

    // MARK: - Recording

    func log(level: DiagLevel, source: String, target: String = "", message: String) {
        let cleanSource = Self.cleanLine(source)
        let cleanTarget = Self.truncate(Self.cleanLine(target), limit: Self.targetLimit)
        let cleanMessage = Self.truncate(Self.cleanLine(message), limit: Self.messageLimit)

        lock.lock()
        defer { lock.unlock() }
        let timestamp = Self.timestampFormatter.string(from: now())
        let entry = DiagEntry(
            timestamp: timestamp,
            level: level.rawValue,
            source: cleanSource,
            target: cleanTarget,
            message: cleanMessage
        )
        appendToRing(entry)
        appendToFile(Self.formatLine(entry))
    }

    func debug(source: String, target: String = "", _ message: String) {
        log(level: .debug, source: source, target: target, message: message)
    }

    func info(source: String, target: String = "", _ message: String) {
        log(level: .info, source: source, target: target, message: message)
    }

    func warn(source: String, target: String = "", _ message: String) {
        log(level: .warn, source: source, target: target, message: message)
    }

    func error(source: String, target: String = "", _ message: String) {
        log(level: .error, source: source, target: target, message: message)
    }

    // MARK: - Querying

    /// Returns a filtered, newest-first snapshot.
    ///
    /// `level`: `"all"` / `"warn"` (excludes info and debug) / `"error"`.
    /// `source`: `"all"` or an exact source name.
    /// `query`: case-insensitive substring matched against message or target.
    /// `limit`: clamped to `1...ringCapacity` (0 means the default 500).
    func query(
        level: String = "all",
        source: String = "all",
        query: String = "",
        limit: Int = 500
    ) -> LogsResult {
        let normalizedLevel = level.isEmpty ? "all" : level.lowercased()
        let normalizedSource = source.isEmpty ? "all" : source
        var boundedLimit = limit == 0 ? Self.defaultQueryLimit : limit
        boundedLimit = min(max(boundedLimit, 1), Self.ringCapacity)
        let needle = query.lowercased()

        lock.lock()
        defer { lock.unlock() }
        let snapshot = entries
        var selected: [DiagEntry] = []
        selected.reserveCapacity(min(boundedLimit, snapshot.count))
        var errors = 0
        var warnings = 0
        for entry in snapshot {
            switch entry.level {
            case "error": errors += 1
            case "warn": warnings += 1
            default: break
            }
        }
        for entry in snapshot.reversed() {
            if selected.count >= boundedLimit { break }
            switch normalizedLevel {
            case "warn":
                if entry.level == "info" || entry.level == "debug" { continue }
            case "error":
                if entry.level != "error" { continue }
            default:
                break
            }
            if normalizedSource != "all" && entry.source != normalizedSource { continue }
            if !needle.isEmpty {
                let inTarget = entry.target.lowercased().contains(needle)
                let inMessage = entry.message.lowercased().contains(needle)
                if !inTarget && !inMessage { continue }
            }
            selected.append(entry)
        }
        return LogsResult(
            entries: selected,
            total: snapshot.count,
            errors: errors,
            warnings: warnings,
            path: path,
            fileBytes: bytes
        )
    }

    /// Empties the ring and removes the log and rotated files.
    func clear() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll(keepingCapacity: true)
        bytes = 0
        guard !path.isEmpty else { return }
        try? fileManager.removeItem(atPath: path)
        if !rotatedPath.isEmpty {
            try? fileManager.removeItem(atPath: rotatedPath)
        }
    }

    /// All ring entries as log lines, newest first, joined by `\n`.
    func exportText() -> String {
        let result = query(level: "all", limit: Self.ringCapacity)
        return result.entries.map { Self.formatLine($0) }.joined(separator: "\n")
    }

    // MARK: - Ring and file helpers (call with lock held)

    private func appendToRing(_ entry: DiagEntry) {
        if entries.count >= Self.ringCapacity {
            entries.removeFirst(entries.count - Self.ringCapacity + 1)
        }
        entries.append(entry)
    }

    private func appendToFile(_ line: String) {
        guard !path.isEmpty else { return }
        let data = Data((line + "\n").utf8)
        let lineBytes = Int64(data.count)
        if bytes >= Self.fileLimit || (bytes > 0 && bytes + lineBytes > Self.fileLimit) {
            if !rotatedPath.isEmpty {
                try? fileManager.removeItem(atPath: rotatedPath)
            }
            do {
                try fileManager.moveItem(atPath: path, toPath: rotatedPath)
                bytes = 0
            } catch {
                if !fileManager.fileExists(atPath: path) {
                    bytes = 0
                }
            }
        }
        let directory = (path as NSString).deletingLastPathComponent
        if !directory.isEmpty {
            try? fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true)
        }
        if !fileManager.fileExists(atPath: path) {
            fileManager.createFile(atPath: path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        do {
            _ = try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.close()
            bytes += lineBytes
        } catch {
            try? handle.close()
        }
    }

    // MARK: - Formatting and parsing

    private static func formatLine(_ entry: DiagEntry) -> String {
        "\(entry.timestamp) [\(entry.level.uppercased())] \(entry.source) \(entry.target): \(entry.message)"
    }

    private static func parseLine(_ line: String) -> DiagEntry? {
        guard line.count >= 31, let stampRange = line.range(of: " [") else { return nil }
        let stamp = String(line[..<stampRange.lowerBound])
        guard stamp.count == 24, timestampFormatter.date(from: stamp) != nil else { return nil }
        let rest = line[stampRange.upperBound...]
        guard let levelRange = rest.range(of: "] ") else { return nil }
        let level = String(rest[..<levelRange.lowerBound]).lowercased()
        guard DiagLevel(rawValue: level) != nil else { return nil }
        let afterLevel = rest[levelRange.upperBound...]
        guard let originRange = afterLevel.range(of: ": ") else { return nil }
        let origin = String(afterLevel[..<originRange.lowerBound])
        guard let space = origin.firstIndex(of: " ") else { return nil }
        let source = String(origin[..<space])
        guard !source.isEmpty else { return nil }
        let target = String(origin[origin.index(after: space)...])
        let message = String(afterLevel[originRange.upperBound...])
        return DiagEntry(
            timestamp: stamp,
            level: level,
            source: source,
            target: target,
            message: message
        )
    }

    private static func cleanLine(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    private static func truncate(_ value: String, limit: Int) -> String {
        guard value.count > limit else { return value }
        return String(value.prefix(max(0, limit - 1))) + "…"
    }
}
