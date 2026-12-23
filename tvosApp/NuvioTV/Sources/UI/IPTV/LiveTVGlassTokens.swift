import SwiftUI

/// Measures and colours of the glass Live TV screen (generation 2), transcribed from Android.
/// Points = Android dp x 2 (fonts: sp x 2). Android root: app/src/main/java/com/nuvio/tv/.
enum LiveTVGlassTokens {
    /// Android forces moving blur off on Live TV (GlassLocals.kt:54-55, GlassScaffold.kt:182); panels draw
    /// backing + fill + border only. True adds `.ultraThinMaterial` under the backing.
    static let liveBlur = false

    // MARK: - Spacing (ui/theme/SpacingTokens.kt:55-70)

    static let spacingXXS: CGFloat = 4   // Android SpacingTokens.kt:61 xxs 2dp
    static let spacingXS: CGFloat = 8    // Android SpacingTokens.kt:62 xs 4dp
    static let spacingSM: CGFloat = 16   // Android SpacingTokens.kt:63 sm 8dp
    static let spacingMD: CGFloat = 24   // Android SpacingTokens.kt:64 md 12dp
    static let spacingLG: CGFloat = 32   // Android SpacingTokens.kt:65 lg 16dp
    static let spacingXL: CGFloat = 48   // Android SpacingTokens.kt:66 xl 24dp

    // MARK: - Screen layout (ui/screens/livetv/LiveTvGlassTokens.kt)

    static let screenInset: CGFloat = 52             // Android LiveTvGlassTokens.kt:27 26dp
    /// The screen's safe top on tvOS (60 pt at 1080p), the sidebar shell's panel top (2.2 T11, D89): Android's
    /// window top, since its glass screen applies no insets (LiveTvGlassScreen.kt:484-525).
    static let screenSafeTop: CGFloat = 60
    static let layerGap: CGFloat = 24                // Android LiveTvGlassTokens.kt:30 12dp
    static let topRowHeight: CGFloat = 96            // Android LiveTvGlassTokens.kt:33 48dp
    static let progressLineHeight: CGFloat = 8       // Android LiveTvGlassTokens.kt:36 4dp
    /// max(42, bodySmall line 16 x 2 + 8) dp = 42dp (LiveTvGlassTokens.kt:39-45, LiveTvGlassLayout.kt:190-191, :138).
    static let guideRowHeight: CGFloat = 84          // Android LiveTvGlassLayout.kt:138 42dp
    static let guideChannelColumnWidth: CGFloat = 300 // Android LiveTvGlassTokens.kt:48 150dp
    static let guideLogoSize: CGFloat = 44           // Android LiveTvGlassTokens.kt:54 22dp
    static let guideTimeBarHeight: CGFloat = 40      // Android LiveTvGlassTokens.kt:61 20dp
    static let guideTopReserve: CGFloat = 288        // Android LiveTvGlassTokens.kt:67 144dp
    /// Android LiveTvGlassLayout.kt:135 LIVE_TV_GLASS_GUIDE_MAX_ROWS.
    static let guideMaxRows = 4
    /// Programme box logo (LiveTvGlassScreen.kt:988 ChannelLogoOrInitial size 20dp).
    static let programmeLogoSize: CGFloat = 40
    /// Programme box width as a fraction of the screen (LiveTvGlassScreen.kt:553).
    static let programmeBoxWidthFraction: CGFloat = 0.20
    /// Message column width fraction (LiveTvGlassScreen.kt:537).
    static let messageWidthFraction: CGFloat = 0.70
    /// Empty-state surface (LiveTvGlassScreen.kt:612): width 0.60 of the screen, height 160dp.
    static let emptyStateWidthFraction: CGFloat = 0.60
    static let emptyStateHeight: CGFloat = 320       // Android LiveTvGlassScreen.kt:612 160dp
    /// Top row icon (GlassControls.kt:43 GlassControlIconSize 22dp).
    static let controlIconSize: CGFloat = 44

    // MARK: - Shapes (ui/theme/ShapeTokens.kt, RadiusTokens)

    static let panelCornerRadius: CGFloat = 40       // Android ShapeTokens.kt:69 sidePanel = radius xxl 20dp
    static let cellCornerRadius: CGFloat = 24        // Android ShapeTokens.kt:64 button = radius md 12dp

    // MARK: - Type (ui/theme/Type.kt:100-150), size / line height

