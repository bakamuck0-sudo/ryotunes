import SwiftUI
import UIKit
import Foundation

/// Diagnostics, presented full screen from Settings' "Data & diagnostics"
/// slab: the runtime facts of this iPhone (app, iOS, device, database, logs,
/// storage and counts), a storage breakdown by folder, and the recent
/// diagnostics log with level and source filters, a debounced search, and
/// "Copy all", "Clear logs" and "Refresh" plaques.
///
/// The page is a cover above RootView, so its placards and dialogs are drawn
/// here with the same Lithic views instead of through RootView's overlay
/// centre. Logs are read from `env.diag`; nothing leaves the iPhone.
struct DiagnosticsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    /// Diagnostics is a full-screen cover above RootView and outside its
    /// overlay centre, so its placards and dialogs are drawn here with the
    /// same Lithic views instead of through RootView's environment.
    @State private var overlays = LithicOverlayCenter()

    @State private var selectedLevel: DiagLevelFilter = .all
    @State private var selectedSource: DiagSourceFilter = .all
    @State private var searchText = ""
    @State private var appliedSearch = ""
    @State private var searchTask: Task<Void, Never>?

    @State private var logs: LogsResult?
    @State private var usage: StorageUsage?
    @State private var counts: StorageCounts?
    @State private var hasLoaded = false

    private static let logLimit = 500
    private static let searchDebounceNanoseconds: UInt64 = 250_000_000

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
    }

    var body: some View {
        ZStack(alignment: .top) {
            theme.colors.ground
                .ignoresSafeArea()
            RegistrationSheet()
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    LithicPageHead(
                        title: "Diagnostics",
                        lead: "Recent evidence from this iPhone.",
                        facts: pageFacts
                    )
                    .lithicReveal(0)

                    LithicSectionHead(title: "Runtime", mark: "01 / 03")
                        .padding(.top, LithicMetrics.headerBottom)
                        .lithicReveal(1)
                    runtimeSlab
                        .padding(.top, LithicMetrics.sectionTitleGap)
                        .lithicReveal(1)

                    LithicSectionHead(title: "Storage", mark: "02 / 03")
                        .padding(.top, LithicMetrics.headerBottom)
                        .lithicReveal(2)
                    storageSlab
                        .padding(.top, LithicMetrics.sectionTitleGap)
                        .lithicReveal(2)

                    LithicSectionHead(title: "Log entries", mark: "03 / 03")
                        .padding(.top, LithicMetrics.headerBottom)
                        .lithicReveal(3)
                    logsSection
                        .padding(.top, LithicMetrics.sectionTitleGap)
                        .lithicReveal(3)

                    LithicColophon(pageID: "diagnostics")
                        .padding(.top, LithicMetrics.pageBottom)
                }
                .padding(.horizontal, LithicMetrics.pageInset)
                .padding(.top, 8)
                .padding(.bottom, LithicMetrics.pageInset)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable {
                await refreshAll()
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                DiagnosticsTopBar(onClose: { dismiss() })
            }
        }
        .overlay(alignment: .bottom) {
            if let placard = overlays.placard {
                LithicPlacardView(model: placard, onDismiss: { overlays.dismissPlacard() })
                    .id(placard.id)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
                    .padding(.bottom, LithicMetrics.placardBottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay {
            if let dialog = overlays.dialog {
                LithicDialogView(model: dialog, onDismiss: { overlays.dismissDialog() })
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : LithicMotion.placardInAnimation, value: overlays.placard?.id)
        .animation(reduceMotion ? nil : LithicMotion.dialogInAnimation, value: overlays.dialog?.id)
        .task {
            await refreshAll()
        }
        .onChange(of: searchText) { _, newValue in
            scheduleSearch(newValue)
        }
        .onDisappear {
            searchTask?.cancel()
            searchTask = nil
        }
    }

    // MARK: - Page facts

    private var pageFacts: [SpecFact] {
        let placeholder = DiagnosticsFormat.placeholder
        let entries = logs.map { TimeFormat.count($0.total) } ?? placeholder
        let errors = logs.map { TimeFormat.count($0.errors) } ?? placeholder
        let warnings = logs.map { TimeFormat.count($0.warnings) } ?? placeholder
        return [
            SpecFact(label: "Entries", value: entries),
            SpecFact(label: "Errors", value: errors, lit: (logs?.errors ?? 0) > 0),
            SpecFact(label: "Warnings", value: warnings)
        ]
    }

    // MARK: - Runtime and storage slabs

    private var runtimeSlab: some View {
        LithicSlab {
            LithicFacts(rows: [
                LithicFact(label: "App version", value: appVersion),
                LithicFact(label: "iOS version", value: UIDevice.current.systemVersion),
                LithicFact(label: "Device", value: UIDevice.current.model),
                LithicFact(label: "Database", value: formattedSize(usage?.databaseBytes)),
                LithicFact(label: "Logs", value: formattedSize(usage?.logsBytes)),
                LithicFact(label: "Storage used", value: formattedSize(usage?.totalBytes)),
                LithicFact(label: "Songs", value: formattedCount(counts?.songs)),
                LithicFact(label: "Downloads", value: formattedCount(counts?.downloads)),
                LithicFact(label: "Plays", value: formattedCount(counts?.plays)),
                LithicFact(label: "Playlists", value: formattedCount(counts?.playlists))
            ])
        }
    }

    private var storageSlab: some View {
        LithicSlab {
            LithicFacts(rows: [
                LithicFact(label: "Music", value: formattedSize(usage?.musicBytes)),
                LithicFact(label: "Downloads", value: formattedSize(usage?.downloadsBytes)),
                LithicFact(label: "Covers", value: formattedSize(usage?.coversBytes)),
                LithicFact(label: "Logs", value: formattedSize(usage?.logsBytes)),
                LithicFact(label: "Database", value: formattedSize(usage?.databaseBytes))
            ])
        }
    }

    private func formattedSize(_ bytes: Int64?) -> String {
        bytes.map { DownloadCopy.size($0) } ?? DiagnosticsFormat.placeholder
    }

    private func formattedCount(_ value: Int?) -> String {
        value.map { TimeFormat.count($0) } ?? DiagnosticsFormat.placeholder
    }

    // MARK: - Log entries

    private var logsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                levelChips
                sourceChips
                LithicSearchField(
                    text: $searchText,
                    prompt: "Search messages or targets",
                    accessibilityLabel: "Search messages or targets",
                    onSubmit: { applyFilters() }
                )
            }

            logList
                .padding(.top, LithicMetrics.sectionTitleGap)

            LithicText(footerText, role: .mono, color: theme.colors.fg3, tracking: 0.4, lineLimit: 2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
                .accessibilityLabel(Text(spokenFooter))

            actionsRow
                .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    private var levelChips: some View {
        VStack(alignment: .leading, spacing: 4) {
            LithicText(
                "Level",
                role: .monoSm,
                color: theme.colors.fg3,
                tracking: 1.2,
                uppercase: true,
                lineLimit: 1
            )
            HStack(spacing: LithicMetrics.chipGap) {
                ForEach(DiagLevelFilter.allCases) { option in
                    LithicChip(title: option.title, isOn: selectedLevel == option) {
                        selectLevel(option)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: LithicMetrics.hitTarget)
            .accessibilityElement(children: .contain)
        }
    }

    private var sourceChips: some View {
        VStack(alignment: .leading, spacing: 4) {
            LithicText(
                "Source",
                role: .monoSm,
                color: theme.colors.fg3,
                tracking: 1.2,
                uppercase: true,
                lineLimit: 1
            )
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LithicMetrics.chipGap) {
                    ForEach(DiagSourceFilter.allCases) { option in
                        LithicChip(title: option.title, isOn: selectedSource == option) {
                            selectSource(option)
                        }
                    }
                }
            }
            .frame(minHeight: LithicMetrics.hitTarget)
            .accessibilityElement(children: .contain)
        }
    }

    @ViewBuilder
    private var logList: some View {
        if !hasLoaded {
            LithicLoadSlab(
                title: "Reading log entries",
                detail: "Gathering storage sizes and recent evidence from this iPhone."
            )
        } else if let logs, !logs.entries.isEmpty {
            LithicSlab(inset: 0) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(logs.entries.enumerated()), id: \.offset) { pair in
                        DiagLogRow(
                            entry: pair.element,
                            isLast: pair.offset == logs.entries.count - 1
                        )
                    }
                }
            }
        } else {
            EmptyState(
                systemImage: "doc.text.magnifyingglass",
                title: "No log entries",
                message: "Try a broader level, source, or search filter."
            )
        }
    }

    private var footerText: String {
        guard hasLoaded, let logs else { return "Reading logs…" }
        return "Showing \(logs.entries.count) of \(logs.total) · log \(DownloadCopy.size(logs.fileBytes))"
    }

    private var spokenFooter: String {
        guard hasLoaded, let logs else { return "Reading logs" }
        return "Showing \(logs.entries.count) of \(logs.total) entries. Log \(DownloadCopy.size(logs.fileBytes))."
    }

    private var actionsRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                copyButton
                clearButton
                refreshButton
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                copyButton
                clearButton
                refreshButton
            }
        }
    }

    private var copyButton: some View {
        LithicPlaqueButton(
            title: "Copy all",
            systemImage: "doc.on.doc",
            tier: .line,
            size: .small,
            isEnabled: hasLoaded
        ) {
            copyAll()
        }
        .accessibilityHint(Text("Copies every log entry to the clipboard"))
    }

    private var clearButton: some View {
        LithicPlaqueButton(
            title: "Clear logs",
            systemImage: "trash",
            tier: .dangerLine,
            size: .small,
            isEnabled: hasLoaded
        ) {
            confirmClearLogs()
        }
        .accessibilityHint(Text("Removes every log entry and log file from this iPhone"))
    }

    private var refreshButton: some View {
        LithicPlaqueButton(
            title: "Refresh",
            systemImage: "arrow.clockwise",
            tier: .quiet,
            size: .small
        ) {
            refreshFromButton()
        }
        .accessibilityHint(Text("Reads storage sizes and log entries again"))
    }

    // MARK: - Loading and filtering

    @MainActor
    private func refreshAll() async {
        reloadStorage()
        applyFilters()
        hasLoaded = true
    }

    @MainActor
    private func reloadStorage() {
        usage = env.storageUsage()
        counts = env.storageCounts()
    }

    @MainActor
    private func reloadLogs() {
        logs = env.diag.query(
            level: selectedLevel.rawValue,
            source: selectedSource.rawValue,
            query: appliedSearch,
            limit: Self.logLimit
        )
    }

    /// Commits the search field at once (cancelling any pending debounce) and
    /// re-reads the log with the current chips and search text.
    @MainActor
    private func applyFilters() {
        searchTask?.cancel()
        searchTask = nil
        appliedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        reloadLogs()
    }

    @MainActor
    private func scheduleSearch(_ text: String) {
        searchTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchTask = nil
            appliedSearch = ""
            reloadLogs()
            return
        }
        searchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.searchDebounceNanoseconds)
            guard !Task.isCancelled else { return }
            appliedSearch = trimmed
            reloadLogs()
        }
    }

    @MainActor
    private func selectLevel(_ option: DiagLevelFilter) {
        guard option != selectedLevel else { return }
        selectedLevel = option
        LithicHaptics.select()
        applyFilters()
    }

    @MainActor
    private func selectSource(_ option: DiagSourceFilter) {
        guard option != selectedSource else { return }
        selectedSource = option
        LithicHaptics.select()
        applyFilters()
    }

    // MARK: - Actions

    @MainActor
    private func refreshFromButton() {
        Task { @MainActor in
            await refreshAll()
            LithicHaptics.select()
        }
    }

    @MainActor
    private func copyAll() {
        UIPasteboard.general.string = env.diag.exportText()
        overlays.showPlacard("Logs copied")
        LithicHaptics.select()
    }

    @MainActor
    private func confirmClearLogs() {
        let appEnv = env
        let overlayCenter = overlays
        overlayCenter.present(LithicDialogModel(
            title: "Clear logs?",
            message: "Log entries and log files on this iPhone are removed. Diagnostics starts fresh.",
            actions: [
                LithicDialogAction(title: "Cancel", kind: .quiet, action: {}),
                LithicDialogAction(title: "Clear logs", kind: .danger) {
                    appEnv.clearLogs()
                    reloadStorage()
                    reloadLogs()
                    overlayCenter.showPlacard("Logs cleared")
                    LithicHaptics.select()
                }
            ]
        ))
    }
}

