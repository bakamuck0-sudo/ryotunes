import XCTest
@testable import Ryotunes

final class LinkParserTests: XCTestCase {

    // MARK: - YouTube

    private func assertYouTubeFailure(
        _ input: String,
        reason: String,
        message: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let result = LinkParser.parseYouTube(input)
        guard case .failure(let gotReason, let gotMessage) = result else {
            XCTFail("parseYouTube(\(input)) = \(result), want failure \(reason)", file: file, line: line)
            return
        }
        XCTAssertEqual(gotReason, reason, file: file, line: line)
        XCTAssertEqual(gotMessage, message, file: file, line: line)
    }

    func testYouTubePlaylistLinks() {
        // Go TestParsePlaylistLink cases.
        XCTAssertEqual(
            LinkParser.parseYouTube("https://music.youtube.com/playlist?list=PLabc_123"),
            .playlist(id: "VLPLabc_123", rawID: "PLabc_123", watch: false)
        )
        XCTAssertEqual(
            LinkParser.parseYouTube("youtu.be/video?list=VLPLabc"),
            .playlist(id: "VLPLabc", rawID: "PLabc", watch: true)
        )
        XCTAssertEqual(
            LinkParser.parseYouTube("https://music.youtube.com/browse/VLPLxyz"),
            .playlist(id: "VLPLxyz", rawID: "PLxyz", watch: false)
        )
        XCTAssertEqual(
            LinkParser.parseYouTube("https://www.youtube.com/watch?v=vid123&list=PLmix"),
            .playlist(id: "VLPLmix", rawID: "PLmix", watch: true)
        )
        XCTAssertEqual(
            LinkParser.parseYouTube("  https://m.youtube.com/playlist?list=PLmix  "),
            .playlist(id: "VLPLmix", rawID: "PLmix", watch: false)
        )
        XCTAssertEqual(
            LinkParser.parseYouTube("https://www.youtube.com/playlist?list=VLPLmix"),
            .playlist(id: "VLPLmix", rawID: "PLmix", watch: false)
        )

        assertYouTubeFailure(
            "https://music.youtube.com/browse/MPREalbum",
            reason: "no-playlist", message: "That link is an album, not a playlist."
        )
        assertYouTubeFailure(
            "https://music.youtube.com/browse/UCartist",
            reason: "no-playlist", message: "That link is an artist, not a playlist."
        )
        assertYouTubeFailure(
            "https://music.youtube.com/browse/PLnotprefixed",
            reason: "no-playlist", message: "That link is not a playlist."
        )
        assertYouTubeFailure(
            "https://youtube.com/watch?list=one&list=two",
            reason: "ambiguous", message: "This link points at more than one playlist."
        )
        assertYouTubeFailure(
            "https://youtube.com.evil.test/playlist?list=PLx",
            reason: "host", message: "Only YouTube and YouTube Music links are supported."
        )
        assertYouTubeFailure(
            "file://youtube.com/playlist?list=PLx",
            reason: "scheme", message: "Only http and https links are supported."
        )
        assertYouTubeFailure(
            "https://user@youtube.com/playlist?list=PLx",
            reason: "invalid", message: "Paste a public share link without login details."
        )
        assertYouTubeFailure(
            "https://youtube.com/playlist?list=%21",
            reason: "bad-id", message: "That does not look like a valid playlist id."
        )
        assertYouTubeFailure(
            "https://youtube.com/playlist",
            reason: "no-playlist",
            message: "That link has no playlist, paste a playlist or a “Share playlist” link."
        )
    }

    func testYouTubeTrackLinks() {
        XCTAssertEqual(
            LinkParser.parseYouTube("https://music.youtube.com/watch?v=dQw4w9WgXcQ"),
            .track(videoID: "dQw4w9WgXcQ")
        )
        XCTAssertEqual(
            LinkParser.parseYouTube("https://www.youtube.com/watch?v=abc_123-XYZ"),
            .track(videoID: "abc_123-XYZ")
        )
        XCTAssertEqual(
            LinkParser.parseYouTube("https://youtu.be/dQw4w9WgXcQ"),
            .track(videoID: "dQw4w9WgXcQ")
        )
        XCTAssertEqual(
            LinkParser.parseYouTube("youtu.be/dQw4w9WgXcQ?si=share123"),
            .track(videoID: "dQw4w9WgXcQ")
        )
        // A watch link without a list still carries `watch` semantics when a
        // list is added; the list wins for playlist links.
        XCTAssertEqual(
            LinkParser.parseYouTube("https://youtu.be/dQw4w9WgXcQ?list=RDAMVMabc"),
            .playlist(id: "VLRDAMVMabc", rawID: "RDAMVMabc", watch: true)
        )
        // No `list` and no `/watch` video: not a playlist.
        assertYouTubeFailure(
            "https://music.youtube.com/watch",
            reason: "no-playlist",
            message: "That link has no playlist, paste a playlist or a “Share playlist” link."
        )
        assertYouTubeFailure(
            "https://www.youtube.com/watch?v=",
            reason: "bad-id", message: "That does not look like a valid video id."
        )
        assertYouTubeFailure(
            "https://www.youtube.com/watch?v=bad%20id",
            reason: "bad-id", message: "That does not look like a valid video id."
        )
        assertYouTubeFailure(
            "https://youtu.be/" + String(repeating: "a", count: 65),
            reason: "bad-id", message: "That does not look like a valid video id."
        )
    }

