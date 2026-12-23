import Foundation

/// Filesystem locations owned by Ryotunes on iOS.
///
/// Layout (all inside the app sandbox's Application Support directory):
///
///     Application Support/Ryotunes/            <- `dataRoot` (excluded from backup)
///     Application Support/Ryotunes/Music/      <- `musicRoot` (excluded from backup)
///     Application Support/Ryotunes/Covers/     <- `coversRoot` (extracted local artwork)
///     Application Support/Ryotunes/Downloads/  <- `downloadsRoot` (offline downloads, excluded from backup)
///     Application Support/Ryotunes/logs/       <- `logsRoot` (diagnostics log, excluded from backup)
///     Application Support/Ryotunes/ryotunes.sqlite
enum LocalPaths {

    // MARK: - Roots

    /// `Application Support/Ryotunes`.
    static var dataRoot: URL {
        let support: URL
        if let resolved = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            support = resolved
        } else {
            support = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
        }
        return support.appendingPathComponent("Ryotunes", isDirectory: true)
    }

    /// `Application Support/Ryotunes/Music` — imported local audio lives here.
    static var musicRoot: URL {
        dataRoot.appendingPathComponent("Music", isDirectory: true)
    }

    /// `Application Support/Ryotunes/Covers` — artwork extracted from local files.
    static var coversRoot: URL {
        dataRoot.appendingPathComponent("Covers", isDirectory: true)
    }

    /// `Application Support/Ryotunes/Downloads` — completed offline downloads
    /// (`<uuid>.<ext>` at the root; `.staging/` holds in-flight partials).
    static var downloadsRoot: URL {
        dataRoot.appendingPathComponent("Downloads", isDirectory: true)
    }

    /// `Application Support/Ryotunes/logs` — diagnostics log and rotation.
    static var logsRoot: URL {
        dataRoot.appendingPathComponent("logs", isDirectory: true)
    }

    /// `Application Support/Ryotunes/ryotunes.sqlite`.
    static var databaseURL: URL {
        dataRoot.appendingPathComponent("ryotunes.sqlite", isDirectory: false)
    }

    // MARK: - Directory setup

    /// Creates the data, music, covers, downloads, and logs directories if
    /// needed and marks the data/music/covers/downloads/logs roots as excluded
    /// from backup. Returns `dataRoot`.
    @discardableResult
    static func ensureDirectories(fileManager: FileManager = .default) throws -> URL {
        for directory in [dataRoot, musicRoot, coversRoot, downloadsRoot, logsRoot] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        // Imported music, extracted covers, offline downloads, diagnostics
        // logs, and the database are rebuildable, not user documents: keep
        // them out of iCloud/iTunes backups.
        excludeFromBackup(dataRoot)
        excludeFromBackup(musicRoot)
        excludeFromBackup(coversRoot)
        excludeFromBackup(downloadsRoot)
        excludeFromBackup(logsRoot)
        return dataRoot
    }

    /// Best-effort `isExcludedFromBackup` marker for an item under `dataRoot`.
    /// New files created under `Music/` do not reliably inherit the directory
    /// flag, so the importer calls this for every staged and final file.
    @discardableResult
    static func excludeFromBackup(_ url: URL) -> Bool {
        var target = url
        do {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try target.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Canonicalisation and containment

    /// Lexically standardises `url` and resolves symlinks on every existing
    /// component, so containment checks cannot be fooled by links or `..`.
    static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// True when `candidate` resolves to `root` itself or a descendant of `root`.
    ///
    /// Path-separator boundaries are enforced (`/Music2` is not inside `/Music`),
    /// symlinks are resolved, and any raw `..` component rejects the path
    /// outright.
    static func isContained(_ candidate: URL, in root: URL) -> Bool {
        let components = candidate.path.split(separator: "/", omittingEmptySubsequences: false)
        if components.contains(where: { $0 == ".." }) {
            return false
        }
        let rootPath = canonicalPath(root)
        let candidatePath = canonicalPath(candidate)
        if candidatePath == rootPath {
            return true
        }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return candidatePath.hasPrefix(prefix)
    }

    /// POSIX relative path of `url` under `root`, or `nil` when `url` escapes
    /// `root`. Used for `Track.localPath` and the `LOCAL:<relPath>` track id.
    static func relativePath(of url: URL, under root: URL) -> String? {
        let rootPath = canonicalPath(root)
        let candidatePath = canonicalPath(url)
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard candidatePath.hasPrefix(prefix) else {
            return nil
        }
        let relative = String(candidatePath.dropFirst(prefix.count))
        return relative.isEmpty ? nil : relative
    }

    /// Resolves a stored relative POSIX path back to a URL inside `root`.
    /// Returns `nil` for absolute paths, `..` traversal, empty components, or
    /// symlink escapes.
    static func resolve(relativePath: String, under root: URL) -> URL? {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/") else {
            return nil
        }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.contains(where: { $0 == ".." || $0.isEmpty }) else {
            return nil
        }
        let url = root.appendingPathComponent(relativePath, isDirectory: false)
        guard isContained(url, in: root) else {
            return nil
        }
        return url
    }
}
