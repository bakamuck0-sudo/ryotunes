import Foundation
import XCTest
@testable import Ryotunes

private func remoteDecode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

private func remoteJSON(_ json: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
}

final class RemoteModelsTests: XCTestCase {

    private let trackJSON = """
    {
      "video_id": "sc:123",
      "title": "Song",
      "artists": "A, B",
      "artist_id": "a1",
      "artist_runs": [{"text": "A", "id": "a1"}, {"text": "B"}],
      "album": "Alb",
      "album_id": "alb1",
      "duration": "3:45",
      "thumbnail": "https://example.com/art.jpg",
      "set_video_id": "sv1",
      "rating": "like",
      "queued": true,
      "queued_end": true,
      "autoplay": true,
      "is_video": false,
      "is_upload": false,
      "explicit": true,
      "unknown_extra": "kept"
    }
    """

    // MARK: - Track

    func testTrackDecodesGoShapeAndPreservesRawJSON() throws {
        let track = try remoteDecode(RemoteTrack.self, trackJSON)

        XCTAssertEqual(track.videoID, "sc:123")
        XCTAssertEqual(track.id, "sc:123")
        XCTAssertEqual(track.title, "Song")
        XCTAssertEqual(track.artists, "A, B")
        XCTAssertEqual(track.artistsList, ["A", "B"])
        XCTAssertEqual(track.displayArtists, "A, B")
        XCTAssertEqual(track.displayTitle, "Song")
        XCTAssertEqual(track.artistID, "a1")
        XCTAssertEqual(track.artistRuns?.count, 2)
        XCTAssertEqual(track.album, "Alb")
        XCTAssertEqual(track.albumID, "alb1")
        XCTAssertEqual(track.duration, "3:45")
        XCTAssertEqual(track.durationSeconds, 225, accuracy: 0.001)
        XCTAssertEqual(track.thumbnail, "https://example.com/art.jpg")
        XCTAssertEqual(track.artworkURL?.absoluteString, "https://example.com/art.jpg")
        XCTAssertEqual(track.setVideoID, "sv1")
        XCTAssertEqual(track.rating, "like")
        XCTAssertEqual(track.ratingValue, .like)
        XCTAssertEqual(track.appRating, .liked)
        XCTAssertTrue(track.queued)
        XCTAssertTrue(track.queuedEnd)
        XCTAssertTrue(track.autoplay)
        XCTAssertFalse(track.isVideo)
        XCTAssertFalse(track.isUpload)
        XCTAssertTrue(track.explicit)
        XCTAssertEqual(track.source, .soundcloud)

        XCTAssertEqual(track.raw["unknown_extra"]?.stringValue, "kept")
        XCTAssertEqual(track.jsonValue, track.raw)

        let reencoded = try JSONEncoder().encode(track)
        let roundTrip = try JSONDecoder().decode(JSONValue.self, from: reencoded)
        XCTAssertEqual(roundTrip, track.raw)
    }

    func testTrackManualInitAndDisplayFallbacks() throws {
        let track = RemoteTrack(videoID: "dQw4w9WgXcQ", title: "", artists: "")
        XCTAssertEqual(track.displayTitle, "Untitled")
        XCTAssertEqual(track.displayArtists, "Unknown artist")
        XCTAssertEqual(track.durationSeconds, 0)
        XCTAssertNil(track.artworkURL)
        XCTAssertEqual(track.source, .youtube)
        XCTAssertEqual(track.appRating, .none)

        let value = track.jsonValue
        XCTAssertEqual(value["video_id"]?.stringValue, "dQw4w9WgXcQ")
        XCTAssertEqual(value["title"]?.stringValue, "")
        XCTAssertEqual(value["artists"]?.stringValue, "")
        XCTAssertEqual(value["queued"]?.boolValue, false)
        XCTAssertEqual(value["autoplay"]?.boolValue, false)
    }

