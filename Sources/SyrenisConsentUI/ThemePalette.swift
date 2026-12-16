import SwiftUI
import SyrenisConsentCore

/// Maps the container's web-style MobileThemeTokens onto SwiftUI values. The tokens mirror the
/// web banner's CSS custom properties, so values arrive as "#RRGGBB" (or short "#RGB", or
/// "#RRGGBBAA") and "8px"-style radii.
///
/// `shadowLevel` maps to the web banner's own shadow scale. The theme tokens exist to mirror the
/// banner's CSS custom properties: when in doubt about a token, match the banner rather than
/// inventing a native-only convention.
///
/// Tokens are applied AS AUTHORED, with no contrast floor: nothing here swaps in black or white
/// when a tenant's primary color fails a 5:1 contrast ratio. Android applies no such floor, and
/// the same container must render the same on both platforms.
///
/// Contrast is therefore set by the tenant's configuration, not enforced by either SDK at render
/// time. Do not add a floor here without adding the same one on Android, or the two platforms
/// render the same container differently.
public struct ThemePalette {

    public struct RGBA: Equatable {
        public let r: UInt8
        public let g: UInt8
        public let b: UInt8
        public let a: UInt8
    }

    public let primary: Color
    public let secondary: Color
    public let background: Color
    public let text: Color
    public let cornerRadius: CGFloat

    /// Drop shadow for a surface that floats over host content (layer 1). Derived from the
    /// container's `shadowLevel`, using the web banner's scale so one theme reads the same on web
    /// and native. `.none` yields a fully transparent colour, so the modifier is inert.
    public let shadow: Shadow

    /// The web banner's four levels, in native terms. Offsets and opacities are the banner's values:
    ///   subtle    0 1px 2px  rgba(0,0,0,0.05)
    ///   medium    0 4px 6px  rgba(0,0,0,0.10)
    ///   prominent 0 10px 15px rgba(0,0,0,0.10)
    ///
    /// CSS's second value is a DOWNWARD y-offset. A banner anchored to the bottom of the screen casts
    /// it upward in native terms, so `y` is negated - the shadow has to fall between the banner and
    /// the content it covers, not off the bottom of the display where nothing can see it.
    public struct Shadow: Equatable {
        public let color: Color
        public let radius: CGFloat
        public let y: CGFloat

        public static let none = Shadow(color: .clear, radius: 0, y: 0)

        static func level(_ raw: String) -> Shadow {
            switch raw.lowercased() {
            case "subtle":
                return Shadow(color: .black.opacity(0.05), radius: 2, y: -1)
            case "medium":
                return Shadow(color: .black.opacity(0.10), radius: 6, y: -4)
            case "prominent":
                return Shadow(color: .black.opacity(0.10), radius: 15, y: -10)
            default:
                // "none", and any value this SDK version does not know. An unrecognised level must
                // not invent a shadow the tenant did not ask for.
                return .none
            }
        }
    }

    public init(tokens: MobileThemeTokens) {
        primary = Self.color(tokens.primaryColor, fallback: .accentColor)
        secondary = Self.color(tokens.secondaryColor, fallback: .secondary)
        background = Self.color(tokens.backgroundColor, fallback: .clear)
        text = Self.color(tokens.textColor, fallback: .primary)
        cornerRadius = Self.parseRadius(tokens.borderRadius)
        shadow = Shadow.level(tokens.shadowLevel)
    }

    /// Parse "#RGB", "#RRGGBB", or "#RRGGBBAA". Returns nil for anything else (no silent guesses;
    /// callers fall back to a platform default so a malformed token cannot blank the sheet).
    public static func parseHex(_ value: String) -> RGBA? {
        guard value.hasPrefix("#") else { return nil }
        let hex = String(value.dropFirst())
        let expanded: String
        switch hex.count {
        case 3: expanded = hex.map { "\($0)\($0)" }.joined() + "FF"
        case 6: expanded = hex + "FF"
        case 8: expanded = hex
        default: return nil
        }
        guard expanded.allSatisfy(\.isHexDigit), let bits = UInt32(expanded, radix: 16) else { return nil }
        return RGBA(
            r: UInt8((bits >> 24) & 0xFF),
            g: UInt8((bits >> 16) & 0xFF),
            b: UInt8((bits >> 8) & 0xFF),
            a: UInt8(bits & 0xFF)
        )
    }

    /// Corner radius fallback, mirroring Kotlin's `ThemeTokenMapper.DEFAULT_RADIUS_DP`.
    public static let defaultRadius: CGFloat = 8

    /// The contract carries the corner radius as integer pixels, as the web banner's theme does,
    /// rendered as points. Zero is honoured as square corners; a NEGATIVE value is nonsense rather
    /// than a choice, so it falls back to `defaultRadius`. Matches Kotlin's
    /// `ThemeTokenMapper.radiusDp`, which clamps the same way: the radius is cosmetic, never an
    /// error.
    public static func parseRadius(_ value: Int) -> CGFloat {
        value >= 0 ? CGFloat(value) : defaultRadius
    }

    private static func color(_ token: String, fallback: Color) -> Color {
        guard let rgba = parseHex(token) else { return fallback }
        return Color(
            red: Double(rgba.r) / 255,
            green: Double(rgba.g) / 255,
            blue: Double(rgba.b) / 255,
            opacity: Double(rgba.a) / 255
        )
    }
}