    static let bodySmallSize: CGFloat = 24           // Android Type.kt:123-129 bodySmall 12sp
    static let bodySmallLine: CGFloat = 32           // Android Type.kt:127 16sp
    static let labelSmallSize: CGFloat = 20          // Android Type.kt:144-149 labelSmall 10sp medium
    static let labelSmallLine: CGFloat = 28          // Android Type.kt:148 14sp
    static let labelLargeSize: CGFloat = 28          // Android Type.kt:130-136 labelLarge 14sp medium
    static let titleSmallSize: CGFloat = 28          // Android Type.kt:102-108 titleSmall 14sp medium
    static let bodyMediumSize: CGFloat = 28          // Android Type.kt:116-122 bodyMedium 14sp normal
    static let lineHeight20: CGFloat = 40            // Android Type.kt 20sp (labelLarge, titleSmall, bodyMedium)

    static let bodySmall = Font.system(size: bodySmallSize, weight: .regular)
    static let labelSmall = Font.system(size: labelSmallSize, weight: .medium)
    static let labelLarge = Font.system(size: labelLargeSize, weight: .medium)
    static let titleSmall = Font.system(size: titleSmallSize, weight: .medium)
    static let bodyMedium = Font.system(size: bodyMediumSize, weight: .regular)

    // MARK: - Glass colours (ui/theme/GlassTokens.kt:70-95)

    static let fillTop = Color.white.opacity(0.16)          // Android GlassTokens.kt:72
    static let fillBottom = Color.white.opacity(0.06)       // Android GlassTokens.kt:73
    static let selectedFillTop = Color.white.opacity(0.24)  // Android GlassTokens.kt:74
    static let selectedFillBottom = Color.white.opacity(0.13) // Android GlassTokens.kt:75
    static let border = Color.white.opacity(0.20)           // Android GlassTokens.kt:76
    static let backingAlpha: Double = 0.26                  // Android GlassTokens.kt:78 black .26
    static let backing = Color.black.opacity(backingAlpha)
    static let track = Color.white.opacity(0.18)            // Android GlassTokens.kt:80
    static let scrimTop = Color.black.opacity(0.30)         // Android GlassTokens.kt:81
    static let scrimBottom = Color.black.opacity(0.62)      // Android GlassTokens.kt:82
    static let focusedScale: CGFloat = 1.03                 // Android GlassTokens.kt:87
    static let borderWidth: CGFloat = 2                     // Android GlassTokens.kt:88 1dp
    static let focusRingWidth: CGFloat = 4                  // Android GlassTokens.kt:89 2dp

    /// Backing at alpha 0.74 (Android LiveTvGlassTokens.kt:25 `backing.copy(alpha = 0.74f)`).
    static let panelBacking = Color.black.opacity(0.74)

    /// Content colours (ui/components/glass/GlassDefaults.kt:119-128): onOverlay, and at 0.70.
    static let content = Color.white
    static let mutedContent = Color.white.opacity(0.70)
    /// Focused control: white-ish fill, dark content (tvOS choice; Android uses the theme accent fill).
    static let focusedFill = Color.white.opacity(0.92)
    static let focusedContent = Color.black
    /// Android PrimitiveTokens.kt:45 error 0xFFCF6679.
    static let error = Color(red: 0xCF / 255.0, green: 0x66 / 255.0, blue: 0x79 / 255.0)
    /// Android PrimitiveTokens.kt:47 success 0xFF4CAF50 (NuvioTheme Success; the provider menu's "✓" line, 2.2 T6).
    static let success = Color(red: 0x4C / 255.0, green: 0xAF / 255.0, blue: 0x50 / 255.0)
    /// Programme progress fill. Android GlassDefaults.kt:157 falls back to the theme accent; tvOS has none shared.
    static let accent = Color.white.opacity(0.90)

    static var fill: LinearGradient {
        LinearGradient(colors: [fillTop, fillBottom], startPoint: .top, endPoint: .bottom)
    }

    static var selectedFill: LinearGradient {
        LinearGradient(colors: [selectedFillTop, selectedFillBottom], startPoint: .top, endPoint: .bottom)
    }

    /// Scrim over the live picture (Android LiveTvGlassTokens.kt:76-90): dark at the top, clear at 0.22,
    /// backing at alpha 0.10 at 0.45, scrimBottom at the bottom.
    static var videoScrim: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: scrimTop, location: 0),
                .init(color: .clear, location: 0.22),
                .init(color: Color.black.opacity(0.10), location: 0.45),
                .init(color: scrimBottom, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}
