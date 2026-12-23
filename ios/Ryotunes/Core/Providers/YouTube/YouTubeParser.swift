import Foundation

// MARK: - Search filters

/// YouTube Music search `params` tokens (mirror Go `browse.go` constants).
/// They are sent verbatim in the JSON body (already percent-encoded `=`).
enum YouTubeSearchFilter {
    static let songs = "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
    static let albums = "EgWKAQIYAWoKEAkQChAFEAMQBA%3D%3D"
    static let artists = "EgWKAQIgAWoKEAkQChAFEAMQBA%3D%3D"
    static let playlists = "EgeKAQQoAEABagoQAxAEEAoQCRAF"
}

// MARK: - Intermediate parse rows

struct YTTrackRow {
    let track: Track
    let isVideo: Bool
    let setVideoID: String?
}

struct YTBrowseRow {
    let item: BrowseItem
    let isVideo: Bool
}

struct YTShelf {
    let title: String
    let rows: [YTBrowseRow]
}

// MARK: - Parser

/// YouTube Music InnerTube response parsing (mirrors Go
/// `internal/provider/youtube/parser.go`).
///
/// Works on `JSONSerialization` trees with an ordered walk (sorted dictionary
/// keys, array order preserved) so results stay deterministic. Track ids are
/// raw video ids (no prefix), `source = .youtube`.
enum YouTubeParser {

    /// `setVideoId` YouTube assigns to recommendation rows that are not real
    /// playlist members.
    static let playlistSetSentinel = "to_be_updated_by_client"

    static let headerRendererKeys = [
        "musicDetailHeaderRenderer",
        "musicEditablePlaylistDetailHeaderRenderer",
        "musicImmersiveHeaderRenderer",
        "musicVisualHeaderRenderer",
        "musicResponsiveHeaderRenderer"
    ]

    // MARK: - Generic helpers

    static func deepText(_ value: Any?) -> String {
        if let text = value as? String { return text }
        guard let map = value as? [String: Any] else { return "" }
        if let simple = map["simpleText"] as? String { return simple }
        if let rawRuns = map["runs"] as? [Any] {
            var result = ""
            for raw in rawRuns {
                if let run = raw as? [String: Any], let text = run["text"] as? String {
                    result += text
                }
            }
            return result
        }
        return ""
    }

    static func textRuns(_ value: Any?) -> [[String: Any]] {
        guard let map = value as? [String: Any], let raw = map["runs"] as? [Any] else { return [] }
        return raw.compactMap { $0 as? [String: Any] }
    }

    /// All `runs` arrays found anywhere under `value`, in walk order.
    static func runs(in value: Any?) -> [[String: Any]] {
        var result: [[String: Any]] = []
        YTWalk.ordered(value) { map in
            guard let raw = map["runs"] as? [Any] else { return }
            for item in raw {
                if let run = item as? [String: Any] {
                    result.append(run)
                }
            }
        }
        return result
    }

    /// First non-empty text found walking `value` (mirrors Go `findFirstText`).
    static func firstText(_ value: Any?) -> String {
        var result = ""
        YTWalk.ordered(value) { map in
            if result.isEmpty {
                let text = deepText(map)
                if !text.isEmpty { result = text }
            }
        }
        return result
    }

    /// First non-empty string stored under any of `keys`, walking in order
    /// (key priority first, then document order — mirrors Go `findString`).
    static func findString(_ value: Any?, keys: [String]) -> String? {
        for key in keys {
            var found: String?
            YTWalk.ordered(value) { map in
                if found == nil, let text = YTJSON.nonEmptyString(map[key]) {
                    found = text
                }
            }
            if let found { return found }
        }
        return nil
    }

    /// First non-empty `deepText(map[key])` found walking `value`
    /// (mirrors Go `findTextForKey`).
    static func text(forKey key: String, in value: Any?) -> String {
        var result = ""
        YTWalk.ordered(value) { map in
            if result.isEmpty {
                let text = deepText(map[key])
                if !text.isEmpty { result = text }
            }
        }
        return result
    }

    static func findBool(_ value: Any?, key: String) -> Bool {
        var result = false
        YTWalk.ordered(value) { map in
            if YTJSON.bool(map[key]) { result = true }
        }
        return result
    }

    static func findByLabel(_ value: Any?, label: String) -> String {
        var result = ""
        YTWalk.ordered(value) { map in
            guard result.isEmpty else { return }
            guard YTJSON.string(map["musicPageType"]) == label else { return }
            let text = deepText(map)
            if !text.isEmpty { result = text }
        }
        return result
    }

