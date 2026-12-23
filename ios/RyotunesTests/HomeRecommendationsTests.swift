import Foundation
import XCTest
@testable import Ryotunes

/// Pass 8 "Picked for you" ranking tests. Pure and deterministic; no database
/// or network is involved.
final class HomeRecommendationsTests: XCTestCase {

    // MARK: - Fixtures and helpers

    private func item(
        _ id: String,
        kind: BrowseItemKind = .song,
        title: String? = nil,
        subtitle: String? = "Artist",
        artwork: Bool = true
    ) -> BrowseItem {
        BrowseItem(
            id: id,
            kind: kind,
            title: title ?? id,
            subtitle: subtitle,
            thumbnailURL: artwork ? URL(string: "https://example.com/\(id).jpg") : nil,
            provider: .youtube
        )
    }

    private func recentTrack(_ id: String) -> Track {
        Track(id: id, title: id, artists: ["Artist"], duration: 180, source: .youtube)
    }

    private func ids(_ items: [BrowseItem]) -> [String] {
        items.map(\.id)
    }

    // MARK: - Tests

    func testRankEmptyInput() {
        XCTAssertTrue(PickedForYou.rank(
            items: [],
            recentTracks: [],
            topArtists: [],
            now: Date(timeIntervalSince1970: 1_000)
        ).isEmpty)
    }

    func testRankFiltersUnusableAndDedupesByID() {
        let items = [
            item("", title: "Empty id"),
            item("blank", title: "   \n "),
            item("station", kind: .station, title: "Station"),
            item("a", title: "First A"),
            item("a", title: "Second A"),
            item("b", kind: .album),
            item("c", kind: .playlist),
            item("d", kind: .artist)
        ]

        let ranked = PickedForYou.rank(
            items: items,
            recentTracks: [],
            topArtists: [],
            now: Date(timeIntervalSince1970: 1_000)
        )
        XCTAssertEqual(ids(ranked), ["a", "d", "b", "c"])
        XCTAssertEqual(ranked.first?.title, "First A")
    }

    func testRankCapsOutputAtTwelve() {
        let items = (0..<20).map { index in
            item(String(format: "item-%02d", index), subtitle: nil)
        }

        let ranked = PickedForYou.rank(
            items: items,
            recentTracks: [],
            topArtists: [],
            now: Date(timeIntervalSince1970: 1_000)
        )
        XCTAssertEqual(ranked.count, PickedForYou.maxItems)
        XCTAssertEqual(ranked.count, 12)
        XCTAssertEqual(ids(ranked), (0..<12).map { String(format: "item-%02d", $0) })
    }

    func testRankPrefersArtistAffinity() {
        let items = [
            item("unmatched", subtitle: "Gamma"),
            item("matched", subtitle: "Alpha, Someone"),
            item("partial", subtitle: "Beta & Other")
        ]
        let artists = [
            ArtistPlayCount(name: "Alpha", plays: 10),
            ArtistPlayCount(name: "Beta", plays: 5)
        ]

        let ranked = PickedForYou.rank(
            items: items,
            recentTracks: [],
            topArtists: artists,
            now: Date(timeIntervalSince1970: 1_000)
        )
        XCTAssertEqual(ids(ranked), ["matched", "partial", "unmatched"])
    }

    func testRankMatchesFirstArtistCaseInsensitively() {
        let items = [
            item("plain", subtitle: "Beta"),
            item("comma", subtitle: "ALPHA, Guest"),
            item("amp", subtitle: "alpha & Guest"),
            item("feat", subtitle: "Alpha feat. Guest")
        ]
        let artists = [ArtistPlayCount(name: "Alpha", plays: 10)]

        let ranked = PickedForYou.rank(
            items: items,
            recentTracks: [],
            topArtists: artists,
            now: Date(timeIntervalSince1970: 1_000)
        )
        XCTAssertEqual(ids(ranked), ["comma", "amp", "feat", "plain"])
    }

    func testRankPenalizesMissingArtwork() {
        let items = [
            item("no-art", subtitle: nil, artwork: false),
            item("with-art", subtitle: nil, artwork: true)
        ]

        let ranked = PickedForYou.rank(
            items: items,
            recentTracks: [],
            topArtists: [],
            now: Date(timeIntervalSince1970: 1_000)
        )
        XCTAssertEqual(ids(ranked), ["with-art", "no-art"])
    }

    func testRankPenalizesRecentTracks() {
        let items = [
            item("A", subtitle: "X"),
            item("B", subtitle: "X"),
            item("C", subtitle: "X")
        ]

        let ranked = PickedForYou.rank(
            items: items,
            recentTracks: [recentTrack("A")],
            topArtists: [],
            now: Date(timeIntervalSince1970: 1_000)
        )
        XCTAssertEqual(ids(ranked), ["B", "C", "A"])
    }

    func testRankMMRDemotesRepeatedArtist() {
        let items = [
            item("a1", subtitle: "Alpha", artwork: true),
            item("a2", subtitle: "Alpha", artwork: false),
            item("x1", kind: .album, subtitle: "Delta", artwork: true)
        ]
        let artists = [ArtistPlayCount(name: "Alpha", plays: 10)]

        let ranked = PickedForYou.rank(
            items: items,
            recentTracks: [],
            topArtists: artists,
            now: Date(timeIntervalSince1970: 1_000)
        )
        // Pure relevance would put a2 (0.5245) ahead of x1 (0.4018); the MMR
        // same-artist penalty (similarity 1) lets x1 through instead.
        XCTAssertEqual(ids(ranked), ["a1", "x1", "a2"])
    }

    func testRankCapsPoolAtThreeHundredInInputOrder() {
        var items = (0..<300).map { index in
            item(String(format: "filler-%03d", index), subtitle: nil, artwork: false)
        }
        items.append(item("target", subtitle: "Alpha", artwork: true))
        let artists = [ArtistPlayCount(name: "Alpha", plays: 10)]

        let ranked = PickedForYou.rank(
            items: items,
            recentTracks: [],
            topArtists: artists,
            now: Date(timeIntervalSince1970: 1_000)
        )
        XCTAssertEqual(ranked.count, 12)
        XCTAssertFalse(ids(ranked).contains("target"))
    }

    func testRankIsDeterministicAndIgnoresClock() {
        let items = [
            item("one", subtitle: "Alpha"),
            item("two", subtitle: "Beta"),
            item("three", kind: .album, subtitle: "Alpha"),
            item("four", kind: .playlist, subtitle: nil)
        ]
        let artists = [
            ArtistPlayCount(name: "Alpha", plays: 4),
            ArtistPlayCount(name: "Beta", plays: 2)
        ]
        let recents = [recentTrack("two")]

        let first = PickedForYou.rank(
            items: items,
            recentTracks: recents,
            topArtists: artists,
            now: Date(timeIntervalSince1970: 1_000)
        )
        let second = PickedForYou.rank(
            items: items,
            recentTracks: recents,
            topArtists: artists,
            now: Date(timeIntervalSince1970: 999_999)
        )
        XCTAssertEqual(ids(first), ids(second))
        XCTAssertEqual(first, second)
        XCTAssertEqual(Set(ids(first)), Set(["one", "two", "three", "four"]))
    }
}