    func testSourceInferenceAndDurationParsing() {
        XCTAssertEqual(RemoteTrack.source(forID: "sc:123"), .soundcloud)
        XCTAssertEqual(RemoteTrack.source(forID: "tidal:123"), .tidal)
        XCTAssertEqual(RemoteTrack.source(forID: "spotify:track:123"), .spotify)
        XCTAssertEqual(RemoteTrack.source(forID: "LOCAL:Album/01.flac"), .local)
        XCTAssertEqual(RemoteTrack.source(forID: "RYOTUNES_RADIO:uuid"), .radio)
        XCTAssertEqual(RemoteTrack.source(forID: "dQw4w9WgXcQ"), .youtube)

        XCTAssertEqual(RemoteTrack.durationSeconds(from: "3:45") ?? -1, 225)
        XCTAssertEqual(RemoteTrack.durationSeconds(from: "1:02:03") ?? -1, 3723)
        XCTAssertEqual(RemoteTrack.durationSeconds(from: "45") ?? -1, 45)
        XCTAssertNil(RemoteTrack.durationSeconds(from: ""))
        XCTAssertNil(RemoteTrack.durationSeconds(from: "bad"))
        XCTAssertNil(RemoteTrack.durationSeconds(from: nil))
    }

    // MARK: - Playback and queue

    func testPlaybackSnapshotDecodesCamelCasePlaybackTrack() throws {
        let json = """
        {
          "now": {
            "isUpload": true,
            "videoId": "tidal:99",
            "title": "Now",
            "artists": "X, Y",
            "artistId": null,
            "artistRuns": null,
            "thumbnail": "https://example.com/now.jpg",
            "duration": "2:00",
            "streamClient": "WEB_REMIX",
            "rating": "dislike"
          },
          "paused": false,
          "position": 12.5,
          "duration": 120,
          "volume": 80,
          "stopAfterCurrent": true
        }
        """
        let snapshot = try remoteDecode(RemotePlaybackSnapshot.self, json)
        let now = try XCTUnwrap(snapshot.now)
        XCTAssertTrue(now.isUpload)
        XCTAssertEqual(now.videoID, "tidal:99")
        XCTAssertEqual(now.id, "tidal:99")
        XCTAssertEqual(now.title, "Now")
        XCTAssertEqual(now.artistsList, ["X", "Y"])
        XCTAssertEqual(now.displayArtists, "X, Y")
        XCTAssertEqual(now.durationSeconds, 120)
        XCTAssertEqual(now.artworkURL?.absoluteString, "https://example.com/now.jpg")
        XCTAssertEqual(now.source, .tidal)
        XCTAssertEqual(now.ratingValue, .dislike)
        XCTAssertEqual(now.appRating, .disliked)
        XCTAssertFalse(snapshot.paused)
        XCTAssertEqual(snapshot.position, 12.5)
        XCTAssertEqual(snapshot.duration, 120)
        XCTAssertEqual(snapshot.volume, 80)
        XCTAssertTrue(snapshot.stopAfterCurrent)

        let empty = try remoteDecode(
            RemotePlaybackSnapshot.self,
            """
            {"now": null, "paused": true, "position": 0, "duration": 0, "volume": 100, "stopAfterCurrent": false}
            """
        )
        XCTAssertNil(empty.now)
        XCTAssertTrue(empty.paused)
    }

    func testQueueSnapshotAndIndexDecode() throws {
        let queueJSON = """
        {
          "items": [{
            "video_id": "v1",
            "title": "One",
            "artists": "A",
            "queued": false,
            "queued_end": false,
            "autoplay": false,
            "is_video": false,
            "is_upload": false,
            "explicit": false
          }],
          "currentIndex": 0,
          "playedFrom": 0,
          "shuffle": true,
          "repeat": "all",
          "sourceName": "Mix"
        }
        """
        let queue = try remoteDecode(RemoteQueueSnapshot.self, queueJSON)
        XCTAssertEqual(queue.items.count, 1)
        XCTAssertEqual(queue.items[0].videoID, "v1")
        XCTAssertEqual(queue.currentIndex, 0)
        XCTAssertEqual(queue.playedFrom, 0)
        XCTAssertTrue(queue.shuffle)
        XCTAssertEqual(queue.repeatMode, .all)
        XCTAssertEqual(queue.sourceName, "Mix")

        let indexJSON = """
        {
          "currentIndex": 1,
          "playedFrom": 0,
          "shuffle": false,
          "repeat": "one",
          "sourceName": null,
          "current": {
            "video_id": "v2",
            "title": "Two",
            "artists": "B",
            "queued": false,
            "queued_end": false,
            "autoplay": false,
            "is_video": false,
            "is_upload": false,
            "explicit": false
          }
        }
        """
        let index = try remoteDecode(RemoteQueueIndex.self, indexJSON)
        XCTAssertEqual(index.currentIndex, 1)
        XCTAssertEqual(index.repeatMode, .one)
        XCTAssertNil(index.sourceName)
        XCTAssertEqual(index.current?.videoID, "v2")
    }