    /// Ordered walk collecting `videoId`, `browseId` and `params` strings
    /// (mirrors Go `endpointIDs`).
    static func endpointIDs(_ value: Any?) -> (videoID: String?, browseID: String?, params: String?) {
        var videoID: String?
        var browseID: String?
        var params: String?
        YTWalk.ordered(value) { map in
            if videoID == nil, let text = YTJSON.nonEmptyString(map["videoId"]) { videoID = text }
            if browseID == nil, let text = YTJSON.nonEmptyString(map["browseId"]) { browseID = text }
            if params == nil, let text = YTJSON.nonEmptyString(map["params"]) { params = text }
        }
        return (videoID, browseID, params)
    }

    // MARK: - Thumbnails

    /// Largest thumbnail of one `thumbnails` array, with the cover URL
    /// upgraded (see `YouTubeArt.upgrade`). Later entries win width ties.
    static func thumbnailAt(_ value: Any?) -> String? {
        guard let raw = value as? [Any] else { return nil }
        var bestURL: String?
        var bestWidth = -1
        for item in raw {
            guard let thumb = item as? [String: Any] else { continue }
            guard let url = YTJSON.nonEmptyString(thumb["url"]) else { continue }
            let width = YTJSON.int(thumb["width"]) ?? 0
            if width >= bestWidth {
                bestWidth = width
                bestURL = url
            }
        }
        return YouTubeArt.upgrade(bestURL)
    }

    /// Thumbnail from a `thumbnail` / `thumbnailRenderer` field, which may
    /// wrap `musicThumbnailRenderer`.
    static func thumbnail(fromThumbnailField value: Any?) -> String? {
        guard let dict = value as? [String: Any] else { return nil }
        if let music = dict["musicThumbnailRenderer"] as? [String: Any] {
            if let nested = music["thumbnail"] as? [String: Any], let url = thumbnailAt(nested["thumbnails"]) {
                return url
            }
            if let url = thumbnailAt(music["thumbnails"]) { return url }
        }
        if let url = thumbnailAt(dict["thumbnails"]) { return url }
        return nil
    }

    /// Cover of one renderer: reads the renderer's own thumbnail fields first
    /// so a nested artist avatar or menu icon cannot win (mirrors Go
    /// `itemThumbnail`).
    static func itemThumbnail(_ renderer: [String: Any]) -> String? {
        if let url = thumbnail(fromThumbnailField: renderer["thumbnail"]) { return url }
        if let url = thumbnail(fromThumbnailField: renderer["thumbnailRenderer"]) { return url }
        var ordered: String?
        YTWalk.ordered(renderer) { map in
            if ordered == nil, let raw = map["thumbnails"] as? [Any] {
                ordered = thumbnailAt(raw)
            }
        }
        return ordered
    }

    /// Last thumbnail URL found walking `value` (mirrors Go `deepThumbnail`).
    static func deepThumbnail(in value: Any?) -> String? {
        var result: String?
        YTWalk.ordered(value) { map in
            guard let raw = map["thumbnails"] as? [Any] else { return }
            for item in raw {
                if let thumb = item as? [String: Any], let url = YTJSON.nonEmptyString(thumb["url"]) {
                    result = YouTubeArt.upgrade(url)
                }
            }
        }
        return result
    }

    // MARK: - Video flag

    /// True for music-video rows (`isVideo` or a `musicVideoType` other than
    /// `…ATV`), which search/home/artist/next filter out.
    static func detectIsVideo(_ renderer: [String: Any]) -> Bool {
        if findBool(renderer, key: "isVideo") { return true }
        let type = (findString(renderer, keys: ["musicVideoType"]) ?? "").uppercased()
        return !type.isEmpty && !type.contains("ATV")
    }

    // MARK: - Tracks

    static func findDuration(_ value: Any?) -> String? {
        for run in runs(in: value) {
            if let text = YTJSON.string(run["text"]), YouTubeDuration.isDuration(text) {
                return text
            }
        }
        return nil
    }