    func testYouTubeNotLinkAndEdgeCases() {
        assertYouTubeFailure("kite assembly mineral lines", reason: "not-link", message: "")
        assertYouTubeFailure("midnight drive", reason: "not-link", message: "")
        assertYouTubeFailure("hello", reason: "not-link", message: "")
        assertYouTubeFailure("", reason: "empty", message: "")
        assertYouTubeFailure(
            "https://youtube.com/" + String(repeating: "a", count: 4100),
            reason: "invalid", message: "That link is too long."
        )
        assertYouTubeFailure(
            "https://youtube.com:bad/playlist?list=PLx",
            reason: "invalid", message: "That does not look like a link."
        )
    }

    // MARK: - Spotify

    private func assertSpotifyFailure(
        _ input: String,
        reason: String,
        message: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let result = LinkParser.parseSpotify(input)
        guard case .failure(let gotReason, let gotMessage) = result else {
            XCTFail("parseSpotify(\(input)) = \(result), want failure \(reason)", file: file, line: line)
            return
        }
        XCTAssertEqual(gotReason, reason, file: file, line: line)
        XCTAssertEqual(gotMessage, message, file: file, line: line)
    }

    func testSpotifyItems() {
        // Go TestParseSpotifyLink cases.
        let items: [(String, String, String)] = [
            ("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC", "track", "spotify:track:4uLU6hMCjMI75M1A2tKUQC"),
            ("https://open.spotify.com/album/1DFixLWuPkv3KT3TnV35m3", "album", "spotify:album:1DFixLWuPkv3KT3TnV35m3"),
            ("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M", "playlist", "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"),
            ("https://open.spotify.com/artist/0OdUWJ0sBjDrqHygGUXeCF", "artist", "spotify:artist:0OdUWJ0sBjDrqHygGUXeCF"),
            ("https://open.spotify.com/intl-de/track/4uLU6hMCjMI75M1A2tKUQC", "track", "spotify:track:4uLU6hMCjMI75M1A2tKUQC"),
            ("open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC?si=x", "track", "spotify:track:4uLU6hMCjMI75M1A2tKUQC"),
            ("open.spotify.com/album/1DFixLWuPkv3KT3TnV35m3", "album", "spotify:album:1DFixLWuPkv3KT3TnV35m3"),
            ("OPEN.SPOTIFY.COM/track/4uLU6hMCjMI75M1A2tKUQC", "track", "spotify:track:4uLU6hMCjMI75M1A2tKUQC"),
            ("https://open.spotify.com/embed/track/4uLU6hMCjMI75M1A2tKUQC", "track", "spotify:track:4uLU6hMCjMI75M1A2tKUQC"),
            ("https://open.spotify.com/embed/playlist/37i9dQZF1DXcBWIGoYBM5M", "playlist", "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"),
            ("https://open.spotify.com/intl-de/embed/track/4uLU6hMCjMI75M1A2tKUQC", "track", "spotify:track:4uLU6hMCjMI75M1A2tKUQC"),
            ("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC?si=abc123&utm_source=copy", "track", "spotify:track:4uLU6hMCjMI75M1A2tKUQC"),
            ("spotify:track:4uLU6hMCjMI75M1A2tKUQC", "track", "spotify:track:4uLU6hMCjMI75M1A2tKUQC"),
            ("spotify:album:1DFixLWuPkv3KT3TnV35m3", "album", "spotify:album:1DFixLWuPkv3KT3TnV35m3")
        ]
        for (input, kind, id) in items {
            XCTAssertEqual(LinkParser.parseSpotify(input), .item(kind: kind, id: id), input)
        }
    }

    func testSpotifyFailures() {
        assertSpotifyFailure("kite assembly mineral lines", reason: "not-link", message: "")
        assertSpotifyFailure("", reason: "empty", message: "")
        assertSpotifyFailure("example.com/track/4uLU6hMCjMI75M1A2tKUQC", reason: "not-link", message: "")
        assertSpotifyFailure(
            "https://example.com/track/4uLU6hMCjMI75M1A2tKUQC",
            reason: "host", message: "Only Spotify links are supported."
        )
        assertSpotifyFailure(
            "https://music.youtube.com/playlist?list=PL123",
            reason: "host", message: "Only Spotify links are supported."
        )
        assertSpotifyFailure(
            "https://spotify.link/abc123",
            reason: "host", message: "Only Spotify links are supported."
        )
        assertSpotifyFailure(
            "ftp://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC",
            reason: "scheme", message: "Only Spotify links are supported."
        )
        assertSpotifyFailure(
            "https://open.spotify.com/episode/4uLU6hMCjMI75M1A2tKUQC",
            reason: "no-item", message: "That link is not a track, album, playlist or artist."
        )
        assertSpotifyFailure(
            "https://open.spotify.com/show/4uLU6hMCjMI75M1A2tKUQC",
            reason: "no-item", message: "That link is not a track, album, playlist or artist."
        )
        assertSpotifyFailure(
            "https://open.spotify.com/",
            reason: "no-item", message: "That link has no track, album, playlist or artist."
        )
        assertSpotifyFailure(
            "https://open.spotify.com/embed/",
            reason: "no-item", message: "That link has no track, album, playlist or artist."
        )
        assertSpotifyFailure(
            "https://open.spotify.com/track/not a valid id!",
            reason: "bad-id", message: "That does not look like a valid Spotify id."
        )
        assertSpotifyFailure(
            "spotify:track",
            reason: "invalid", message: "That does not look like a Spotify link."
        )
        assertSpotifyFailure(
            "spotify:episode:4uLU6hMCjMI75M1A2tKUQC",
            reason: "no-item", message: "That link is not a track, album, playlist or artist."
        )
        assertSpotifyFailure(
            "https://user:pass@open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC",
            reason: "invalid", message: "Paste a public share link without login details."
        )
    }
}