    func testSnapshotDecodesSubsetAndIgnoresExtraSections() throws {
        let json = """
        {
          "playback": {
            "now": null,
            "paused": true,
            "position": 0,
            "duration": 0,
            "volume": 55,
            "stopAfterCurrent": false
          },
          "queue": {
            "items": [],
            "currentIndex": -1,
            "playedFrom": 0,
            "shuffle": false,
            "repeat": "off",
            "sourceName": null
          },
          "provider": "spotify",
          "settings": {"quality": "HIGH", "autoplay": "true"},
          "auth": {"signedIn": false},
          "downloads": {"entries": []}
        }
        """
        let snapshot = try remoteDecode(RemoteSnapshot.self, json)
        XCTAssertEqual(snapshot.provider, .spotify)
        XCTAssertEqual(snapshot.settings["quality"], "HIGH")
        XCTAssertEqual(snapshot.settings["autoplay"], "true")
        XCTAssertEqual(snapshot.playback.volume, 55)
        XCTAssertTrue(snapshot.playback.paused)
        XCTAssertEqual(snapshot.queue.currentIndex, -1)
        XCTAssertEqual(snapshot.queue.repeatMode, .off)
    }

    // MARK: - Browse and pages

    func testBrowseFeedShelfAndCardsDecode() throws {
        let json = """
        {
          "chips": [{"title": "Energize", "params": "p1"}],
          "sections": [{
            "title": "Quick picks",
            "titleIsArtist": false,
            "items": [{
              "kind": "playlist",
              "id": "VL123",
              "title": "Mix",
              "subtitle": "12 songs",
              "thumbnail": "https://example.com/mix.jpg",
              "duration": "1:00:00",
              "artistRuns": [{"text": "Curator"}],
              "playCount": "1M",
              "isVideo": false,
              "isUpload": false,
              "explicit": false,
              "editable": true,
              "owned": true,
              "rating": "like"
            }],
            "moreBrowseId": "MPLYt",
            "moreParams": "mp"
          }],
          "continuation": "tok"
        }
        """
        let feed = try remoteDecode(RemoteFeed.self, json)
        XCTAssertEqual(feed.chips.count, 1)
        XCTAssertEqual(feed.chips[0].title, "Energize")
        XCTAssertEqual(feed.sections.count, 1)
        let shelf = feed.sections[0]
        XCTAssertEqual(shelf.title, "Quick picks")
        XCTAssertFalse(shelf.titleIsArtist)
        XCTAssertEqual(shelf.moreBrowseID, "MPLYt")
        XCTAssertEqual(shelf.moreParams, "mp")
        XCTAssertEqual(feed.continuation, "tok")
        XCTAssertFalse(feed.isEmpty)

        let item = shelf.items[0]
        XCTAssertEqual(item.kind, "playlist")
        XCTAssertEqual(item.browseKind, .playlist)
        XCTAssertEqual(item.displayTitle, "Mix")
        XCTAssertEqual(item.displaySubtitle, "12 songs")
        XCTAssertEqual(item.durationSeconds, 3600)
        XCTAssertEqual(item.artistsList, ["Curator"])
        XCTAssertEqual(item.artworkURL?.absoluteString, "https://example.com/mix.jpg")
        XCTAssertEqual(item.source, .youtube)
        XCTAssertEqual(item.ratingValue, .like)
        XCTAssertTrue(item.editable)
        XCTAssertTrue(item.owned)
        XCTAssertEqual(item.playCount, "1M")
    }

