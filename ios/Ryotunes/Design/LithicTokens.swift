import SwiftUI

// Lithic design tokens for Ryotunes on iOS.
//
// Values come from two places:
//   - Ryoku's Lithic library: `docs/lithic/tokens.json`, `style.json`,
//     `library/go/tokens`, `library/go/kit` (cuts, alpha, space, motion,
//     registration sheet, tick ruler, plaques, slider, toggle, empty state).
//   - Ryotunes' own look: `internal/client/ui/look/{geometry,brand,count}.go`
//     and `chrome/{compactplayer,bottomnav}.go` (frame heights, brand colours,
//     the compact player strip, the bottom navigation).
//
// Anything marked "iOS" is an adaptation for a touch screen: a 44 pt hit target
// around a 32 pt control, a handle on the seek bar, or a Dynamic Type cap.
// Everything else is the desktop value.

// MARK: - Cuts

/// 45 degree chamfers, in points. Lithic draws no rounded corner; a surface
/// writes a cut and the shape turns it into the chamfer (design.md section 5).
enum LithicCut {
    /// Small tokens.
    static let token: CGFloat = 3
    /// Toggle track and tooltip.
    static let toggleTrack: CGFloat = 4
    static let tooltip: CGFloat = 4
    /// Toggle knob.
    static let toggleKnob: CGFloat = 2
    /// The selected segment; an inset shape, not a standard surface.
    static let segment: CGFloat = 5
    /// Rows, icon buttons, small plaques, search hits.
    static let small: CGFloat = 8
    /// Plaques, fields, slabs, dialogs, the page pane.
    static let mid: CGFloat = 8
    /// Popovers, menus, placards.
    static let menu: CGFloat = 8
    static let overlay: CGFloat = 8
    static let placard: CGFloat = 8
    /// Dialogs and the page pane's top corners.
    static let large: CGFloat = 8
    /// The library's notch; serves other app shapes.
    static let notch: CGFloat = 12
    /// A plaque pressed: cut grows by `pressCutGrow` (8 -> 12).
    static let buttonPressed: CGFloat = 12
    /// Covers in the compact player (`look.Shape{Cut: 6}` in compactplayer.go).
    static let artThumb: CGFloat = 6
    /// Badges and keys.
    static let badge: CGFloat = 3
    /// The empty state's octagonal frame (72 pt * 0.293, as `artPath`).
    static let emptyFrame: CGFloat = 21
}

// MARK: - Space

/// The spacing run: 4, 8, 13, 21, 34, 55 (tokens.json space.s1...s6).
enum LithicSpace {
    static let s1: CGFloat = 4
    static let s2: CGFloat = 8
    static let s3: CGFloat = 13
    static let s4: CGFloat = 21
    static let s5: CGFloat = 34
    static let s6: CGFloat = 55
}

// MARK: - Alpha

/// Alpha levels from tokens.json alpha.
enum LithicAlpha {
    static let disabled: Double = 0.5
    static let hoverFill: Double = 0.10
    static let hoverPlane: Double = 0.06
    static let pressRow: Double = 0.08
    static let pressPlane: Double = 0.06
    static let hatch: Double = 0.30
    static let onSel2: Double = 0.20
    static let selMix: Double = 0.50
    static let scrimDark: Double = 0.62
    static let scrimLight: Double = 0.45
    /// Selection wash: sel at .16 in dark, .14 in light (Lithic.container).
    static let selectDark: Double = 0.16
    static let selectLight: Double = 0.14
    /// Hub washes of fg over the paper (Tone.qml): dark / light.
    static let lineDark: Double = 0.08
    static let lineLight: Double = 0.10
    static let guideDark: Double = 0.16
    static let guideLight: Double = 0.20
    static let guideLitDark: Double = 0.36
    static let guideLitLight: Double = 0.42
    static let hoverDark: Double = 0.06
    static let hoverLight: Double = 0.07
    static let pressDark: Double = 0.10
    static let pressLight: Double = 0.12
    /// Registration sheet inks (kit/regsheet.go): dots, pluses, corner crosses.
    static let regDotDark: Double = 0.07
    static let regDotLight: Double = 0.10
    static let regPlusDark: Double = 0.13
    static let regPlusLight: Double = 0.16
    static let regCrossDark: Double = 0.32
    static let regCrossLight: Double = 0.36
    /// The folio's faint ink (unused on phone widths, kept for parity).
    static let folioDark: Double = 0.05
    static let folioLight: Double = 0.07
}

// MARK: - Metrics

/// Frame and component sizes in points.
enum LithicMetrics {
    // Lines and press
    static let hairline: CGFloat = 1
    static let pressCutGrow: CGFloat = 4
    static let pressSink: CGFloat = 1

    /// Every control keeps at least 44 pt of tappable height on iPhone.
    static let hitTarget: CGFloat = 44

    // Plaques (components.md, plaque geometry)
    static let plaqueHeight: CGFloat = 40
    static let plaqueSmallHeight: CGFloat = 32
    static let plaqueInset: CGFloat = 18
    static let plaqueSmallInset: CGFloat = 13
    static let plaqueIcon: CGFloat = 19
    static let plaqueSmallIcon: CGFloat = 17
    static let plaqueGap: CGFloat = 8
    static let plaqueSmallGap: CGFloat = 6