    static func parseTrackRow(_ renderer: [String: Any]) -> YTTrackRow? {
        let ids = endpointIDs(renderer)
        var videoID = ids.videoID ?? ""
        if videoID.isEmpty {
            videoID = YTJSON.nonEmptyString(renderer["videoId"]) ?? ""
        }
        guard !videoID.isEmpty else { return nil }

        var title = ""
        var artistRuns: [(text: String, id: String)] = []
        var album: String?
        var albumID: String?
        var durationText: String?

        if let columns = renderer["flexColumns"] as? [Any] {
            for (index, raw) in columns.enumerated() {
                guard let column = raw as? [String: Any] else { continue }
                let columnText = firstText(column)
                if index == 0 { title = columnText }
                for run in runs(in: column) {
                    let label = YTJSON.string(run["text"]) ?? ""
                    let browseID = endpointIDs(run).browseID ?? ""
                    if browseID.hasPrefix("UC") {
                        if !label.isEmpty { artistRuns.append((text: label, id: browseID)) }
                    } else if browseID.hasPrefix("MPRE") || browseID.hasPrefix("OLAK") {
                        if !label.isEmpty {
                            album = label
                            albumID = browseID
                        }
                    } else if YouTubeDuration.isDuration(label) {
                        durationText = label
                    }
                }
            }
        }

        // `playlistPanelVideoRenderer` (next / radio) carries the artist in
        // longBylineText / shortBylineText instead of flexColumns.
        if artistRuns.isEmpty {
            for key in ["longBylineText", "shortBylineText"] {
                guard let value = renderer[key] else { continue }
                var bylineRuns: [(text: String, id: String)] = []
                for run in runs(in: value) {
                    let browseID = endpointIDs(run).browseID ?? ""
                    guard browseID.hasPrefix("UC") else { continue }
                    let label = YTJSON.string(run["text"]) ?? ""
                    if !label.isEmpty { bylineRuns.append((text: label, id: browseID)) }
                }
                if !bylineRuns.isEmpty {
                    artistRuns = bylineRuns
                    break
                }
            }
        }

        if title.isEmpty { title = deepText(renderer["title"]) }
        if title.isEmpty { title = findString(renderer, keys: ["title"]) ?? "" }
        if title.isEmpty {
            for run in runs(in: renderer) {
                let label = YTJSON.string(run["text"]) ?? ""
                if !label.isEmpty && !YouTubeDuration.isDuration(label) {
                    title = label
                    break
                }
            }
        }
        guard !title.isEmpty else { return nil }

        var artists = artistRuns.map { $0.text }
        var artistID: String? = artistRuns.first?.id
        if artists.isEmpty {
            let byLabel = findByLabel(renderer, label: "ARTIST")
            if !byLabel.isEmpty {
                artists = [byLabel]
                artistID = nil
            }
        }
        if let found = findDuration(renderer) { durationText = found }

        let rawSetVideoID = findString(renderer, keys: ["playlistSetVideoId", "setVideoId"])
        // The recommendation sentinel is never a real playlist row identity.
        let trackSetVideoID = rawSetVideoID == playlistSetSentinel ? nil : rawSetVideoID
        let track = Track(
            id: videoID,
            title: title,
            artists: artists,
            artistID: artistID,
            album: album ?? "",
            albumID: albumID,
            duration: durationText.flatMap { YouTubeDuration.seconds($0) } ?? 0,
            thumbnailURL: itemThumbnail(renderer),
            source: .youtube,
            setVideoID: trackSetVideoID
        )
        return YTTrackRow(
            track: track,
            isVideo: detectIsVideo(renderer),
            setVideoID: rawSetVideoID
        )
    }

    /// All track rows in document order (mirrors Go `parseTracks`).
    static func trackRows(in root: Any?) -> [YTTrackRow] {
        var rows: [YTTrackRow] = []
        var seen = Set<String>()
        YTWalk.ordered(root) { map in
            for key in ["musicResponsiveListItemRenderer", "playlistPanelVideoRenderer"] {
                guard let renderer = map[key] as? [String: Any],
                      let row = parseTrackRow(renderer) else { continue }
                let dedupeKey = row.track.id + "\u{0}" + (row.setVideoID ?? "")
                if seen.insert(dedupeKey).inserted {
                    rows.append(row)
                }
            }
        }
        return rows
    }

    /// Tracks with music-video rows filtered out (search / home / artist /
    /// next).
    static func tracks(from root: Any?) -> [Track] {
        trackRows(in: root).filter { !$0.isVideo }.map { $0.track }
    }

    // MARK: - Browse items

    static func itemNavigation(_ renderer: [String: Any]) -> [String: Any]? {
        for key in ["navigationEndpoint", "onTap", "clickCommand"] {
            if let endpoint = renderer[key] as? [String: Any] { return endpoint }
        }
        if let title = renderer["title"] as? [String: Any] {
            for run in textRuns(title) {
                if let endpoint = run["navigationEndpoint"] as? [String: Any] { return endpoint }
            }
        }
        return nil
    }