    func testPlaylistPageArtistPageAndSearchShapesDecode() throws {
        let playlistJSON = """
        {
          "title": "My List",
          "subtitle": "Me",
          "thumbnail": "https://example.com/t.jpg",
          "description": "desc",
          "privacy": "PRIVATE",
          "cover": "https://example.com/c.jpg",
          "items": [\(trackJSON)],
          "continuation": null,
          "owned": true,
          "collaborative": false,
          "sortMenu": {"selected": "newest", "editable": true},
          "total": 42
        }
        """
        let playlist = try remoteDecode(RemotePlaylistPage.self, playlistJSON)
        XCTAssertEqual(playlist.displayTitle, "My List")
        XCTAssertEqual(playlist.displaySubtitle, "Me")
        XCTAssertEqual(playlist.displayThumbnail, "https://example.com/c.jpg")
        XCTAssertEqual(playlist.artworkURL?.absoluteString, "https://example.com/c.jpg")
        XCTAssertEqual(playlist.items.count, 1)
        XCTAssertEqual(playlist.items[0].videoID, "sc:123")
        XCTAssertTrue(playlist.owned)
        XCTAssertEqual(playlist.sortMenu?.selected, "newest")
        XCTAssertEqual(playlist.sortMenu?.editable, true)
        XCTAssertEqual(playlist.total, 42)

        let artistJSON = """
        {
          "name": "Band",
          "thumbnail": "https://example.com/band.jpg",
          "description": "d",
          "subscribers": "10K",
          "monthlyListeners": "2M",
          "channelId": "UC1",
          "subscribed": true,
          "radioPlaylistId": "RD1",
          "topSongs": [\(trackJSON)],
          "topSongsId": "UC1",
          "sections": [{
            "title": "Albums",
            "items": [{"kind": "album", "id": "MPRE1", "title": "Album"}],
            "moreBrowseId": "M",
            "moreParams": "p"
          }]
        }
        """
        let artist = try remoteDecode(RemoteArtistPage.self, artistJSON)
        XCTAssertEqual(artist.displayName, "Band")
        XCTAssertEqual(artist.artworkURL?.absoluteString, "https://example.com/band.jpg")
        XCTAssertEqual(artist.channelID, "UC1")
        XCTAssertTrue(artist.subscribed)
        XCTAssertEqual(artist.radioPlaylistID, "RD1")
        XCTAssertEqual(artist.topSongs.count, 1)
        XCTAssertEqual(artist.sections.count, 1)
        XCTAssertEqual(artist.sections[0].items[0].browseKind, .album)

        let searchPage = try remoteDecode(
            RemoteSearchPage.self,
            "{\"items\":[\(trackJSON)],\"continuation\":\"next\"}"
        )
        XCTAssertEqual(searchPage.items.count, 1)
        XCTAssertEqual(searchPage.continuation, "next")

        let cardsPage = try remoteDecode(
            RemoteCardsPage.self,
            "{\"items\":[{\"kind\":\"album\",\"id\":\"MPRE1\",\"title\":\"Album\"}],\"continuation\":null}"
        )
        XCTAssertEqual(cardsPage.items.count, 1)
        XCTAssertEqual(cardsPage.items[0].browseKind, .album)

        let searchAll = try remoteDecode(
            RemoteSearchAll.self,
            """
            {
              "top": [{"kind": "song", "id": "v1", "title": "Top"}],
              "songs": [{"kind": "song", "id": "v1", "title": "Song"}],
              "albums": [{"kind": "album", "id": "MPRE1", "title": "Album"}],
              "artists": [{"kind": "artist", "id": "UC1", "title": "Artist"}],
              "playlists": [{"kind": "playlist", "id": "VL1", "title": "Playlist"}],
              "continuation": "more"
            }
            """
        )
        XCTAssertEqual(searchAll.top.count, 1)
        XCTAssertEqual(searchAll.songs.count, 1)
        XCTAssertEqual(searchAll.albums.count, 1)
        XCTAssertEqual(searchAll.artists.count, 1)
        XCTAssertEqual(searchAll.playlists.count, 1)
        XCTAssertEqual(searchAll.continuation, "more")
        XCTAssertFalse(searchAll.isEmpty)
    }

    func testLyricsDecode() throws {
        let json = """
        {
          "source": "LRCLIB",
          "synced": true,
          "instrumental": false,
          "lines": [{
            "time_ms": 1000,
            "end_time_ms": 2000,
            "text": "Hello",
            "words": [{"text": "Hel", "start_ms": 1000, "end_ms": 1500}],
            "translation": "Hola",
            "romanized": "H"
          }]
        }
        """
        let lyrics = try remoteDecode(RemoteLyrics.self, json)
        XCTAssertEqual(lyrics.source, "LRCLIB")
        XCTAssertTrue(lyrics.synced)
        XCTAssertFalse(lyrics.instrumental)
        XCTAssertEqual(lyrics.lines.count, 1)
        XCTAssertEqual(lyrics.lines[0].timeMS ?? 0, 1000)
        XCTAssertEqual(lyrics.lines[0].endTimeMS ?? 0, 2000)
        XCTAssertEqual(lyrics.lines[0].text, "Hello")
        XCTAssertEqual(lyrics.lines[0].words?.first?.startMS ?? 0, 1000)
        XCTAssertEqual(lyrics.lines[0].translation, "Hola")
        XCTAssertEqual(lyrics.lines[0].romanized, "H")
    }

