import SwiftUI
import Foundation

// MARK: - Copy

/// Formatting shared by Home's "Your listening" readings and the Recap page:
/// durations in the two shapes the sheets use, day labels from the history
/// store's "yyyy-MM-dd" strings, and play counts.
enum InsightCopy {
    /// Home's listening-time fact: "0 min", "31 min", "1 h", "1 h 5 min".
    static func listeningTime(seconds: Int64) -> String {
        let minutes = max(seconds, 0) / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let remaining = minutes % 60
        if remaining == 0 { return "\(hours) h" }
        return "\(hours) h \(remaining) min"
    }

    /// Recap's row durations: "45 s", "5 min", "1 h 05 min".
    static func recapTime(ms: Int64) -> String {
        let safe = max(ms, 0)
        let minutes = safe / 60_000
        if minutes >= 60 {
            return "\(minutes / 60) h \(pad2(Int(minutes % 60))) min"
        }
        if minutes >= 1 { return "\(minutes) min" }
        return "\(safe / 1000) s"
    }

    static func pad2(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    static func playCount(_ count: Int) -> String {
        count == 1 ? "1 play" : "\(max(count, 0)) plays"
    }

    /// "Jan 2" from a "yyyy-MM-dd" local calendar day.
    static func shortDate(_ day: String) -> String {
        guard let date = date(fromDay: day) else { return day }
        return formatter("MMM d").string(from: date)
    }

    /// "Tuesday, Nov 10" from a "yyyy-MM-dd" local calendar day.
    static func dayName(_ day: String) -> String {
        guard let date = date(fromDay: day) else { return day }
        return formatter("EEEE, MMM d").string(from: date)
    }

    /// "Jan 2 - Jan 8": the week's first and last days.
    static func dayRange(first: String, last: String) -> String {
        let start = shortDate(first)
        let end = shortDate(last)
        guard !start.isEmpty, !end.isEmpty else { return "" }
        return "\(start) - \(end)"
    }

    /// One-letter weekday labels ("M", "T", ...) for `count` days starting at
    /// `first`. Empty strings stand in when the day cannot be read.
    static func weekdayInitials(first: String, count: Int) -> [String] {
        guard count > 0 else { return [] }
        guard let start = date(fromDay: first) else { return Array(repeating: "", count: count) }
        let weekdayFormatter = formatter("EEE")
        return (0..<count).map { offset in
            guard let date = Calendar.current.date(byAdding: .day, value: offset, to: start) else { return "" }
            let text = weekdayFormatter.string(from: date)
            return String(text.prefix(1))
        }
    }

    private static func date(fromDay day: String) -> Date? {
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let dayOfMonth = Int(parts[2]) else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = dayOfMonth
        return Calendar.current.date(from: components)
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar.current
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = format
        return formatter
    }
}

// MARK: - Bar chart

/// A small Lithic bar chart: one cut bar per value standing on a vein
/// baseline, optional mono ticks under each bar, and one VoiceOver element.
/// Zero values stay as short vein stubs so empty days read as days instead of
/// disappearing. Colours come from the caller (`sel` for plays, `lapis` for
/// listening time), so a page can show two series without spending the accent
/// twice.
struct LithicBarChart: View {
    let values: [Double]
    var height: CGFloat = 44
    var tint: Color
    var ticks: [String] = []
    var accessibilityLabel: String
    var accessibilityValue: String = ""

    @Environment(\.lithicTheme) private var theme

    private var maxValue: Double {
        values.reduce(0.0) { max($0, $1) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .bottom) {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(Array(values.enumerated()), id: \.offset) { pair in
                        bar(value: pair.element)
                    }
                }
                .frame(height: height, alignment: .bottom)
                LithicHairline(color: theme.colors.vein)
            }
            .frame(height: height)
            if !ticks.isEmpty {
                HStack(spacing: 2) {
                    ForEach(Array(ticks.enumerated()), id: \.offset) { pair in
                        LithicText(
                            pair.element,
                            role: .monoSm,
                            color: theme.colors.fg3,
                            lineLimit: 1,
                            alignment: .center
                        )
                        .minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityValue(Text(accessibilityValue))
    }

    private func bar(value: Double) -> some View {
        let safe = max(value, 0)
        let fraction = maxValue > 0 ? min(safe / maxValue, 1) : 0
        let barHeight: CGFloat = safe > 0 ? max(2, height * CGFloat(fraction)) : 2
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            CutRect(cut: LithicCut.token)
                .fill(safe > 0 ? tint : theme.colors.vein.opacity(0.45))
                .frame(height: barHeight)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Tick labels spread across a chart's width: leading, optional middle and
/// optional trailing. Used where per-bar ticks would be too cramped (Home's
/// 14-day readings on a phone).
struct LithicChartAxis: View {
    let leading: String
    var middle: String? = nil
    var trailing: String? = nil

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                LithicText(leading, role: .monoSm, color: theme.colors.fg3, lineLimit: 1)
                Spacer(minLength: 0)
                if let trailing, !trailing.isEmpty {
                    LithicText(trailing, role: .monoSm, color: theme.colors.fg3, lineLimit: 1)
                }
            }
            if let middle, !middle.isEmpty {
                LithicText(middle, role: .monoSm, color: theme.colors.fg3, lineLimit: 1)
            }
        }
        .accessibilityHidden(true)
    }
}
