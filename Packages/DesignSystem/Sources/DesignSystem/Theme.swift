import AppKit
import SwiftUI

/// Single source of truth for the look, in a dark and a light variant.
///
/// The palette follows Claude's own apps: warm off-white paper and near-black
/// ink in light, a warm charcoal in dark, and OpenConvoy's cobalt as the one
/// accent.
/// Low-chroma greys with a little warmth are easier on the eyes over a long
/// session than the saturated blue-black the app used to draw.
///
/// Every colour here is **dynamic**: it resolves against the appearance of the
/// view drawing it, so the whole app follows `AppTheme` (System, Light, Dark)
/// without a view having to know which is on.
public enum Theme {
    // MARK: Palette

    /// Light and dark values for each role, as 24-bit hex.
    public enum Palette {
        // Light: paper and ink.
        public static let lightCanvas: UInt32 = 0xFAF9F5
        public static let lightChrome: UInt32 = 0xF0EEE6
        public static let lightSurface: UInt32 = 0xFFFFFF
        public static let lightRaised: UInt32 = 0xF5F4ED
        public static let lightSunken: UInt32 = 0xF4F2EB
        public static let lightText: UInt32 = 0x1F1E1D
        public static let lightText2: UInt32 = 0x4A4945
        public static let lightText3: UInt32 = 0x85837B
        public static let lightLine: UInt32 = 0xE3E0D6
        public static let lightLineStrong: UInt32 = 0xCFCBBF
        public static let lightFill: UInt32 = 0x1F1E1D

        // Dark: warm charcoal.
        public static let darkCanvas: UInt32 = 0x262624
        public static let darkChrome: UInt32 = 0x1F1E1D
        public static let darkSurface: UInt32 = 0x30302E
        public static let darkRaised: UInt32 = 0x3A3937
        public static let darkSunken: UInt32 = 0x2B2A28
        public static let darkText: UInt32 = 0xECEAE3
        public static let darkText2: UInt32 = 0xB8B5AB
        public static let darkText3: UInt32 = 0x8A877E
        public static let darkLine: UInt32 = 0x3E3D3A
        public static let darkLineStrong: UInt32 = 0x4D4B47
        public static let darkFill: UInt32 = 0xF5F4EF

        /// OpenConvoy's cobalt: the accent in both. The deep one is for light
        /// backgrounds, where it keeps white text on it readable.
        public static let cobalt: UInt32 = 0x5B7CFA
        public static let cobaltDeep: UInt32 = 0x3D5FE0

        /// Claude's clay, kept only for Anthropic's lab badge.
        public static let clay: UInt32 = 0xD97757
        public static let clayDeep: UInt32 = 0xC6613F

        // Signal colours, muted so they sit with the greys.
        public static let amber: UInt32 = 0xD4A24C
        public static let amberDeep: UInt32 = 0xA87A1F
        public static let sage: UInt32 = 0x7FA88E
        public static let sageDeep: UInt32 = 0x4F7D62
        public static let rose: UInt32 = 0xE0707A
        public static let roseDeep: UInt32 = 0xC0434F
        public static let sky: UInt32 = 0x7EA6D8
        public static let skyDeep: UInt32 = 0x3F6FAE
        public static let lilac: UInt32 = 0xB09ADB
        public static let lilacDeep: UInt32 = 0x7A5FB5
        public static let stone: UInt32 = 0x8A877E
    }