    // MARK: - Events

    func testEventsDecodeAllContractPayloads() throws {
        XCTAssertEqual(
            RemoteEvent.decode(RemoteWireEvent(event: "position", data: .object(["position": .number(4.5)]))),
            .position(4.5)
        )
        XCTAssertEqual(
            RemoteEvent.decode(RemoteWireEvent(event: "duration", data: .object(["duration": .number(180)]))),
            .duration(180)
        )
        XCTAssertEqual(
            RemoteEvent.decode(RemoteWireEvent(event: "playback-state", data: .string("playing"))),
            .playbackState(.playing)
        )
        XCTAssertEqual(
            RemoteEvent.decode(RemoteWireEvent(event: "playback-state", data: .string("paused"))),
            .playbackState(.paused)
        )
        XCTAssertEqual(
            RemoteEvent.decode(RemoteWireEvent(event: "volume", data: .number(37))),
            .volume(37)
        )
        XCTAssertEqual(
            RemoteEvent.decode(RemoteWireEvent(event: "stop-after-current", data: .bool(true))),
            .stopAfterCurrent(true)
        )
        XCTAssertEqual(
            RemoteEvent.decode(RemoteWireEvent(event: "provider-changed", data: .object(["provider": .string("tidal")]))),
            .providerChanged(.tidal)
        )
        XCTAssertEqual(
            RemoteEvent.decode(RemoteWireEvent(event: "library-changed", data: .object(["id": .string("PL1")]))),
            .libraryChanged("PL1")
        )
        XCTAssertEqual(
            RemoteEvent.decode(RemoteWireEvent(event: "now-playing", data: .null)),
            .nowPlaying(nil)
        )
        let unknownData = JSONValue.object(["x": .number(1)])
        XCTAssertEqual(
            RemoteEvent.decode(RemoteWireEvent(event: "mystery", data: unknownData)),
            .unknown(name: "mystery", data: unknownData)
        )
    }

    func testEventsDecodeStructuredPayloadsAndLines() throws {
        let nowJSON = """
        {
          "videoId": "v1",
          "title": "Now",
          "artists": "A",
          "thumbnail": null,
          "duration": "2:00",
          "streamClient": "WEB_REMIX"
        }
        """
        let nowEvent = RemoteEvent.decode(
            RemoteWireEvent(event: "now-playing", data: try remoteJSON(nowJSON))
        )
        guard case .nowPlaying(let track?) = nowEvent else {
            XCTFail("expected now-playing track")
            return
        }
        XCTAssertEqual(track.videoID, "v1")
        XCTAssertEqual(track.durationSeconds, 120)

        let queueJSON = """
        {
          "items": [],
          "currentIndex": 2,
          "playedFrom": 0,
          "shuffle": false,
          "repeat": "off",
          "sourceName": null
        }
        """
        let queue = try remoteDecode(RemoteQueueSnapshot.self, queueJSON)
        XCTAssertEqual(
            RemoteEvent.decode(RemoteWireEvent(event: "queue-changed", data: try remoteJSON(queueJSON))),
            .queueChanged(queue)
        )

        let indexJSON = """
        {"currentIndex": 2, "playedFrom": 0, "shuffle": false, "repeat": "off", "sourceName": null}
        """
        let index = try remoteDecode(RemoteQueueIndex.self, indexJSON)
        XCTAssertEqual(
            RemoteEvent.decode(RemoteWireEvent(event: "queue-index", data: try remoteJSON(indexJSON))),
            .queueIndex(index)
        )

        let line = Data("{\"event\":\"position\",\"data\":{\"position\":9.5}}".utf8)
        let incoming = try RemoteWireCodec.decodeIncoming(line)
        guard case .event(let wire) = incoming else {
            XCTFail("expected event envelope")
            return
        }
        XCTAssertEqual(RemoteEvent.decode(wire), .position(9.5))
    }
}