    static func itemTarget(_ renderer: [String: Any]) -> (videoID: String?, browseID: String?) {
        var videoID: String?
        if let data = renderer["playlistItemData"] as? [String: Any] {
            videoID = YTJSON.nonEmptyString(data["videoId"])
        }
        if videoID == nil {
            videoID = YTJSON.nonEmptyString(renderer["videoId"])
        }
        let endpoint = itemNavigation(renderer)
        if videoID == nil, let endpoint = endpoint, let watch = endpoint["watchEndpoint"] as? [String: Any] {
            videoID = YTJSON.nonEmptyString(watch["videoId"])
        }
        var browseID: String?
        if let endpoint = endpoint, let browse = endpoint["browseEndpoint"] as? [String: Any] {
            browseID = YTJSON.nonEmptyString(browse["browseId"])
        }
        if videoID == nil {
            videoID = findString(renderer["overlay"], keys: ["videoId"])
        }
        return (videoID, browseID)
    }

    static func browseKind(browseID: String, videoID: String, renderer: [String: Any]) -> BrowseItemKind {
        if !videoID.isEmpty { return .song }
        if browseID.hasPrefix("UC") { return .artist }
        if browseID.hasPrefix("MPRE") || browseID.hasPrefix("OLAK") { return .album }
        if browseID.hasPrefix("VL") || browseID.hasPrefix("PL") || browseID.hasPrefix("RD") { return .playlist }
        let pageType = (findString(renderer, keys: ["pageType", "musicPageType"]) ?? "").uppercased()
        if pageType.contains("ALBUM") { return .album }
        if pageType.contains("ARTIST") { return .artist }
        if pageType.contains("PLAYLIST") { return .playlist }
        return .playlist
    }

    static func parseBrowseRow(_ renderer: [String: Any]) -> YTBrowseRow? {
        let target = itemTarget(renderer)
        let videoID = target.videoID ?? ""
        let browseID = target.browseID ?? ""
        let kind = browseKind(browseID: browseID, videoID: videoID, renderer: renderer)
        var id = browseID
        if !videoID.isEmpty && (kind == .song || id.isEmpty) { id = videoID }
        guard !id.isEmpty else { return nil }

        var title = ""
        var subtitle: String?
        if let columns = renderer["flexColumns"] as? [Any] {
            if let first = columns.first { title = firstText(first) }
            if columns.count > 1 {
                let text = firstText(columns[1])
                if !text.isEmpty { subtitle = text }
            }
        } else {
            title = deepText(renderer["title"])
            let text = deepText(renderer["subtitle"])
            if !text.isEmpty { subtitle = text }
        }
        if title.isEmpty { title = firstText(renderer) }
        guard !title.isEmpty else { return nil }

        let item = BrowseItem(
            id: id,
            kind: kind,
            title: title,
            subtitle: subtitle,
            thumbnailURL: itemThumbnail(renderer).flatMap { URL(string: $0) },
            provider: .youtube
        )
        return YTBrowseRow(item: item, isVideo: detectIsVideo(renderer))
    }

    /// Browse items from the three card renderers, deduped on kind + id
    /// (mirrors Go `parseBrowseItems`).
    static func browseRows(in root: Any?) -> [YTBrowseRow] {
        var rows: [YTBrowseRow] = []
        var seen = Set<String>()
        YTWalk.ordered(root) { map in
            for key in ["musicTwoRowItemRenderer", "musicResponsiveListItemRenderer", "musicNavigationButtonRenderer"] {
                guard let renderer = map[key] as? [String: Any],
                      let row = parseBrowseRow(renderer) else { continue }
                let dedupeKey = row.item.kind.rawValue + "\u{0}" + row.item.id
                if seen.insert(dedupeKey).inserted {
                    rows.append(row)
                }
            }
        }
        return rows
    }

    // MARK: - Shelves

    /// Raw shelves with their rows and video flags (mirrors Go `parseShelves`).
    static func shelves(in root: Any?) -> [YTShelf] {
        var result: [YTShelf] = []
        YTWalk.ordered(root) { map in
            for key in ["musicCarouselShelfRenderer", "musicShelfRenderer"] {
                guard let renderer = map[key] as? [String: Any] else { continue }
                var title = text(forKey: "title", in: renderer["header"])
                if title.isEmpty { title = firstText(renderer["title"]) }
                let rows = browseRows(in: renderer["contents"])
                if title.isEmpty || rows.isEmpty { continue }
                result.append(YTShelf(title: title, rows: rows))
            }
        }
        return result
    }