    // Icon buttons: the Hub's 34 x 34 glyph button; the iPhone hit target is 44.
    static let iconButton: CGFloat = 44
    static let iconButtonGlyph: CGFloat = 20
    static let iconButtonGlyphSmall: CGFloat = 17

    // Frame heights (look/geometry.go)
    static let topBarHeight: CGFloat = 56
    static let bottomBarHeight: CGFloat = 56
    static let playerBarHeight: CGFloat = 88
    static let playerCompactHeight: CGFloat = 64
    static let contentInsetCompact: CGFloat = 13
    static let contentInsetMedium: CGFloat = 21
    static let contentInsetExpanded: CGFloat = 34

    // Compact player strip (compactplayer.go, mini.go): 64 tall, 44 cover cut 6.
    static let miniPlayerHeight: CGFloat = 64
    static let miniArt: CGFloat = 44
    static let miniArtCut: CGFloat = 6
    static let miniInset: CGFloat = 13
    static let bladeThickness: CGFloat = 2

    // Bottom navigation (bottomnav.go): 56 tall; the tile sits inside a 4 pt inset.
    static let bottomItemInset: CGFloat = 4
    static let bottomItemHeight: CGFloat = 48
    static let bottomGlyph: CGFloat = 19

    // Page sheet (layout.md, page head and sections)
    static let pageInset: CGFloat = 21
    static let pageBottom: CGFloat = 34
    static let headerBottom: CGFloat = 26
    static let sectionTitleGap: CGFloat = 13
    static let sectionBelow: CGFloat = 21
    static let slabInset: CGFloat = 21
    static let slabCut: CGFloat = 8
    static let slabTitleGap: CGFloat = 13
    static let slabBelow: CGFloat = 21
    static let factsLabelWidth: CGFloat = 140
    static let factsRowHeight: CGFloat = 44
    static let factsColumnGap: CGFloat = 21
    static let dialogPadding: CGFloat = 21
    static let dialogTitleGap: CGFloat = 13
    static let dialogActionsGap: CGFloat = 21
    static let dialogActionGap: CGFloat = 8
    static let dialogMaxWidth: CGFloat = 420

    // Empty state (kit/empty.go)
    static let emptyFrame: CGFloat = 72
    static let emptyIcon: CGFloat = 30
    static let emptyBodyMax: CGFloat = 420
    static let emptyFrameGap: CGFloat = 21
    static let emptyTitleGap: CGFloat = 8

    // Placard (components.md, Notices with Undo)
    static let placardHeight: CGFloat = 48
    static let placardInset: CGFloat = 16
    static let placardWidthMax: CGFloat = 560
    static let placardBlade: CGFloat = 2
    static let placardBottom: CGFloat = 8

    // Registration sheet (kit/regsheet.go): 24 cell, every fourth crossing a plus,
    // a 7 pt plus (3 pt arm) and a 13 pt register cross (6 pt arm) 14 in from each corner.
    static let regCell: CGFloat = 24
    static let regEvery: Int = 4
    static let regMargin: CGFloat = 14
    static let regPlusArm: CGFloat = 3
    static let regCrossArm: CGFloat = 6

    // Masthead and tick ruler (kit/tickruler.go, layout.md)
    static let mastheadHeight: CGFloat = 22
    static let mastheadGap: CGFloat = 10
    static let rulerPitch: CGFloat = 8
    static let rulerHeight: CGFloat = 7
    static let rulerTall: CGFloat = 7
    static let rulerShort: CGFloat = 4
    static let rulerEvery: Int = 5
    static let rulerMarkerWidth: CGFloat = 24
    static let rulerMarkerHeight: CGFloat = 3
    static let mastheadTrackingPlace: CGFloat = 1.4
    static let mastheadTrackingFacts: CGFloat = 1.2
    static let mastheadTrackingSection: CGFloat = 0.8

    // Slider and seek bar (tokens.size.slider*)
    static let sliderTrack: CGFloat = 6
    static let sliderHandleWidth: CGFloat = 8
    static let sliderHandleHeight: CGFloat = 20
    /// iOS: the handle widens 2 pt while held.
    static let sliderHandlePressWidth: CGFloat = 10
    /// iOS: 44 pt hit target around the 32 pt control.
    static let sliderHeight: CGFloat = 44

    // Toggle (components.md, Toggle)
    static let toggleWidth: CGFloat = 40
    static let toggleHeight: CGFloat = 22
    static let toggleInset: CGFloat = 4
    static let toggleKnob: CGFloat = 14

    // Search field (tokens.size.search*)
    static let searchHeight: CGFloat = 44
    static let searchInset: CGFloat = 14

    // Chips (components.md, Filters)
    static let chipHeight: CGFloat = 32
    static let chipInset: CGFloat = 13
    static let chipGap: CGFloat = 4

    // Plate registration ticks (components.md, The plate)
    static let plateTickLength: CGFloat = 10
    static let plateTickOffset: CGFloat = 6
}