    /// A colour that is `light` in a light appearance and `dark` in a dark one.
    public static func dynamic(light: UInt32, dark: UInt32, opacity: Double = 1) -> Color {
        // Both colours are made once here, not each time AppKit resolves
        // the colour, which it does on every draw.
        let darkColor = NSColor(hex: dark).withAlphaComponent(opacity)
        let lightColor = NSColor(hex: light).withAlphaComponent(opacity)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
        })
    }

    private typealias P = Palette

    // MARK: Surfaces
    public static let canvas = dynamic(light: P.lightCanvas, dark: P.darkCanvas)
    public static let canvasDeep = dynamic(light: P.lightChrome, dark: P.darkChrome)
    public static let chrome = dynamic(light: P.lightChrome, dark: P.darkChrome)
    public static let surface = dynamic(light: P.lightSurface, dark: P.darkSurface)
    public static let surfaceRaised = dynamic(light: P.lightRaised, dark: P.darkRaised)
    public static let surfaceSunken = dynamic(light: P.lightSunken, dark: P.darkSunken)

    public static let hairline = dynamic(light: P.lightLine, dark: P.darkLine)
    public static let hairlineStrong = dynamic(light: P.lightLineStrong, dark: P.darkLineStrong)
    /// The rim of a frosted surface where Liquid Glass is not available.
    public static let glassEdge = dynamic(light: 0x000000, dark: 0xFFFFFF, opacity: 0.1)

    /// Translucent fills for hover, selection and chips, so they work on any surface.
    public static let fillSubtle = dynamic(light: P.lightFill, dark: P.darkFill, opacity: 0.04)
    public static let fill = dynamic(light: P.lightFill, dark: P.darkFill, opacity: 0.07)
    public static let fillStrong = dynamic(light: P.lightFill, dark: P.darkFill, opacity: 0.12)

    // MARK: Text
    public static let textPrimary = dynamic(light: P.lightText, dark: P.darkText)
    public static let textSecondary = dynamic(light: P.lightText2, dark: P.darkText2)
    public static let textTertiary = dynamic(light: P.lightText3, dark: P.darkText3)

    // MARK: Accent and signals
    public static let accent = dynamic(light: P.cobaltDeep, dark: P.cobalt)
    /// Text and icons drawn on the accent.
    public static let onAccent = dynamic(light: 0xFFFFFF, dark: 0xFFFFFF)
    public static let busy = dynamic(light: P.amberDeep, dark: P.amber)
    public static let idle = dynamic(light: P.sageDeep, dark: P.sage)
    public static let ended = dynamic(light: P.lightLineStrong, dark: P.darkLineStrong)
    public static let dirty = dynamic(light: P.amberDeep, dark: P.amber)
    public static let clean = dynamic(light: P.sageDeep, dark: P.sage)
    /// Something went wrong.
    public static let danger = dynamic(light: P.roseDeep, dark: P.rose)
    /// A thread waiting on you.
    public static let needsYou = dynamic(light: P.roseDeep, dark: P.rose)
    public static let info = dynamic(light: P.skyDeep, dark: P.sky)

    /// One colour per lab, for model badges.
    public static let labAnthropic = dynamic(light: P.clayDeep, dark: P.clay)
    public static let labOpenAI = dynamic(light: P.sageDeep, dark: P.sage)
    public static let labGoogle = dynamic(light: P.skyDeep, dark: P.sky)
    public static let labOther = dynamic(light: P.lilacDeep, dark: P.lilac)
    public static let labLocal = dynamic(light: P.stone, dark: P.stone)

    // MARK: Brand
    public static let markTint = textPrimary
    public static let markAccent = accent

    // MARK: Metrics
    public enum Corner {
        public static let node: CGFloat = 10
        public static let panel: CGFloat = 8
    }

    public static let accentRail: CGFloat = 3

    // MARK: Type
    //
    // Every font in the app comes through these, so Settings ▸ Appearance ▸
    // Text size scales them all. Reading `TextSize.shared.factor` here is what
    // makes a view redraw when the size changes.

    /// The interface face at `size` points, scaled by the person's text size.
    public static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: scaled(size), weight: weight, design: .default)
    }

    /// The monospaced face at `size` points, scaled by the person's text size.
    public static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: scaled(size), weight: weight, design: .monospaced)
    }

    /// A length that should grow with the text, such as the height of a box
    /// sized to hold a line of it.
    public static func scaled(_ value: CGFloat) -> CGFloat {
        value * TextSize.shared.factor
    }
}

/// The person's choice of appearance, kept in user defaults.
public enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark

    public static let defaultsKey = "openconvoy.theme"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .system: return "Match System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// What `NSApp.appearance` is set to; nil follows the system.
    public var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    /// For SwiftUI's `.preferredColorScheme`; nil follows the system.
    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

extension Color {
    public init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

extension NSColor {
    public convenience init(hex: UInt32) {
        self.init(
            srgbRed: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