    /// Home shelves: video rows removed, empty shelves dropped, ids assigned
    /// in display order.
    static func homeShelves(from root: [String: Any]) -> [Shelf] {
        var shelves: [Shelf] = []
        for raw in YouTubeParser.shelves(in: root) {
            let items = raw.rows.filter { !$0.isVideo }.map { $0.item }
            guard !items.isEmpty else { continue }
            shelves.append(Shelf(id: "youtube:shelf:\(shelves.count)", title: raw.title, items: items))
        }
        return shelves
    }

    // MARK: - Continuations

    /// First `continuation` / `token` string anywhere in the response
    /// (mirrors Go `continuation`).
    static func continuation(from root: Any?) -> String? {
        findString(root, keys: ["continuation", "token"])
    }

    static func shelfContinuationToken(_ shelf: [String: Any]) -> String? {
        if let raw = shelf["continuations"] as? [Any] {
            for item in raw {
                guard let cont = item as? [String: Any],
                      let next = cont["nextContinuationData"] as? [String: Any] else { continue }
                if let token = YTJSON.nonEmptyString(next["continuation"]) { return token }
            }
        }
        return findString(shelf, keys: ["continuation", "token"])
    }

    static func playlistShelf(in root: Any?) -> [String: Any]? {
        var shelf: [String: Any]?
        YTWalk.ordered(root) { map in
            if shelf == nil, let found = map["musicPlaylistShelfRenderer"] as? [String: Any] {
                shelf = found
            }
        }
        return shelf
    }

    static func playlistShelfContinuation(in root: Any?) -> String? {
        var shelf = playlistShelf(in: root)
        if shelf == nil {
            YTWalk.ordered(root) { map in
                if shelf == nil, let found = map["musicShelfRenderer"] as? [String: Any] {
                    shelf = found
                }
            }
        }
        guard let shelf = shelf else { return nil }
        return shelfContinuationToken(shelf)
    }

    // MARK: - Search / next pages

    static func searchPage(from root: [String: Any]) -> SearchPage {
        SearchPage(tracks: tracks(from: root), next: continuation(from: root))
    }

    /// Card search results for `.albums`, `.artists` or `.playlists`:
    /// `musicShelfRenderer` / `musicResponsiveListItemRenderer` /
    /// `musicTwoRowItemRenderer` entries with songs and video rows removed and
    /// only rows matching the requested kind kept.
    static func cardItems(from root: Any?, kind: SearchKind) -> [BrowseItem] {
        var items: [BrowseItem] = []
        var seen = Set<String>()
        for row in browseRows(in: root) where !row.isVideo {
            let item = row.item
            guard item.kind != .song else { continue }
            let isAlbumID = isAlbumBrowseID(item.id)
            let matched: BrowseItem?
            switch kind {
            case .albums:
                if item.kind == .album {
                    matched = item
                } else if item.kind == .playlist, isAlbumID {
                    // `VLOLAK…` album ids classify as playlists in the shared
                    // browse parser; treat them as albums for album search.
                    matched = BrowseItem(
                        id: item.id,
                        kind: .album,
                        title: item.title,
                        subtitle: item.subtitle,
                        thumbnailURL: item.thumbnailURL,
                        provider: .youtube
                    )
                } else {
                    matched = nil
                }
            case .artists:
                matched = item.kind == .artist ? item : nil
            case .playlists:
                matched = (item.kind == .playlist && !isAlbumID) ? item : nil
            case .tracks:
                matched = nil
            }
            guard let matched else { continue }
            let dedupeKey = matched.kind.rawValue + "\u{0}" + matched.id
            if seen.insert(dedupeKey).inserted {
                items.append(matched)
            }
        }
        return items
    }

    /// Search page for a card kind. `next` is an opaque token encoding the
    /// kind plus YouTube's continuation (`"<kind>|<continuation>"`); it is
    /// only emitted when a continuation exists and the page has results.
    static func searchCardPage(from root: [String: Any], kind: SearchKind) -> SearchPage {
        let items = cardItems(from: root, kind: kind)
        var next: String?
        if !items.isEmpty, let cont = continuation(from: root) {
            next = encodeSearchToken(kind: kind, continuation: cont)
        }
        return SearchPage(items: items, next: next)
    }

