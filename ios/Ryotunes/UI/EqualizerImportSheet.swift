import SwiftUI
import UIKit

/// The import sheet, presented full screen from the equalizer section: paste
/// an AutoEQ or Equalizer APO parametric profile, optionally name it, and
/// import it. Empty input and parse/storage failures are shown inline; a
/// profile that imported with warnings shows the warnings list before closing.
/// On success the caller raises the "Imported N band(s)." placard (with
/// " Skipped N line(s)." when warnings came back).
struct EqualizerImportSheet: View {
    let onImported: (ParsedEqualizerProfile) -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var name = ""
    @State private var errorMessage: String?
    @State private var result: ParsedEqualizerProfile?
    @FocusState private var textFocused: Bool
    @FocusState private var nameFocused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            theme.colors.ground
                .ignoresSafeArea()
            RegistrationSheet()
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    LithicPageHead(
                        title: "Import profile",
                        lead: "Paste an AutoEQ or Equalizer APO parametric profile. Ryotunes reads its preamp and bands and applies the curve."
                    )

                    if let result {
                        resultSlab(result)
                            .padding(.top, LithicMetrics.headerBottom)
                    } else {
                        LithicSectionHead(title: "Profile", mark: "01 / 01")
                            .padding(.top, LithicMetrics.headerBottom)
                        inputSlab
                            .padding(.top, LithicMetrics.sectionTitleGap)
                    }

                    LithicColophon(pageID: "import profile")
                        .padding(.top, LithicMetrics.pageBottom)
                }
                .padding(.horizontal, LithicMetrics.pageInset)
                .padding(.top, 8)
                .padding(.bottom, LithicMetrics.pageInset)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .top, spacing: 0) {
                EqualizerImportTopBar(onClose: { dismiss() })
            }
        }
    }

    // MARK: Input

    private var inputSlab: some View {
        LithicSlab {
            VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        LithicText(
                            "Paste profile",
                            role: .monoSm,
                            color: theme.colors.fg3,
                            tracking: 1.2,
                            uppercase: true,
                            lineLimit: 1
                        )
                        Spacer(minLength: 8)
                        LithicPlaqueButton(
                            title: "Paste",
                            systemImage: "doc.on.clipboard",
                            tier: .quiet,
                            size: .small
                        ) {
                            pasteFromClipboard()
                        }
                        .accessibilityHint(Text("Pastes the clipboard into the profile field"))
                    }
                    profileEditor
                }

                nameField

                if let errorMessage {
                    LithicText(errorMessage, role: .detail, color: theme.colors.jasper)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Text("Error: \(errorMessage)"))
                }

                HStack(spacing: 8) {
                    LithicPlaqueButton(
                        title: "Import",
                        systemImage: "square.and.arrow.down",
                        tier: .gold,
                        size: .regular
                    ) {
                        performImport()
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var profileEditor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .lithicType(.body)
                .foregroundStyle(theme.colors.fg)
                .scrollContentBackground(.hidden)
                .focused($textFocused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
                .frame(height: 190)
                .accessibilityLabel(Text("Profile text"))
            if text.isEmpty {
                LithicText(
                    "Paste an AutoEQ or Equalizer APO parametric profile",
                    role: .body,
                    color: theme.colors.fg3
                )
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .background {
            CutRect(cut: LithicCut.mid)
                .fill(theme.colors.field)
        }
        .overlay {
            CutRect(cut: LithicCut.mid)
                .strokeBorder(textFocused ? theme.colors.fg2 : theme.colors.edge, lineWidth: LithicMetrics.hairline)
                .allowsHitTesting(false)
        }
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 8) {
            LithicText(
                "Save as (optional)",
                role: .monoSm,
                color: theme.colors.fg3,
                tracking: 1.2,
                uppercase: true,
                lineLimit: 1
            )
            TextField(
                "",
                text: $name,
                prompt: Text("Imported profile").foregroundStyle(theme.colors.fg3)
            )
            .lithicType(.body)
            .foregroundStyle(theme.colors.fg)
            .focused($nameFocused)
            .submitLabel(.done)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.words)
            .onSubmit { performImport() }
            .padding(.horizontal, LithicMetrics.searchInset)
            .frame(minHeight: LithicMetrics.searchHeight)
            .background {
                CutRect(cut: LithicCut.mid)
                    .fill(theme.colors.field)
            }
            .overlay {
                CutRect(cut: LithicCut.mid)
                    .strokeBorder(nameFocused ? theme.colors.fg2 : theme.colors.edge, lineWidth: LithicMetrics.hairline)
                    .allowsHitTesting(false)
            }
            .accessibilityLabel(Text("Save as (optional)"))
        }
    }

    // MARK: Result

    private func resultSlab(_ parsed: ParsedEqualizerProfile) -> some View {
        LithicSlab {
            VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                VStack(alignment: .leading, spacing: 2) {
                    LithicText("Profile imported", role: .row, color: theme.colors.fg)
                    LithicText(EqualizerCopy.importMessage(parsed), role: .detail, color: theme.colors.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !parsed.warnings.isEmpty {
                    LithicHairline(color: theme.colors.vein)
                    VStack(alignment: .leading, spacing: 6) {
                        LithicText(
                            "Skipped lines",
                            role: .monoSm,
                            color: theme.colors.fg3,
                            tracking: 1.2,
                            uppercase: true,
                            lineLimit: 1
                        )
                        ForEach(Array(parsed.warnings.enumerated()), id: \.offset) { pair in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(theme.colors.amber)
                                    .accessibilityHidden(true)
                                LithicText(pair.element, role: .detail, color: theme.colors.fg2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                HStack(spacing: 8) {
                    LithicPlaqueButton(
                        title: "Done",
                        tier: .gold,
                        size: .regular
                    ) {
                        finishImport(parsed)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: Actions

    @MainActor
    private func pasteFromClipboard() {
        guard let pasted = UIPasteboard.general.string, !pasted.isEmpty else { return }
        text = pasted
        errorMessage = nil
        textFocused = true
        LithicHaptics.tap()
    }

    @MainActor
    private func performImport() {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            errorMessage = "Paste a profile first."
            return
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let parsed = try env.equalizer.importProfile(
                text,
                name: trimmedName.isEmpty ? nil : trimmedName
            )
            errorMessage = nil
            if parsed.warnings.isEmpty {
                onImported(parsed)
                dismiss()
            } else {
                textFocused = false
                nameFocused = false
                result = parsed
                LithicHaptics.select()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func finishImport(_ parsed: ParsedEqualizerProfile) {
        onImported(parsed)
        dismiss()
    }
}

// MARK: - Top bar

/// The import sheet's own top bar: a close chevron and the running line, over
/// the same paper fade Now Playing and the add-to-playlist cover use so the
/// line stays readable while the page scrolls under it.
private struct EqualizerImportTopBar: View {
    let onClose: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onClose) {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(LithicIconButtonStyle(tier: .quiet, side: 44, glyphSize: 17))
            .accessibilityLabel(Text("Close import profile"))

            LithicText(
                "Ryotunes / Import profile",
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
