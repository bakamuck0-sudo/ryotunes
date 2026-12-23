import SwiftUI
import Foundation

/// The Recap page, pushed from Home's "Your listening" section: the week's
/// listening as the player counted it on this iPhone. The header facts are
/// Minutes, Plays, Songs and Artists; then "The week's shape" (seven day bars,
/// the delta against last week and a gold "Play my week" plaque), "Songs that
/// stayed" (duration, plays and a New badge), "Your hands were on" (artists),
/// "First heard this week", "When you listened" (24 hour bars with "mostly
/// HH:00" when a peak hour is known), and the footnote naming the ledger.
/// Below five minutes of listening the page shows "Not enough of a week yet".
struct RecapView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @State private var recap: WeekRecap?
    @State private var hasLoaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicDetailBar(section: "Recap") {
                    dismiss()
                }
                LithicPageHead(
                    title: "Recap",
                    lead: "Your week in music, counted on this machine.",
                    facts: headerFacts
                )
                .padding(.top, 4)
                .lithicReveal(0)

                if hasLoaded, let recap {
                    if recap.have {
                        recapBody(recap)
                    } else {
                        EmptyState(
                            systemImage: "sparkles",
                            title: "Not enough of a week yet",
                            message: "Five minutes of listening makes a story. The ledger counts what you actually heard, here on this machine; nothing is uploaded."
                        )
                        .padding(.top, LithicMetrics.headerBottom)
                        .lithicReveal(1)
                    }
                }

                LithicColophon(pageID: "recap")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 4)
            .padding(.bottom, LithicMetrics.pageInset)
        }
        .lithicPaperBackground()
        .task {
            await load()
        }
        .refreshable {
            await load()
        }
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: hasLoaded)
    }

    // MARK: Head

    private var headerFacts: [SpecFact] {
        guard hasLoaded, let recap else { return [] }
        return [
            SpecFact(label: "Minutes", value: TimeFormat.count(Int(recap.totalMs / 60_000))),
            SpecFact(label: "Plays", value: TimeFormat.count(recap.plays)),
            SpecFact(label: "Songs", value: TimeFormat.count(recap.songCount)),
            SpecFact(label: "Artists", value: TimeFormat.count(recap.artistCount))
        ]
    }

    // MARK: Body

    @ViewBuilder
    private func recapBody(_ recap: WeekRecap) -> some View {
        weekShapeSection(recap)
            .padding(.top, LithicMetrics.headerBottom)
            .lithicReveal(1)
        songsSection(recap)
            .padding(.top, LithicMetrics.headerBottom)
            .lithicReveal(2)
        artistsSection(recap)
            .padding(.top, LithicMetrics.headerBottom)
            .lithicReveal(2)
        firstHeardSection(recap)
            .padding(.top, LithicMetrics.headerBottom)
            .lithicReveal(3)
        hoursSection(recap)
            .padding(.top, LithicMetrics.headerBottom)
            .lithicReveal(3)
        LithicText(
            "Everything here was counted on this machine, from what the player actually heard. Nothing was uploaded.",
            role: .detail,
            color: theme.colors.fg3
        )
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, LithicMetrics.sectionTitleGap)
        .lithicReveal(4)
    }

    // MARK: The week's shape

    private func weekShapeSection(_ recap: WeekRecap) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(
                title: "The week's shape",
                mark: InsightCopy.dayRange(first: recap.firstDate, last: recap.lastDate)
            )
            if !weekTracks(recap).isEmpty {
                HStack(spacing: 8) {
                    LithicPlaqueButton(
                        title: "Play my week",
                        systemImage: "play.fill",
                        tier: .gold,
                        size: .small
                    ) {
                        env.playback.play(tracks: weekTracks(recap), startingAt: 0)
                        LithicHaptics.tap()
                    }
                    .accessibilityHint(Text("Plays the songs you listened to this week"))
                    Spacer(minLength: 0)
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            }
            LithicSlab {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        LithicText(
                            "\(Int(recap.totalMs / 60_000))",
                            role: .section,
                            color: theme.colors.fg,
                            lineLimit: 1
                        )
                        LithicText("minutes heard", role: .caption, color: theme.colors.fg2, lineLimit: 1)
                        Spacer(minLength: 0)
                    }
                    LithicText(deltaText(recap), role: .detail, color: theme.colors.fg3, lineLimit: 2)
                        .padding(.top, 4)
                        .fixedSize(horizontal: false, vertical: true)
                    LithicBarChart(
                        values: dayValues(recap),
                        height: 44,
                        tint: theme.colors.lapis,
                        ticks: InsightCopy.weekdayInitials(first: recap.firstDate, count: dayValues(recap).count),
                        accessibilityLabel: "Listening time each day this week",
                        accessibilityValue: "\(Int(recap.totalMs / 60_000)) minutes across \(dayValues(recap).count) days"
                    )
                    .padding(.top, LithicMetrics.sectionTitleGap)
                }
            }
            .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    private func weekTracks(_ recap: WeekRecap) -> [Track] {
        recap.songs.map(\.track)
    }

    private func dayValues(_ recap: WeekRecap) -> [Double] {
        recap.days.map { Double($0) / 60_000 }
    }

    /// The comparison against last week, in the desktop's own words.
    private func deltaText(_ recap: WeekRecap) -> String {
        if recap.plays == 1 { return "One play so far." }
        if recap.previousMs < 0 { return "The ledger began with this week." }
        if recap.previousMs == 0 { return "A new week: nothing counted before it." }
        let percent = Int(Double(recap.totalMs - recap.previousMs) / Double(recap.previousMs) * 100)
        if percent == 0 { return "As much as last week." }
        if percent > 0 { return "+\(percent)% than last week" }
        return "\(percent)% than last week"
    }

    // MARK: Songs that stayed

    private func songsSection(_ recap: WeekRecap) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "Songs that stayed", mark: TimeFormat.count(recap.songs.count))
            if recap.songs.isEmpty {
                LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                    LithicText("No songs counted this week yet.", role: .detail, color: theme.colors.fg2)
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            } else {
                LithicSlab(inset: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(recap.songs.enumerated()), id: \.offset) { pair in
                            RecapSongRow(
                                song: pair.element,
                                index: pair.offset,
                                tracks: weekTracks(recap),
                                isLast: pair.offset == recap.songs.count - 1
                            )
                        }
                    }
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            }
        }
    }

    // MARK: Your hands were on

    private func artistsSection(_ recap: WeekRecap) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "Your hands were on", mark: TimeFormat.count(recap.artists.count))
            if recap.artists.isEmpty {
                LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                    LithicText("No artists counted this week yet.", role: .detail, color: theme.colors.fg2)
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            } else {
                LithicSlab(inset: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(recap.artists.enumerated()), id: \.offset) { pair in
                            RecapArtistRow(
                                artist: pair.element,
                                isLast: pair.offset == recap.artists.count - 1
                            )
                        }
                    }
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            }
        }
    }

    // MARK: First heard this week

    private func firstHeardSection(_ recap: WeekRecap) -> some View {
        let fresh = recap.songs.filter { $0.new }
        let freshTracks = fresh.map(\.track)
        return VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "First heard this week", mark: TimeFormat.count(recap.newSongs))
            if fresh.isEmpty {
                LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                    LithicText("No new songs this week.", role: .detail, color: theme.colors.fg2)
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            } else {
                LithicSlab(inset: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(fresh.enumerated()), id: \.offset) { pair in
                            RecapHeardRow(
                                song: pair.element,
                                index: pair.offset,
                                tracks: freshTracks,
                                isLast: pair.offset == fresh.count - 1
                            )
                        }
                    }
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            }
        }
    }

    // MARK: When you listened

    private func hoursSection(_ recap: WeekRecap) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(
                title: "When you listened",
                mark: recap.peakHour >= 0 ? "mostly \(InsightCopy.pad2(recap.peakHour)):00" : nil
            )
            if recap.hours.isEmpty {
                LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                    LithicText(
                        "Listen a little longer to see when you listened.",
                        role: .detail,
                        color: theme.colors.fg2
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            } else {
                LithicSlab {
                    LithicBarChart(
                        values: hourValues(recap),
                        height: 44,
                        tint: theme.colors.lapis,
                        ticks: hourTicks(count: recap.hours.count),
                        accessibilityLabel: "Listening time by hour of the day",
                        accessibilityValue: hourAccessibilityValue(recap)
                    )
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            }
        }
    }

    private func hourValues(_ recap: WeekRecap) -> [Double] {
        recap.hours.map { Double($0) / 60_000 }
    }

    private func hourTicks(count: Int) -> [String] {
        (0..<count).map { hour in
            hour % 6 == 0 ? InsightCopy.pad2(hour) : ""
        }
    }

    private func hourAccessibilityValue(_ recap: WeekRecap) -> String {
        let minutes = Int(recap.totalMs / 60_000)
        if recap.peakHour >= 0 {
            return "\(minutes) minutes, mostly at \(InsightCopy.pad2(recap.peakHour)):00"
        }
        return "\(minutes) minutes"
    }

    // MARK: Load

    @MainActor
    private func load() async {
        recap = env.history.weekRecap()
        hasLoaded = true
    }
}

