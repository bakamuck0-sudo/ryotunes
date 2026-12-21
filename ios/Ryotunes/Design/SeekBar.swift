import SwiftUI
import Foundation

// MARK: - Formatting

/// Time and count formatting in the Lithic manner: clocks are tabular and
/// never padded on the minute, counts are zero-padded ("03"), durations in
/// running text use short lower-case units ("1 h 12 min").
enum TimeFormat {
    /// "m:ss", or "h:mm:ss" from an hour up. Invalid or negative input is "0:00".
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// The time left, written with a leading minus: "-2:41".
    static func remaining(position: Double, duration: Double) -> String {
        let left = max(duration - position, 0)
        return "-" + clock(left)
    }

    /// A library's total length in words: "0 min", "12 min", "1 h 12 min".
    static func total(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0 min" }
        let minutes = Int((seconds / 60).rounded())
        if minutes >= 60 {
            return "\(minutes / 60) h \(minutes % 60) min"
        }
        return "\(minutes) min"
    }

    /// Zero-padded count for the sheet: "00", "03", "128".
    static func count(_ value: Int) -> String {
        String(format: "%02d", max(value, 0))
    }

    /// "1 song" or "3 songs".
    static func songs(_ value: Int) -> String {
        value == 1 ? "1 song" : "\(value) songs"
    }
}

extension Track {
    /// The artist line for a row: artists joined with commas, or an honest
    /// fallback when the file carried no artist tag.
    var artistLine: String {
        let names = artists
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return names.isEmpty ? "Unknown artist" : names.joined(separator: ", ")
    }

    /// The track's own duration as "m:ss".
    var durationClock: String {
        TimeFormat.clock(duration)
    }
}

// MARK: - Seek bar

/// The playback seek bar: a 6 pt `field` band with a `sel` blade ending at
/// the value and an 8 x 20 cut-2 handle. The whole 44 pt tall strip accepts a
/// drag, so a thumb that lands a little above or below the band still scrubs.
/// While dragging, the elapsed and remaining labels preview the target; on
/// release the bar calls `onSeek` once with the new position.
struct SeekBar: View {
    let position: Double
    let duration: Double
    let onSeek: (Double) -> Void

    @Environment(\.lithicTheme) private var theme
    @State private var dragFraction: Double?
    @State private var isDragging: Bool = false

    private var safeDuration: Double {
        max(duration, 0)
    }

    private var liveFraction: Double {
        if let dragFraction { return dragFraction }
        guard safeDuration > 0 else { return 0 }
        return min(max(position / safeDuration, 0), 1)
    }

    private var displaySeconds: Double {
        liveFraction * safeDuration
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                let height: CGFloat = 6
                let fraction = CGFloat(liveFraction)
                let handleWidth = isDragging ? LithicMetrics.sliderHandlePressWidth : LithicMetrics.sliderHandleWidth
                let handleX = min(max(fraction * width - handleWidth / 2, 0), max(width - handleWidth, 0))
                ZStack(alignment: .leading) {
                    CutRect(cut: LithicCut.token)
                        .fill(theme.colors.field)
                        .frame(width: width, height: height)
                    BladeShape(fraction: fraction, cut: height)
                        .fill(theme.colors.sel)
                        .frame(width: width, height: height)
                    CutRect(cut: LithicCut.toggleKnob)
                        .fill(theme.colors.sel)
                        .frame(width: handleWidth, height: LithicMetrics.sliderHandleHeight)
                        .offset(x: handleX)
                }
                .frame(width: width, height: proxy.size.height, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            let fraction = min(max(Double(gesture.location.x / width), 0), 1)
                            if !isDragging {
                                isDragging = true
                                LithicHaptics.tap()
                            }
                            dragFraction = fraction
                        }
                        .onEnded { gesture in
                            let fraction = min(max(Double(gesture.location.x / width), 0), 1)
                            dragFraction = fraction
                            isDragging = false
                            onSeek(fraction * safeDuration)
                        }
                )
            }
            .frame(height: LithicMetrics.sliderHeight)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LithicText(TimeFormat.clock(displaySeconds), role: .label, color: theme.colors.fg2)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                LithicText(
                    TimeFormat.remaining(position: displaySeconds, duration: safeDuration),
                    role: .label,
                    color: theme.colors.fg3
                )
                .accessibilityHidden(true)
            }
        }
        .onChange(of: position) { _, _ in
            // The seek has landed (or playback moved on): drop the preview.
            if !isDragging { dragFraction = nil }
        }
        .onChange(of: duration) { _, _ in
            if !isDragging { dragFraction = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Playback position"))
        .accessibilityValue(Text("\(TimeFormat.clock(displaySeconds)) of \(TimeFormat.clock(safeDuration))"))
        .accessibilityAdjustableAction { direction in
            let step = 5.0
            switch direction {
            case .increment:
                onSeek(min(position + step, safeDuration))
            case .decrement:
                onSeek(max(position - step, 0))
            default:
                break
            }
        }
    }
}