// MARK: - Filters

/// The log level chips: All, Warnings ("warn") and Errors ("error"), matching
/// `DiagLog.query(level:)`.
private enum DiagLevelFilter: String, CaseIterable, Identifiable {
    case all
    case warn
    case error

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .warn: return "Warnings"
        case .error: return "Errors"
        }
    }
}

/// The log source chips in the contract's order. `rawValue` is the exact
/// source `DiagLog.query(source:)` matches; "all" leaves the source open.
private enum DiagSourceFilter: String, CaseIterable, Identifiable {
    case all
    case playback
    case downloads
    case remote
    case auth
    case app
    case settings
    case share
    case providers

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .playback: return "Playback"
        case .downloads: return "Downloads"
        case .remote: return "Remote"
        case .auth: return "Auth"
        case .app: return "App"
        case .settings: return "Settings"
        case .share: return "Share"
        case .providers: return "Providers"
        }
    }
}

// MARK: - Formatting

/// Formatting shared by the diagnostics facts and log rows.
private enum DiagnosticsFormat {
    static let placeholder = "…"

    /// The contract's UTC timestamp ("2026-12-23T15:37:00.123Z") in a compact
    /// readable form ("2026-12-23 15:37:00Z"); falls back to the raw value when
    /// it is not the expected shape.
    static func timestamp(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 19 else {
            return trimmed.isEmpty ? placeholder : trimmed
        }
        let end = trimmed.index(trimmed.startIndex, offsetBy: 19)
        var text = String(trimmed[..<end]).replacingOccurrences(of: "T", with: " ")
        if trimmed.hasSuffix("Z") { text += "Z" }
        return text
    }

