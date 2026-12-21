import AVFoundation
import CoreMedia
import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// Metadata read from an audio file by `LocalScanner.scan`. Missing values are
/// already resolved with the import fallbacks (title = original basename,
/// artist "Unknown Artist", album "Unknown Album"), so callers never see empty
/// strings.
struct ScannedAudio: Sendable, Equatable {
    var title: String
    var artists: [String]
    var album: String
    var duration: Double
    var artworkData: Data?
    var trackNumber: Int?
    var discNumber: Int?
}

/// Raw metadata before fallbacks are applied.
private struct RawAudioMetadata: Sendable {
    var title: String?
    var artist: String?
    var album: String?
    var duration: Double = 0
    var artworkData: Data?
    var trackNumber: Int?
    var discNumber: Int?

    /// True when the scan found anything at all. Used to decide whether a
    /// second scan of the original file is worthwhile.
    var hasFindings: Bool {
        title != nil
            || artist != nil
            || album != nil
            || duration > 0
            || artworkData != nil
            || trackNumber != nil
            || discNumber != nil
    }

    func resolved(fallbackTitle: String) -> ScannedAudio {
        let trimmed = fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return ScannedAudio(
            title: title ?? (trimmed.isEmpty ? "Untitled" : trimmed),
            artists: [artist ?? "Unknown Artist"],
            album: album ?? "Unknown Album",
            duration: duration,
            artworkData: artworkData,
            trackNumber: trackNumber,
            discNumber: discNumber
        )
    }
}

/// Pure helpers for local file import: audio type detection, directory
/// enumeration, AVFoundation metadata scanning, filename sanitisation, and
/// cover hashing. None of this touches the database or `@Observable` state, so
/// everything is safe to run off the main actor.
enum LocalScanner {

