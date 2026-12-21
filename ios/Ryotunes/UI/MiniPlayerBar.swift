import SwiftUI

/// The compact player docked above the bottom navigation while something is
/// loaded (chrome/compactplayer.go, look/geometry.go PlayerCompact 64): a
/// vein hairline, a 2 pt blade along the top edge showing progress, the 44 pt
/// cover cut 6, the title over the artists, and the gold play/pause plaque
/// with a quiet next button. Tapping the cover or the words opens Now Playing.
struct MiniPlayerBar: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let onOpen: () -> Void

    var body: some View {
        if let track = env.playback.current {
            let duration = env.playback.duration > 0 ? env.playback.duration : track.duration
            let fraction: CGFloat = duration > 0 ? CGFloat(min(max(env.playback.position / duration, 0), 1)) : 0
            VStack(spacing: 0) {
                LithicHairline(color: theme.colors.vein)
                BladeBar(
                    fraction: fraction,
                    height: LithicMetrics.bladeThickness,
                    trackColor: theme.colors.field,
                    bladeColor: theme.colors.sel
                )
                HStack(spacing: 0) {
                    Button(action: onOpen) {
                        HStack(spacing: LithicMetrics.sectionTitleGap) {
                            ArtworkView(
                                thumbnailURL: track.thumbnailURL,
                                side: LithicMetrics.miniArt,
                                cut: LithicMetrics.miniArtCut
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                LithicText(track.title, role: .row, color: theme.colors.fg, lineLimit: 1)
                                    .contentTransition(.opacity)
                                LithicText(track.artistLine, role: .caption, color: theme.colors.fg2, lineLimit: 1)
                                    .contentTransition(.opacity)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Now playing: \(track.title), \(track.artistLine)"))
                    .accessibilityHint(Text("Opens now playing"))
                    .accessibilityAddTraits(.isButton)

                    PlayPauseButton(isPlaying: env.playback.isPlaying, side: 44, glyphSize: 17) {
                        env.playback.togglePlayPause()
                        LithicHaptics.tap()
                    }
                    .padding(.leading, 8)

                    TransportStepButton(systemImage: "forward.end.fill", label: "Next track", side: 44, glyphSize: 17) {
                        env.playback.next()
                        LithicHaptics.tap()
                    }
                }
                .padding(.horizontal, LithicMetrics.miniInset)
                .frame(height: LithicMetrics.miniPlayerHeight - LithicMetrics.hairline - LithicMetrics.bladeThickness)
            }
            .background(theme.colors.ground)
            .animation(reduceMotion ? nil : LithicMotion.navigateAnimation, value: track.id)
        }
    }
}