    static func levelTitle(_ level: String) -> String {
        switch level.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "warn", "warning": return "Warning"
        case "error": return "Error"
        case "debug": return "Debug"
        default: return "Info"
        }
    }

    /// "source / target" with either half omitted when empty; "app" is the
    /// honest fallback when both are empty.
    static func metaLine(source: String, target: String) -> String {
        let sourceText = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetText = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if sourceText.isEmpty && targetText.isEmpty { return "app" }
        if targetText.isEmpty { return sourceText }
        if sourceText.isEmpty { return targetText }
        return "\(sourceText) / \(targetText)"
    }
}

// MARK: - Log row

/// One log entry: a toned level badge, the source and target in mono
/// capitals, the UTC timestamp at the trailing edge, and the message wrapped
/// below. Readable on narrow screens; VoiceOver hears the whole line at once.
private struct DiagLogRow: View {
    let entry: DiagEntry
    let isLast: Bool

    @Environment(\.lithicTheme) private var theme

    private var metaLine: String {
        DiagnosticsFormat.metaLine(source: entry.source, target: entry.target)
    }

    private var timestampText: String {
        DiagnosticsFormat.timestamp(entry.timestamp)
    }

    private var accessibilityText: String {
        "\(DiagnosticsFormat.levelTitle(entry.level)). \(metaLine). \(entry.message). \(timestampText)"
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 8) {
                    DiagLevelBadge(level: entry.level)
                    LithicText(
                        metaLine,
                        role: .monoSm,
                        color: theme.colors.fg2,
                        tracking: 0.8,
                        uppercase: true,
                        lineLimit: 1
                    )
                    .minimumScaleFactor(0.75)
                    .layoutPriority(1)
                    Spacer(minLength: 4)
                    LithicText(
                        timestampText,
                        role: .monoSm,
                        color: theme.colors.fg3,
                        tracking: 0.4,
                        lineLimit: 1
                    )
                    .minimumScaleFactor(0.75)
                }
                LithicText(entry.message, role: .detail, color: theme.colors.fg)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, LithicMetrics.contentInsetCompact)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(accessibilityText))

            if !isLast {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
            }
        }
    }
}