// MARK: - Rows

/// One song in "Songs that stayed": ordinal or moving bars, 40 pt cover,
/// title with a New badge, artists, and the listened time over the play count
/// at the far edge. Tapping plays the week's songs from this row.
private struct RecapSongRow: View {
    let song: RecapTrack
    let index: Int
    let tracks: [Track]
    let isLast: Bool

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    private var isCurrent: Bool {
        env.playback.current?.id == song.track.id
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                env.playback.play(tracks: tracks, startingAt: index)
                LithicHaptics.tap()
            } label: {
                HStack(spacing: 0) {
                    Group {
                        if isCurrent {
                            NowPlayingBars(isPlaying: env.playback.isPlaying)
                                .frame(width: 22, height: 14, alignment: .leading)
                        } else {
                            LithicText(String(format: "%02d", index + 1), role: .mono, color: theme.colors.fg3, tracking: 0.4)
                        }
                    }
                    .frame(width: 26, alignment: .leading)

                    ArtworkView(thumbnailURL: song.track.thumbnailURL, side: 40, cut: LithicCut.artThumb)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            LithicText(song.track.title, role: .row, color: theme.colors.fg, lineLimit: 1)
                            if song.new {
                                newBadge
                            }
                        }
                        LithicText(song.track.artistLine, role: .detail, color: theme.colors.fg2, lineLimit: 1)
                    }
                    .padding(.leading, LithicMetrics.sectionTitleGap)

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 2) {
                        LithicText(InsightCopy.recapTime(ms: song.ms), role: .mono, color: theme.colors.fg2, tracking: 0.2)
                        LithicText(InsightCopy.playCount(song.plays), role: .monoSm, color: theme.colors.fg3, tracking: 0.4, lineLimit: 1)
                    }
                }
                .padding(.horizontal, LithicMetrics.contentInsetCompact)
                .frame(minHeight: 60)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(LithicRowButtonStyle(selected: isCurrent, cut: LithicCut.small))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(accessibilityLabel))
            .accessibilityValue(Text(isCurrent ? (env.playback.isPlaying ? "Now playing" : "Paused") : ""))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text("Plays this song and the songs after it"))

            if !isLast {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
            }
        }
    }

    private var newBadge: some View {
        LithicText("New", role: .monoSm, color: theme.colors.sel, tracking: 1.0, uppercase: true, lineLimit: 1)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background {
                CutRect(cut: LithicCut.tooltip)
                    .fill(theme.colors.container)
            }
            .overlay {
                CutRect(cut: LithicCut.tooltip)
                    .strokeBorder(theme.colors.sel.opacity(0.35), lineWidth: LithicMetrics.hairline)
            }
            .fixedSize()
            .accessibilityHidden(true)
    }

    private var accessibilityLabel: String {
        var parts = [
            song.track.title,
            song.track.artistLine,
            InsightCopy.recapTime(ms: song.ms),
            InsightCopy.playCount(song.plays)
        ]
        if song.new { parts.append("New this week") }
        return parts.joined(separator: ", ")
    }
}

