import SwiftUI
import Foundation

// MARK: - Download copy

/// Sizes and short lines shared by the download surfaces: the Settings
/// Library summary, the Library's Downloads section, the track row context
/// menu and Now Playing's download control.
enum DownloadCopy {
    /// A file size in short units: "812 KB", "24.1 MB", "1.2 GB".
    static func size(_ bytes: Int64) -> String {
        let value = max(bytes, 0)
        if value >= 1_000_000_000 {
            return String(format: "%.1f GB", Double(value) / 1_000_000_000)
        }
        if value >= 1_000_000 {
            return String(format: "%.1f MB", Double(value) / 1_000_000)
        }
        if value >= 1_000 {
            return String(format: "%.0f KB", Double(value) / 1_000)
        }
        return "\(value) B"
    }

    /// "No downloads yet", "1 track · 4.2 MB" or "3 tracks · 24.1 MB".
    static func summary(count: Int, bytes: Int64) -> String {
        if count <= 0 { return "No downloads yet" }
        let tracks = count == 1 ? "1 track" : "\(count) tracks"
        return "\(tracks) · \(size(bytes))"
    }
}
