import SwiftUI
import Observation

// MARK: - Models

/// One action of a Lithic dialog: a quiet Cancel or Dismiss, a gold verb, or
/// a destructive `danger` verb (Lithic/Confirm.qml).
struct LithicDialogAction: Identifiable {
    enum Kind {
        case quiet
        case gold
        case danger
    }

    let id: UUID
    let title: String
    let kind: Kind
    let action: () -> Void

    init(title: String, kind: Kind = .quiet, action: @escaping () -> Void) {
        self.id = UUID()
        self.title = title
        self.kind = kind
        self.action = action
    }
}

/// A question or notice shown over the scrim in the centre of the screen.
struct LithicDialogModel: Identifiable {
    let id: UUID
    let title: String
    let message: String
    let actions: [LithicDialogAction]

    init(title: String, message: String, actions: [LithicDialogAction]) {
        self.id = UUID()
        self.title = title
        self.message = message
        self.actions = actions
    }
}

/// A placard: the notice every change raises, with a 5 s drain blade.
struct LithicPlacardModel: Identifiable, Equatable {
    let id: UUID
    let message: String
}

// MARK: - Overlay center

/// Holds the one dialog and the one placard the app shows at a time. RootView
/// owns it, injects it with `.environment(overlays)` and draws both above the
/// whole shell, so a dialog from the Library covers the bottom navigation too.
@MainActor
@Observable
final class LithicOverlayCenter {
    var dialog: LithicDialogModel?
    var placard: LithicPlacardModel?

    @ObservationIgnored private var placardTask: Task<Void, Never>?

    init() {}

    func present(_ dialog: LithicDialogModel) {
        self.dialog = dialog
    }

    func dismissDialog() {
        dialog = nil
    }

    /// Shows a notice for its 5 s life (tokens motion.placardLife).
    func showPlacard(_ message: String) {
        placardTask?.cancel()
        let model = LithicPlacardModel(id: UUID(), message: message)
        placard = model
        placardTask = Task { [weak self] in
            let nanoseconds = UInt64(LithicMotion.placardLife * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            if self?.placard?.id == model.id {
                self?.placard = nil
            }
        }
    }

    func dismissPlacard() {
        placardTask?.cancel()
        placardTask = nil
        placard = nil
    }
}

// MARK: - Dialog view

/// The Lithic dialog: a `stone4` plane cut 8 with a vein hairline over the
/// scrim, the title in `section`, the body in `body` `fg2`, and the actions
/// from the start edge, 8 apart. A press on the scrim dismisses it.
struct LithicDialogView: View {
    let model: LithicDialogModel
    let onDismiss: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        ZStack {
            theme.colors.scrim
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                LithicText(model.title, role: .section, color: theme.colors.fg)
                    .accessibilityAddTraits(.isHeader)
                LithicText(model.message, role: .body, color: theme.colors.fg2)
                    .padding(.top, LithicMetrics.dialogTitleGap)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: LithicMetrics.dialogActionGap) {
                    ForEach(model.actions) { action in
                        Button(action.title) {
                            onDismiss()
                            action.action()
                        }
                        .buttonStyle(LithicPlaqueButtonStyle(tier: tier(for: action.kind), size: .small))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, LithicMetrics.dialogActionsGap)
            }
            .padding(LithicMetrics.dialogPadding)
            .frame(maxWidth: LithicMetrics.dialogMaxWidth, alignment: .leading)
            .background {
                CutRect(cut: LithicCut.overlay)
                    .fill(theme.colors.stone4)
            }
            .overlay {
                CutRect(cut: LithicCut.overlay)
                    .strokeBorder(theme.colors.vein, lineWidth: LithicMetrics.hairline)
            }
            .padding(.horizontal, 21)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }

    private func tier(for kind: LithicDialogAction.Kind) -> LithicPlaqueTier {
        switch kind {
        case .quiet: return .quiet
        case .gold: return .gold
        case .danger: return .danger
        }
    }
}

// MARK: - Placard view

/// A Lithic placard: a `sel` plane cut 8 with a vein hairline, the message in
/// `onSel` inset 16, and a 2 pt `onSel` blade draining across its 5 s life.
/// With motion reduced the blade stays whole and the timer still runs.
struct LithicPlacardView: View {
    let model: LithicPlacardModel
    let onDismiss: () -> Void

    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drain: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                LithicText(model.message, role: .body, color: theme.colors.onSel, lineLimit: 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    onDismiss()
                } label: {
                    Text("Dismiss")
                        .lithicType(.label)
                        .foregroundStyle(theme.colors.onSel)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Dismiss notice"))
            }
            .padding(.horizontal, LithicMetrics.placardInset)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .frame(minHeight: LithicMetrics.placardHeight - LithicMetrics.placardBlade)

            Rectangle()
                .fill(theme.colors.onSel)
                .frame(height: LithicMetrics.placardBlade)
                .scaleEffect(x: max(drain, 0.0001), anchor: .leading)
        }
        .frame(maxWidth: LithicMetrics.placardWidthMax)
        .background {
            CutRect(cut: LithicCut.placard)
                .fill(theme.colors.sel)
        }
        .overlay {
            CutRect(cut: LithicCut.placard)
                .strokeBorder(theme.colors.vein, lineWidth: LithicMetrics.hairline)
        }
        .clipShape(CutRect(cut: LithicCut.placard))
        .onAppear {
            guard !reduceMotion else {
                drain = 1
                return
            }
            drain = 1
            withAnimation(LithicMotion.drainAnimation) {
                drain = 0
            }
        }
        .accessibilityElement(children: .contain)
    }
}