    /// Extensions the importer accepts (case-insensitive).
    static let audioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "alac", "mp4"
    ]

    /// Content types for a SwiftUI `fileImporter`: every supported audio type
    /// plus folders (which are enumerated recursively on import).
    static var supportedContentTypes: [UTType] {
        var types: [UTType] = []
        for ext in audioExtensions.sorted() {
            if let type = UTType(filenameExtension: ext) {
                types.append(type)
            }
        }
        types.append(.folder)
        var seen = Set<UTType>()
        return types.filter { seen.insert($0).inserted }
    }

    /// True when `url` has one of the supported audio extensions.
    static func isAudioFile(_ url: URL) -> Bool {
        audioExtensions.contains(url.pathExtension.lowercased())
    }

    // MARK: - Directory enumeration

    /// Recursively collects supported audio files under `root`.
    ///
    /// Only regular files are returned: dotfiles and hidden directories are
    /// skipped, symlinks are never followed, and every discovered file must
    /// resolve inside `root` (so a link or crafted path cannot escape the
    /// folder the user picked). Results are sorted by path for deterministic
    /// import order.
    static func enumerateAudioFiles(in root: URL) -> [URL] {
        let fileManager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else {
            return []
        }

        var results: [URL] = []

        for case let url as URL in enumerator {
            if url.lastPathComponent.hasPrefix(".") {
                continue
            }
            guard let values = try? url.resourceValues(forKeys: keys) else {
                continue
            }
            if values.isSymbolicLink == true || values.isDirectory == true {
                continue
            }
            guard values.isRegularFile == true, isAudioFile(url) else {
                continue
            }
            guard LocalPaths.isContained(url, in: root) else {
                continue
            }
            results.append(url)
        }

        return results.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    // MARK: - Metadata scanning

    /// Reads duration and metadata from `url` with AVFoundation and applies
    /// fallbacks. Never throws. Safe to call from any concurrency domain.
    static func scan(url: URL, fallbackTitle: String) async -> ScannedAudio {
        await scan(primaryURL: url, fallbackURL: nil, fallbackTitle: fallbackTitle)
    }

    /// Scans `primaryURL` (for the importer, the staged `.part` copy). When the
    /// primary scan finds nothing usable — for example because AVFoundation
    /// cannot infer the media type from the `.part` extension — it scans
    /// `fallbackURL` (the original source, which is still inside the caller's
    /// active security scope). Never throws.
    static func scan(primaryURL: URL, fallbackURL: URL?, fallbackTitle: String) async -> ScannedAudio {
        let primary = await readRawMetadata(from: primaryURL)
        if primary.hasFindings || fallbackURL == nil {
            return primary.resolved(fallbackTitle: fallbackTitle)
        }
        if let fallbackURL {
            let fallback = await readRawMetadata(from: fallbackURL)
            if fallback.hasFindings {
                return fallback.resolved(fallbackTitle: fallbackTitle)
            }
        }
        return primary.resolved(fallbackTitle: fallbackTitle)
    }

    private static func readRawMetadata(from url: URL) async -> RawAudioMetadata {
        var raw = RawAudioMetadata()
        let asset = AVURLAsset(url: url)

        if let duration = try? await asset.load(.duration) {
            let seconds = duration.seconds
            if seconds.isFinite, seconds > 0 {
                raw.duration = seconds
            }
        }

        let commonMetadata = (try? await asset.load(.commonMetadata)) ?? []
        let allMetadata = (try? await asset.load(.metadata)) ?? []
        let metadata = commonMetadata + allMetadata

        raw.title = await firstString(in: metadata, identifiers: [
            .commonIdentifierTitle,
            .id3MetadataTitleDescription,
            .iTunesMetadataSongName
        ])
        raw.artist = await firstString(in: metadata, identifiers: [
            .commonIdentifierArtist,
            .id3MetadataLeadPerformer,
            .iTunesMetadataArtist
        ])
        raw.album = await firstString(in: metadata, identifiers: [
            .commonIdentifierAlbumName,
            .id3MetadataAlbumTitle,
            .iTunesMetadataAlbum
        ])
        raw.artworkData = await firstArtwork(in: metadata)

        if let item = firstItem(in: metadata, identifiers: [.id3MetadataTrackNumber, .iTunesMetadataTrackNumber]) {
            raw.trackNumber = await firstNumber(from: item)
        }
        if let item = firstItem(in: metadata, identifiers: [.id3MetadataPartOfASet, .iTunesMetadataDiscNumber]) {
            raw.discNumber = await firstNumber(from: item)
        }

        return raw
    }

    private static func firstItem(
        in items: [AVMetadataItem],
        identifiers: [AVMetadataIdentifier]
    ) -> AVMetadataItem? {
        for identifier in identifiers {
            let matches = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier)
            if let item = matches.first {
                return item
            }
        }
        return nil
    }

    private static func firstString(
        in items: [AVMetadataItem],
        identifiers: [AVMetadataIdentifier]
    ) async -> String? {
        for identifier in identifiers {
            for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier) {
                let loaded: String? = try? await item.load(.stringValue)
                if let loaded {
                    let trimmed = loaded.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        return trimmed
                    }
                }
            }
        }
        return nil
    }

    private static func firstArtwork(in items: [AVMetadataItem]) async -> Data? {
        let identifiers: [AVMetadataIdentifier] = [
            .commonIdentifierArtwork,
            .id3MetadataAttachedPicture,
            .iTunesMetadataCoverArt
        ]
        for identifier in identifiers {
            for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier) {
                let loaded: Data? = try? await item.load(.dataValue)
                if let loaded, !loaded.isEmpty {
                    return loaded
                }
            }
        }
        return nil
    }

    /// Best-effort track/disc number extraction. Handles numeric values, ID3
    /// strings such as `"3/12"`, and iTunes `trkn`/`disk` binary atoms.
    private static func firstNumber(from item: AVMetadataItem) async -> Int? {
        let numberValue: NSNumber? = try? await item.load(.numberValue)
        if let value = numberValue?.intValue, value > 0 {
            return value
        }
        let stringValue: String? = try? await item.load(.stringValue)
        if let stringValue, let value = leadingInteger(stringValue) {
            return value
        }
        let dataValue: Data? = try? await item.load(.dataValue)
        if let dataValue, let value = bigEndianNumber(from: dataValue) {
            return value
        }
        return nil
    }

    /// Parses the leading positive integer of a string like `"3"`, `"3/12"`,
    /// or `"3 of 12"`.
    static func leadingInteger(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let head = trimmed
            .split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map { String($0) } ?? trimmed
        let digits = head.trimmingCharacters(in: .whitespaces).prefix(while: { $0.isASCII && $0.isNumber })
        guard !digits.isEmpty, let value = Int(digits), value > 0 else {
            return nil
        }
        return value
    }

    /// iTunes `trkn`/`disk` atoms store two reserved bytes followed by a
    /// big-endian UInt16 number (e.g. `[0,0,0,3,0,12,0,0]` -> 3). A bare
    /// 2-byte big-endian value is also accepted.
    private static func bigEndianNumber(from data: Data) -> Int? {
        let bytes = [UInt8](data)
        if bytes.count >= 4 {
            let value = Int(bytes[2]) << 8 | Int(bytes[3])
            return value > 0 ? value : nil
        }
        if bytes.count == 2 {
            let value = Int(bytes[0]) << 8 | Int(bytes[1])
            return value > 0 ? value : nil
        }
        return nil
    }

    // MARK: - Filename sanitisation

    /// Produces a safe single-component file name for a copy placed in
    /// `musicRoot`:
    ///
    /// - Unicode NFC normalisation;
    /// - last path component only (POSIX and Windows separators stripped);
    /// - `/`, `:`, NUL, and control characters removed;
    /// - leading/trailing spaces and dots trimmed from the base name;
    /// - empty base replaced with `"Untitled"`;
    /// - base capped at ~120 characters / 180 UTF-8 bytes, extension kept.
    static func sanitizeFilename(_ raw: String) -> String {
        var name = raw.precomposedStringWithCanonicalMapping

        // Keep only the last path component.
        if let separatorIndex = name.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
            name = String(name[name.index(after: separatorIndex)...])
        }

        // Drop forbidden characters: path separators, colon, and all control
        // characters (including NUL, newlines, tabs).
        var forbidden = CharacterSet.controlCharacters
        forbidden.insert(charactersIn: "/:")
        name = name.components(separatedBy: forbidden).joined()
        name = name.precomposedStringWithCanonicalMapping

        // Split off the extension first so trimming never eats it.
        let nsName = name as NSString
        let rawExtension = nsName.pathExtension
        var base: String
        var ext: String
        if rawExtension.isEmpty {
            base = name
            ext = ""
        } else {
            base = nsName.deletingPathExtension
            ext = rawExtension
        }

        // Extension: NFC, alphanumerics only, bounded.
        ext = ext.precomposedStringWithCanonicalMapping
        var cleanedExtension = ""
        for scalar in ext.unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
            if cleanedExtension.unicodeScalars.count >= 12 { break }
            cleanedExtension.append(Character(String(scalar)))
        }
        ext = cleanedExtension

        // Base: NFC, trim spaces/dots, cap length, trim again in case
        // truncation left a trailing separator-like character.
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
        base = base.precomposedStringWithCanonicalMapping
        base = base.trimmingCharacters(in: trimSet)
        base = truncate(base, maxCharacters: 120, maxUTF8Bytes: 180)
        base = base.trimmingCharacters(in: trimSet)
        if base.isEmpty {
            base = "Untitled"
        }

        let result = ext.isEmpty ? base : "\(base).\(ext)"
        return result.precomposedStringWithCanonicalMapping
    }

    private static func truncate(_ value: String, maxCharacters: Int, maxUTF8Bytes: Int) -> String {
        var result = ""
        result.reserveCapacity(min(value.count, maxCharacters))
        var byteCount = 0
        var characterCount = 0
        for character in value {
            if characterCount >= maxCharacters {
                break
            }
            let characterBytes = String(character).utf8.count
            if byteCount + characterBytes > maxUTF8Bytes {
                break
            }
            result.append(character)
            byteCount += characterBytes
            characterCount += 1
        }
        return result
    }

    // MARK: - Hashing

    /// Lowercase hex SHA-256 of the UTF-8 bytes of `value`.
    static func sha256Hex(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", Int($0)) }.joined()
    }

    /// Cover file name for a local track: `<sha256(trackID)>.jpg` under
    /// `LocalPaths.coversRoot`.
    static func coverFilename(forTrackID id: String) -> String {
        "\(sha256Hex(id)).jpg"
    }
}