    /// Opaque YouTube search continuation token.
    ///
    /// Track searches keep YouTube's raw continuation string (backwards
    /// compatible with existing tokens and Go); card searches prefix it with
    /// the kind: `"<albums|artists|playlists>|<continuation>"`.
    static func encodeSearchToken(kind: SearchKind, continuation: String) -> String? {
        guard !continuation.isEmpty else { return nil }
        if kind == .tracks { return continuation }
        return kind.rawValue + "|" + continuation
    }

    /// Decodes a `SearchPage.next` token. Raw strings without a known kind
    /// prefix decode as `.tracks` continuations. Returns nil for a card token
    /// with an empty continuation or an empty string.
    static func decodeSearchToken(_ raw: String) -> (kind: SearchKind, continuation: String)? {
        guard !raw.isEmpty else { return nil }
        if let bar = raw.firstIndex(of: "|") {
            let prefix = String(raw[..<bar])
            let rest = String(raw[raw.index(after: bar)...])
            if let kind = SearchKind(rawValue: prefix) {
                guard !rest.isEmpty else { return nil }
                return (kind, rest)
            }
        }
        return (.tracks, raw)
    }

    // MARK: - Account menu

    /// `activeAccountHeaderRenderer` of an `account/account_menu` response
    /// (mirrors Go `fetchAccountMenu`): account name, handle, email and the
    /// `UC…` channel browse id. Tolerant: missing or empty fields become nil
    /// and a non-`UC` browse id is dropped.
    static func accountMenu(from root: Any?) -> YouTubeAccountMenu {
        var header: [String: Any]?
        YTWalk.ordered(root) { map in
            if header == nil, let found = map["activeAccountHeaderRenderer"] as? [String: Any] {
                header = found
            }
        }
        guard let header else { return YouTubeAccountMenu() }
        let browseID = findString(header, keys: ["browseId"])
        let channelID = browseID?.hasPrefix("UC") == true ? browseID : nil
        return YouTubeAccountMenu(
            accountName: nonEmptyText(header["accountName"]),
            email: nonEmptyText(header["email"]),
            channelHandle: nonEmptyText(header["channelHandle"]),
            channelID: channelID
        )
    }