/// The level badge: Info in lapis, Warning in amber, Error in jasper and
/// Debug in fg3, on a field plate cut 3 with a toned hairline. The word
/// carries the level; the tone only supports it.
private struct DiagLevelBadge: View {
    let level: String

    @Environment(\.lithicTheme) private var theme

    private var title: String {
        DiagnosticsFormat.levelTitle(level)
    }

    private var tone: Color {
        switch level.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "warn", "warning": return theme.colors.amber
        case "error": return theme.colors.jasper
        case "debug": return theme.colors.fg3
        default: return theme.colors.lapis
        }
    }

    var body: some View {
        LithicText(title, role: .monoSm, color: tone, tracking: 0.8, uppercase: true, lineLimit: 1)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background {
                CutRect(cut: LithicCut.badge)
                    .fill(theme.colors.field)
            }
            .overlay {
                CutRect(cut: LithicCut.badge)
                    .strokeBorder(tone.opacity(0.6), lineWidth: LithicMetrics.hairline)
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Top bar

/// The diagnostics cover's own top bar: a close chevron and the running line,
/// over the same paper fade the import sheet and Now Playing use so the line
/// stays readable while the page scrolls under it.
private struct DiagnosticsTopBar: View {
    let onClose: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onClose) {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(LithicIconButtonStyle(tier: .quiet, side: 44, glyphSize: 17))
            .accessibilityLabel(Text("Close diagnostics"))

            LithicText(
                "Ryotunes / Diagnostics",
                role: .monoSm,
                color: theme.colors.fg2,
                tracking: 1.4,
                uppercase: true,
                lineLimit: 1
            )
            .minimumScaleFactor(0.8)
            .layoutPriority(1)

            Spacer(minLength: 4)
        }
        .padding(.horizontal, LithicMetrics.contentInsetCompact)
        .frame(height: 48)
        .background {
            LinearGradient(
                colors: [theme.colors.ground.opacity(0.92), theme.colors.ground.opacity(0.0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        }
    }
}
