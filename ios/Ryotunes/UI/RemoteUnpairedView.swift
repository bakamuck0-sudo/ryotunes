import SwiftUI
import Foundation
import UIKit

/// The Computer place while this iPhone is not connected: nearby computers
/// found by Bonjour, a manual address and port form with a pairing code, the
/// saved computer's Reconnect plaque, and honest connecting, failed and
/// unauthorized states. Tapping a discovered computer asks for the code in a
/// Lithic prompt; the manual form takes host, port (default 8765) and code.
struct RemoteUnpairedView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    @State private var host = ""
    @State private var port = "8765"
    @State private var code = ""
    @State private var prompt: LithicPromptModel?
    @State private var lastAttempt: PairAttempt?

    private enum PairAttempt {
        case saved
        case discovered(RemoteComputer, String)
        case manual(host: String, port: Int, code: String)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                head
                instruction
                    .padding(.top, 8)
                if hasError {
                    errorContent
                        .padding(.top, LithicMetrics.headerBottom)
                }
                if isConnecting {
                    connectingContent
                        .padding(.top, LithicMetrics.headerBottom)
                } else {
                    if showsSavedSection {
                        savedSection
                            .padding(.top, LithicMetrics.headerBottom)
                    }
                    if showsPairingSections {
                        discoverySection
                            .padding(.top, LithicMetrics.headerBottom)
                        manualSection
                            .padding(.top, LithicMetrics.headerBottom)
                    }
                }
                LithicColophon(pageID: "computer")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 8)
            .padding(.bottom, LithicMetrics.pageInset)
        }
        .overlay {
            if let prompt {
                LithicPromptDialogView(model: prompt, onDismiss: { self.prompt = nil })
                    .id(prompt.id)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : LithicMotion.dialogInAnimation, value: prompt?.id)
        .onAppear {
            startDiscoveryIfNeeded()
        }
        .onDisappear {
            if env.remote.connectionState == .discovering {
                env.remote.stopDiscovery()
            }
        }
    }

    // MARK: - Head

    private var head: some View {
        LithicPageHead(
            title: "Computer",
            lead: "Control playback on your computer from this iPhone. Audio stays on the computer.",
            facts: [SpecFact(label: "State", value: statusWord, lit: statusLit)]
        )
    }

    private var instruction: some View {
        LithicText(
            "Open Ryotunes on your computer, turn on Phone remote in Settings, then enter the code shown there.",
            role: .body,
            color: theme.colors.fg2
        )
        .fixedSize(horizontal: false, vertical: true)
    }

    private var statusWord: String {
        switch env.remote.connectionState {
        case .connecting: return "Connecting"
        case .discovering: return "Searching"
        case .connected: return "Connected"
        case .idle: return "Not connected"
        case .unauthorized: return "Pair again"
        case .failed: return "Not connected"
        }
    }

    private var statusLit: Bool {
        switch env.remote.connectionState {
        case .connecting, .discovering, .connected: return true
        default: return false
        }
    }

    private var isConnecting: Bool {
        if case .connecting = env.remote.connectionState { return true }
        return false
    }

    private var hasError: Bool {
        switch env.remote.connectionState {
        case .unauthorized, .failed: return true
        default: return false
        }
    }

    // MARK: - Errors and connecting

    @ViewBuilder
    private var errorContent: some View {
        switch env.remote.connectionState {
        case .unauthorized(let message):
            LithicErrorSlab(
                title: "Pairing was not accepted",
                message: message,
                retryTitle: "Pair again",
                onRetry: { env.remote.startDiscovery() }
            )
        case .failed(let message):
            VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                LithicErrorSlab(
                    title: "Could not connect",
                    message: message,
                    retryTitle: "Try again",
                    onRetry: { retryFailed() }
                )
                if env.remote.hasSavedPairing {
                    HStack(spacing: 8) {
                        LithicPlaqueButton(
                            title: "Forget computer",
                            systemImage: "trash",
                            tier: .dangerLine,
                            size: .small
                        ) {
                            RemoteFeedback.confirmForget(env, overlays: overlays)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        default:
            EmptyView()
        }
    }

    private var connectingContent: some View {
        let name = RemoteCopy.computerName(env.remote.computerName ?? env.remote.pairing?.name)
        return VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
            LithicLoadSlab(
                title: "Connecting to \(name)",
                detail: "Asking Ryotunes on \(name) to accept this iPhone."
            )
            HStack(spacing: 8) {
                LithicPlaqueButton(title: "Cancel", systemImage: "xmark", tier: .quiet, size: .small) {
                    cancelConnecting()
                }
                Spacer(minLength: 0)
            }
        }
    }

    @MainActor
    private func cancelConnecting() {
        env.remote.disconnect()
        if !env.remote.hasSavedPairing {
            env.remote.startDiscovery()
        }
    }

    // MARK: - Sections shown

    private var showsSavedSection: Bool {
        guard env.remote.hasSavedPairing else { return false }
        switch env.remote.connectionState {
        case .idle, .discovering: return true
        default: return false
        }
    }

    private var showsPairingSections: Bool {
        switch env.remote.connectionState {
        case .idle, .discovering, .unauthorized: return true
        case .failed: return !env.remote.hasSavedPairing
        case .connecting, .connected: return false
        }
    }

    private var savedNumber: Int { 1 }
    private var discoveryNumber: Int { showsSavedSection ? 2 : 1 }
    private var manualNumber: Int { discoveryNumber + 1 }
    private var sectionTotal: Int { manualNumber }

    // MARK: - Saved computer

    private var savedSection: some View {
        let name = RemoteCopy.computerName(env.remote.pairing?.name ?? env.remote.computerName)
        return VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "Saved computer", mark: LithicOrdinal.mark(savedNumber, of: sectionTotal))
            LithicSlab {
                VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                    HStack(spacing: LithicMetrics.sectionTitleGap) {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(theme.colors.fg2)
                            .frame(width: 26, alignment: .leading)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            LithicText(name, role: .row, color: theme.colors.fg, lineLimit: 1)
                            LithicText("Paired on this iPhone", role: .detail, color: theme.colors.fg2, lineLimit: 1)
                        }
                        Spacer(minLength: 0)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            reconnectButton(name: name)
                            forgetButton
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            reconnectButton(name: name)
                            forgetButton
                        }
                    }
                }
            }
            .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    private func reconnectButton(name: String) -> some View {
        LithicPlaqueButton(
            title: "Reconnect",
            systemImage: "link",
            tier: .line,
            size: .small
        ) {
            reconnectSaved()
        }
        .accessibilityLabel(Text("Reconnect to \(name)"))
        .accessibilityHint(Text("Uses the saved pairing to connect to \(name)"))
    }

    private var forgetButton: some View {
        LithicPlaqueButton(
            title: "Forget",
            systemImage: "trash",
            tier: .dangerLine,
            size: .small
        ) {
            RemoteFeedback.confirmForget(env, overlays: overlays)
        }
        .accessibilityLabel(Text("Forget computer"))
        .accessibilityHint(Text("Removes the saved pairing from this iPhone"))
    }

    // MARK: - Nearby computers

    private var discoverySection: some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "On your network", mark: LithicOrdinal.mark(discoveryNumber, of: sectionTotal))
            discoveryBody
                .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    @ViewBuilder
    private var discoveryBody: some View {
        let computers = env.remote.computers
        if !computers.isEmpty {
            LithicSlab(inset: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(computers.enumerated()), id: \.element.id) { pair in
                        RemoteComputerRow(
                            computer: pair.element,
                            isLast: pair.offset == computers.count - 1
                        ) {
                            presentPairPrompt(for: pair.element)
                        }
                    }
                }
            }
            if env.remote.isDiscovering {
                HStack(spacing: 8) {
                    WorkingSeal(size: 12, color: theme.colors.lapis)
                    LithicText("Still looking for computers", role: .detail, color: theme.colors.lapis, lineLimit: 1)
                    Spacer(minLength: 0)
                }
                .padding(.top, 8)
                .accessibilityElement(children: .combine)
            }
        } else {
            switch env.remote.discoveryState {
            case .searching:
                VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                    LithicLoadSlab(
                        title: "Looking for computers",
                        detail: "Searching your local network for Ryotunes."
                    )
                    searchAgainRow
                }
            case .denied:
                VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                    LithicErrorSlab(
                        title: "Local network access is off",
                        message: "Allow Ryotunes to find devices on your local network in iPhone Settings, or pair with an address below.",
                        retryTitle: "Search again",
                        onRetry: { env.remote.startDiscovery() }
                    )
                    HStack(spacing: 8) {
                        LithicPlaqueButton(
                            title: "Open Settings",
                            systemImage: "gearshape",
                            tier: .line,
                            size: .small
                        ) {
                            openPhoneSettings()
                        }
                        Spacer(minLength: 0)
                    }
                }
            case .failed(let message):
                LithicErrorSlab(
                    title: "Could not search your network",
                    message: message,
                    onRetry: { env.remote.startDiscovery() }
                )
            case .ready, .idle:
                VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                    LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                        VStack(alignment: .leading, spacing: 2) {
                            LithicText("No computers found yet", role: .row, color: theme.colors.fg)
                            LithicText(
                                "Make sure Phone remote is on in Ryotunes on your computer, and both are on the same network.",
                                role: .detail,
                                color: theme.colors.fg2
                            )
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    searchAgainRow
                }
            }
        }
    }

    private var searchAgainRow: some View {
        HStack(spacing: 8) {
            LithicPlaqueButton(
                title: "Search again",
                systemImage: "arrow.clockwise",
                tier: .line,
                size: .small
            ) {
                LithicHaptics.select()
                env.remote.startDiscovery()
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Manual pairing

    private var manualSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "Pair with a code", mark: LithicOrdinal.mark(manualNumber, of: sectionTotal))
            LithicSlab {
                VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                    LithicText(
                        "If your computer doesn't appear above, enter its network address and the pairing code.",
                        role: .detail,
                        color: theme.colors.fg2
                    )
                    .fixedSize(horizontal: false, vertical: true)

                    RemoteTextField(
                        label: "Address",
                        placeholder: "192.168.1.20 or studio.local",
                        text: $host,
                        keyboardType: .URL,
                        autocapitalization: .never
                    )

                    RemoteTextField(
                        label: "Port",
                        placeholder: "8765",
                        text: $port,
                        keyboardType: .numberPad,
                        autocapitalization: .never
                    )
                    .onChange(of: port) { _, newValue in
                        let digits = RemoteCode.digits(newValue)
                        if digits != newValue { port = digits }
                    }

                    if let portError {
                        LithicText(portError, role: .caption, color: theme.colors.jasper)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    RemoteTextField(
                        label: "Pairing code",
                        placeholder: "XXXX-XXXX",
                        text: $code,
                        keyboardType: .asciiCapable,
                        autocapitalization: .characters,
                        onSubmit: { submitManual() }
                    )
                    .onChange(of: code) { _, newValue in
                        let formatted = RemoteCode.format(newValue)
                        if formatted != newValue { code = formatted }
                    }

                    HStack(spacing: 8) {
                        LithicPlaqueButton(
                            title: "Pair and connect",
                            systemImage: "link",
                            tier: .gold,
                            size: .regular,
                            isEnabled: canSubmitManual
                        ) {
                            submitManual()
                        }
                        .accessibilityHint(Text("Connects to this computer and saves the pairing"))
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    private var manualHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var manualPort: Int? {
        let trimmed = port.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed), (1...65535).contains(value) else { return nil }
        return value
    }

    private var manualCode: String {
        code.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var portError: String? {
        guard !port.isEmpty, manualPort == nil else { return nil }
        return "Port must be a number from 1 to 65535."
    }

    private var canSubmitManual: Bool {
        !manualHost.isEmpty && manualPort != nil && !manualCode.isEmpty
    }

    // MARK: - Actions

    @MainActor
    private func startDiscoveryIfNeeded() {
        guard env.remote.connectionState == .idle, !env.remote.hasSavedPairing else { return }
        if !env.remote.isDiscovering {
            env.remote.startDiscovery()
        }
    }

    @MainActor
    private func openPhoneSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }

    @MainActor
    private func presentPairPrompt(for computer: RemoteComputer) {
        let name = computer.name
        prompt = LithicPromptModel(
            title: "Pair with \(name)",
            message: "Enter the 8-character code shown under Phone remote in Ryotunes Settings on \(name).",
            placeholder: "Pairing code",
            confirmTitle: "Pair",
            confirmKind: .gold,
            initialText: "",
            onConfirm: { rawCode in
                beginPair(computer: computer, code: rawCode)
            }
        )
    }

    @MainActor
    private func beginPair(computer: RemoteComputer, code rawCode: String) {
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lastAttempt = .discovered(computer, trimmed)
        Task { @MainActor in
            await env.remote.pair(code: trimmed, computer: computer)
        }
    }

    @MainActor
    private func submitManual() {
        guard let portValue = manualPort else { return }
        let trimmedHost = manualHost
        let trimmedCode = manualCode
        guard !trimmedHost.isEmpty, !trimmedCode.isEmpty else { return }
        lastAttempt = .manual(host: trimmedHost, port: portValue, code: trimmedCode)
        Task { @MainActor in
            await env.remote.connectManual(host: trimmedHost, port: portValue, code: trimmedCode)
        }
    }

    @MainActor
    private func reconnectSaved() {
        lastAttempt = .saved
        LithicHaptics.select()
        Task { @MainActor in
            await env.remote.connectSaved()
        }
    }

    @MainActor
    private func retryFailed() {
        if env.remote.hasSavedPairing {
            reconnectSaved()
            return
        }
        switch lastAttempt {
        case .saved:
            reconnectSaved()
        case .discovered(let computer, let code):
            beginPair(computer: computer, code: code)
        case .manual(let host, let port, let code):
            lastAttempt = .manual(host: host, port: port, code: code)
            Task { @MainActor in
                await env.remote.connectManual(host: host, port: port, code: code)
            }
        case .none:
            env.remote.startDiscovery()
        }
    }
}

// MARK: - Nearby computer row

/// One discovered computer: the desktop glyph, its name, "Tap to pair" and a
/// chevron, at least 60 pt tall with the whole row tappable.
private struct RemoteComputerRow: View {
    let computer: RemoteComputer
    let isLast: Bool
    let onPair: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            Button {
                LithicHaptics.select()
                onPair()
            } label: {
                HStack(spacing: LithicMetrics.sectionTitleGap) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 19, weight: .regular))
                        .foregroundStyle(theme.colors.fg2)
                        .frame(width: 26, alignment: .leading)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        LithicText(computer.name, role: .row, color: theme.colors.fg, lineLimit: 1)
                        LithicText("Tap to pair", role: .detail, color: theme.colors.fg2, lineLimit: 1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.colors.fg3)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, LithicMetrics.contentInsetCompact)
                .frame(minHeight: 60)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(LithicRowButtonStyle(cut: LithicCut.small))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(computer.name))
            .accessibilityHint(Text("Pairs with this computer"))
            .accessibilityAddTraits(.isButton)

            if !isLast {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
            }
        }
    }
}