    private static func nonEmptyText(_ value: Any?) -> String? {
        let text = deepText(value).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    // MARK: - Playlist / album page

    static func playlistRows(in root: [String: Any]) -> [YTTrackRow] {
        let scoped: Any = playlistShelf(in: root) ?? root
        let rows = trackRows(in: scoped)
        var playlistShaped = false
        for row in rows {
            if let setID = row.setVideoID, !setID.isEmpty, setID != playlistSetSentinel {
                playlistShaped = true
                break
            }
        }
        return rows.filter { row in
            let setID = row.setVideoID ?? ""
            if setID == playlistSetSentinel { return false }
            if playlistShaped && setID.isEmpty { return false }
            return true
        }
    }

    /// Prepends `VL` to playlist ids when missing. Album browse ids (`MPRE…`)
    /// are complete on their own and are browsed without `VL`; `OLAK…` album
    /// ids are browsed as `VLOLAK…` (see `isAlbumBrowseID`).
    static func normalizePlaylistID(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("VL") || trimmed.hasPrefix("MPRE") { return trimmed }
        return "VL" + trimmed
    }

    /// True for album browse ids: `MPRE…` and `OLAK…`, ignoring an optional
    /// leading `VL` (`normalizePlaylistID` turns `OLAK…` into `VLOLAK…`).
    static func isAlbumBrowseID(_ id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.hasPrefix("VL") ? String(trimmed.dropFirst(2)) : trimmed
        return base.hasPrefix("MPRE") || base.hasPrefix("OLAK")
    }

    /// Parses a playlist/album browse response. Returns nil for a blank page
    /// (no header title, no cover, no rows and no continuation) so the
    /// provider can retry while the session settles.
    static func playlistPage(from root: [String: Any], id: String) -> PlaylistPage? {
        let rows = playlistRows(in: root)
        var tracks = rows.map { $0.track }
        let token = playlistShelfContinuation(in: root)
        let title = headerText(in: root, key: "title")
        let subtitle = headerText(in: root, key: "subtitle")
        let cover = headerThumbnail(in: root)
        if title.isEmpty && cover == nil && tracks.isEmpty && (token ?? "").isEmpty {
            return nil
        }
        if isAlbumBrowseID(id) {
            applyAlbumHeader(to: &tracks, root: root, cover: cover, title: title)
        }
        return PlaylistPage(
            id: id,
            title: title,
            subtitle: subtitle.isEmpty ? nil : subtitle,
            thumbnailURL: cover.flatMap { URL(string: $0) },
            tracks: tracks
        )
    }

    /// Gives album rows the header's cover, title and artist when the rows
    /// themselves carry none (mirrors Go `applyAlbumHeader`).
    static func applyAlbumHeader(to tracks: inout [Track], root: [String: Any], cover: String?, title: String) {
        var header: [String: Any]?
        YTWalk.ordered(root) { map in
            guard header == nil else { return }
            for key in ["musicResponsiveHeaderRenderer", "musicDetailHeaderRenderer"] {
                if let found = map[key] as? [String: Any] {
                    header = found
                    return
                }
            }
        }
        guard let header = header else { return }

        var headerCover = cover
        for key in ["thumbnail", "thumbnailRenderer", "foregroundThumbnail"] {
            if let url = thumbnail(fromThumbnailField: header[key]) {
                headerCover = url
                break
            }
        }
        let headerTitle = deepText(header["title"])
        let strapline = header["straplineTextOne"]
        let artistText = deepText(strapline)
        var artistRuns: [(text: String, id: String)] = []
        for run in textRuns(strapline) {
            let browseID = endpointIDs(run).browseID ?? ""
            guard browseID.hasPrefix("UC") else { continue }
            let label = YTJSON.string(run["text"]) ?? ""
            if !label.isEmpty { artistRuns.append((text: label, id: browseID)) }
        }

        for index in tracks.indices {
            if tracks[index].thumbnailURL == nil, let headerCover {
                tracks[index].thumbnailURL = headerCover
            }
            if tracks[index].artists.isEmpty, !artistText.isEmpty {
                tracks[index].artists = artistRuns.isEmpty ? [artistText] : artistRuns.map { $0.text }
                if let first = artistRuns.first {
                    tracks[index].artistID = first.id
                }
            }
            if tracks[index].album.isEmpty, !headerTitle.isEmpty {
                tracks[index].album = headerTitle
            }
        }
    }

    // MARK: - Headers

    static func headerText(in root: Any?, key: String) -> String {
        var result = ""
        YTWalk.ordered(root) { map in
            guard result.isEmpty else { return }
            for headerKey in headerRendererKeys {
                guard let renderer = map[headerKey] as? [String: Any] else { continue }
                let text = deepText(renderer[key])
                if !text.isEmpty {
                    result = text
                    return
                }
            }
        }
        return result
    }

    static func headerThumbnail(in root: Any?) -> String? {
        var result: String?
        YTWalk.ordered(root) { map in
            guard result == nil else { return }
            for headerKey in headerRendererKeys {
                guard let renderer = map[headerKey] as? [String: Any] else { continue }
                for field in ["thumbnail", "thumbnailRenderer", "foregroundThumbnail"] {
                    if let url = thumbnail(fromThumbnailField: renderer[field]) {
                        result = url
                        return
                    }
                }
            }
        }
        return result
    }

    // MARK: - Artist page

    static func artistPage(from root: [String: Any], id: String) -> ArtistPage {
        let name = headerText(in: root, key: "title")
        let thumbnail = headerThumbnail(in: root) ?? deepThumbnail(in: root)
        let topTracks = tracks(from: root)

        var albums: [BrowseItem] = []
        var playlists: [BrowseItem] = []
        var seen = Set<String>()
        for shelf in shelves(in: root) {
            let lower = shelf.title.lowercased()
            for row in shelf.rows where !row.isVideo {
                let item = row.item
                guard item.kind == .album || item.kind == .playlist else { continue }
                let dedupeKey = item.kind.rawValue + "\u{0}" + item.id
                guard seen.insert(dedupeKey).inserted else { continue }
                if lower.contains("album") || lower.contains("single") {
                    albums.append(item)
                } else if lower.contains("playlist") {
                    playlists.append(item)
                } else if item.kind == .album {
                    albums.append(item)
                } else {
                    playlists.append(item)
                }
            }
        }
        return ArtistPage(
            id: id,
            name: name.isEmpty ? id : name,
            thumbnailURL: thumbnail.flatMap { URL(string: $0) },
            topTracks: topTracks,
            albums: albums,
            playlists: playlists
        )
    }

    // MARK: - Lyrics / suggestions (pass 8)

    /// Timed lyric lines from a browse response (mirrors Go
    /// `parseTimedLyrics`). Each map carrying a non-empty `text` / `lyricLine`
    /// and a `timeMs` number or decimal string yields one timed line; 0 ms is
    /// valid.
    static func timedLyrics(from root: Any?) -> [LyricsLine] {
        var lines: [LyricsLine] = []
        YTWalk.ordered(root) { map in
            let text = YTJSON.nonEmptyString(map["text"])
                ?? YTJSON.nonEmptyString(map["lyricLine"])
                ?? ""
            guard !text.isEmpty else { return }
            guard let rawTime = map["timeMs"] else { return }
            let ms: Int
            if let number = rawTime as? NSNumber {
                ms = number.intValue
            } else if let string = rawTime as? String, let value = UInt(string) {
                ms = Int(value)
            } else {
                return
            }
            lines.append(LyricsLine(timeMS: ms, text: text))
        }
        return lines
    }

    /// Plain lyric lines from a WEB_REMIX lyrics browse response (mirrors Go
    /// `parsePlainLyrics`): the first `musicDescriptionShelfRenderer` with a
    /// non-empty `description`, split on `\n` keeping empty parts.
    static func plainLyrics(from root: Any?) -> [LyricsLine] {
        var text = ""
        YTWalk.ordered(root) { map in
            guard text.isEmpty else { return }
            guard let renderer = map["musicDescriptionShelfRenderer"] as? [String: Any] else { return }
            let candidate = deepText(renderer["description"])
            if !candidate.isEmpty { text = candidate }
        }
        guard !text.isEmpty else { return [] }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        return normalized.components(separatedBy: "\n").map { LyricsLine(text: $0) }
    }

    /// Search suggestions (mirrors Go `parseSuggestions`): non-empty `query` /
    /// `suggestion` strings walked in order, deduped keeping first occurrence.
    static func suggestions(from root: Any?) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        YTWalk.ordered(root) { map in
            for key in ["query", "suggestion"] {
                guard let value = YTJSON.nonEmptyString(map[key]) else { continue }
                if seen.insert(value).inserted {
                    result.append(value)
                }
            }
        }
        return result
    }