/// One artist in "Your hands were on": the name over the listened time and
/// song count at the far edge.
private struct RecapArtistRow: View {
    let artist: RecapArtist
    let isLast: Bool

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                LithicText(artist.name, role: .row, color: theme.colors.fg, lineLimit: 1)
                Spacer(minLength: 8)
                LithicText(
                    "\(InsightCopy.recapTime(ms: artist.ms)) · \(TimeFormat.songs(artist.songs))",
                    role: .mono,
                    color: theme.colors.fg2,
                    tracking: 0.2,
                    lineLimit: 1
                )
                .minimumScaleFactor(0.8)
                .layoutPriority(1)
            }
            .padding(.horizontal, LithicMetrics.contentInsetCompact)
            .frame(minHeight: 48)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(artist.name), \(InsightCopy.recapTime(ms: artist.ms)), \(TimeFormat.songs(artist.songs))"))

            if !isLast {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
            }
        }
    }
}

/// One song in "First heard this week": 32 pt cover, title over artists, and
/// a tap that plays the new songs from this row.
private struct RecapHeardRow: View {
    let song: RecapTrack
    let index: Int
    let tracks: [Track]
    let isLast: Bool

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    private var isCurrent: Bool {
        env.playback.current?.id == song.track.id
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                env.playback.play(tracks: tracks, startingAt: index)
                LithicHaptics.tap()
            } label: {
                HStack(spacing: 0) {
                    ArtworkView(thumbnailURL: song.track.thumbnailURL, side: 32, cut: LithicCut.artThumb)
                    VStack(alignment: .leading, spacing: 2) {
                        LithicText(song.track.title, role: .label, color: theme.colors.fg, lineLimit: 1)
                        LithicText(song.track.artistLine, role: .detail, color: theme.colors.fg2, lineLimit: 1)
                    }
                    .padding(.leading, LithicMetrics.sectionTitleGap)
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, LithicMetrics.contentInsetCompact)
                .frame(minHeight: 52)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(LithicRowButtonStyle(selected: isCurrent, cut: LithicCut.small))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(song.track.title), \(song.track.artistLine), new this week"))
            .accessibilityValue(Text(isCurrent ? (env.playback.isPlaying ? "Now playing" : "Paused") : ""))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text("Plays this song and the new songs after it"))

            if !isLast {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
            }
        }
    }
}
