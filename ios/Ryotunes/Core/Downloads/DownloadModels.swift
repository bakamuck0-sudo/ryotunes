import Foundation

/// One completed offline download (`downloads` table row).
struct DownloadedTrack: Identifiable, Equatable, Sendable {
    let track: Track
    /// POSIX path relative to `downloadsRoot` (for example `"<uuid>.m4a"`).
    let filePath: String
    let fileSize: Int64
    let codec: String?
    let createdAt: Date

    var id: String { track.id }
}

/// In-memory state of one track's download job.
///
/// Only `.downloaded` survives a relaunch (through `DownloadStore`); queued,
/// active and failed jobs are in-memory only and dropped at launch.
enum DownloadState: Equatable, Sendable {
    case none
    case queued
    case downloading(progress: Double)
    case downloaded
    case failed(String)
}