    // MARK: - Player metadata / playability

    /// Straightens the curly apostrophes YouTube uses in reasons
    /// (mirrors Go `player`).
    static func straightenQuotes(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
    }

    static func playabilityStatus(from root: [String: Any]) -> (status: String, reason: String) {
        let dictionary = root["playabilityStatus"] as? [String: Any] ?? [:]
        let status = YTJSON.string(dictionary["status"]) ?? ""
        let reason = straightenQuotes(YTJSON.string(dictionary["reason"]) ?? "")
        return (status, reason)
    }

    /// `playerConfig.audioConfig.loudnessDb` from a `player` response root,
    /// or nil when the path is absent, the value is non-finite, or it is 0
    /// (mirrors Go `stream.go`: `if loudness != 0 { stream.LoudnessDB = &loudness }`).
    static func loudnessDB(from root: [String: Any]) -> Double? {
        guard let playerConfig = root["playerConfig"] as? [String: Any],
              let audioConfig = playerConfig["audioConfig"] as? [String: Any],
              let loudness = YTJSON.double(audioConfig["loudnessDb"]),
              loudness.isFinite,
              loudness != 0 else {
            return nil
        }
        return loudness
    }

    /// `LOGIN_REQUIRED` with a reason mentioning "not a bot" (the reason is
    /// straightened first so both apostrophe forms match).
    static func isBotGate(status: String, reason: String) -> Bool {
        guard status == "LOGIN_REQUIRED" else { return false }
        return straightenQuotes(reason).lowercased().contains("not a bot")
    }

    /// Track metadata from a `player` response's `videoDetails`.
    static func playerTrack(from root: [String: Any], fallbackID: String) -> Track? {
        guard let details = root["videoDetails"] as? [String: Any] else { return nil }
        let title = YTJSON.string(details["title"]) ?? ""
        guard !title.isEmpty else { return nil }
        let videoID = YTJSON.nonEmptyString(details["videoId"]) ?? fallbackID
        guard !videoID.isEmpty else { return nil }
        let author = YTJSON.string(details["author"]) ?? ""
        let length = YTJSON.double(details["lengthSeconds"]) ?? 0
        let thumbnailDict = details["thumbnail"] as? [String: Any]
        let thumbnail = thumbnailAt(thumbnailDict?["thumbnails"])
        return Track(
            id: videoID,
            title: title,
            artists: author.isEmpty ? [] : [author],
            artistID: nil,
            album: "",
            duration: max(0, length),
            thumbnailURL: thumbnail,
            source: .youtube
        )
    }
}
