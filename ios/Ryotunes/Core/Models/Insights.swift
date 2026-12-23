import Foundation

/// Listening insights and weekly recap shapes (pass 8; Go
/// `internal/model/library.go` shapes in Swift camelCase).

struct DailyListening: Codable, Equatable, Sendable {
    let date: String
    let plays: Int
    let knownDurationSeconds: Int64
}

struct ListeningDays: Codable, Equatable, Sendable {
    let days: [DailyListening]
}

struct ArtistPlayCount: Codable, Equatable, Sendable {
    let name: String
    let plays: Int
}

struct TrackPlayCount: Codable, Equatable, Sendable {
    let title: String
    let artists: String
    let plays: Int
}

struct ListeningStats: Codable, Equatable, Sendable {
    let plays: Int
    let knownDurationSeconds: Int64
    let topArtists: [ArtistPlayCount]
    let topTracks: [TrackPlayCount]
}

struct RecapTrack: Codable, Equatable, Sendable {
    let track: Track
    let ms: Int64
    let plays: Int
    let new: Bool
}

struct RecapArtist: Codable, Equatable, Sendable {
    let name: String
    let artistID: String?
    let ms: Int64
    let plays: Int
    let songs: Int
}

struct WeekRecap: Codable, Equatable, Sendable {
    let have: Bool
    let firstDate: String
    let lastDate: String
    let totalMs: Int64
    let plays: Int
    let days: [Int64]
    let previousMs: Int64
    let songs: [RecapTrack]
    let songCount: Int
    let artists: [RecapArtist]
    let artistCount: Int
    let newSongs: Int
    let hours: [Int64]
    let peakHour: Int
    let busiestDay: Int
}
