import Foundation

/// The look of a pane in the broadcast, shared by the macOS and Linux apps, after iTerm2: wide diagonal bands ("/",
/// 45 degrees) of opaque deep red with equal gaps of the terminal's own background, about 2.75 text lines across,
/// over the whole pane, no outline. The bands are part of the terminal's background: drawn behind the text, never
/// over it, so glyph colours stay exactly the theme's.
///
/// The bands are one sheet behind the whole window: each pane draws the part its frame shows, so they run on across
/// the dividers. Lengths are points (macOS) or pixels (GTK); positions are window coordinates.
public struct BroadcastPattern: Equatable, Sendable {
    /// An opaque sRGB colour, 0...1 per channel.
    public struct RGB: Equatable, Sendable {
        public let red: Double, green: Double, blue: Double

        public init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        /// "#rrggbb" or "#rgb"; nil when it does not parse.
        public init?(hex: String) {
            guard let (r, g, b) = BroadcastPattern.rgb(hex: hex) else { return nil }
            self.init(red: r, green: g, blue: b)
        }

        public static let black = RGB(red: 0, green: 0, blue: 0)
        public static let white = RGB(red: 1, green: 1, blue: 1)

        /// WCAG relative luminance.
        public var luminance: Double { BroadcastPattern.luminance(red: red, green: green, blue: blue) }

        /// `fraction` of the way from this colour to `other`.
        public func mixed(_ fraction: Double, with other: RGB) -> RGB {
            RGB(red: red + (other.red - red) * fraction, green: green + (other.green - green) * fraction,
                blue: blue + (other.blue - blue) * fraction)
        }

        /// "#rrggbb".
        public var hex: String {
            func byte(_ c: Double) -> Int { Int((max(0, min(1, c)) * 255).rounded()) }
            return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
        }
    }

    /// A band's centre line in the pane's own coordinates (it runs past the pane: the caller clips to the pane).
    public struct Segment: Equatable, Sendable {
        public let x0: Double, y0: Double, x1: Double, y1: Double
    }

    /// Band width across the band, in text lines.
    public let bandLines: Double
    /// Narrowest band, whatever the font.
    public let minimumBand: Double
    /// Bands run bottom-left to top-right ("/") at this angle from the horizontal.
    public let angleDegrees: Double
    /// The band on a dark terminal background, and on a light one (opaque; the gaps are the background itself).
    public let dark: RGB, light: RGB
    /// The least contrast the theme's text keeps on a band (WCAG AA for normal text).
    public let minimumContrast: Double

    /// iTerm2's deep red #561414 on dark themes (white text on it: 13.9:1), a pale red #FFDCDC on light ones.
    public static let standard = BroadcastPattern(
        bandLines: 2.75, minimumBand: 8, angleDegrees: 45,
        dark: RGB(red: 0x56 / 255.0, green: 0x14 / 255.0, blue: 0x14 / 255.0),
        light: RGB(red: 1, green: 0xDC / 255.0, blue: 0xDC / 255.0),
        minimumContrast: 4.5)

    public init(bandLines: Double, minimumBand: Double, angleDegrees: Double, dark: RGB, light: RGB,
                minimumContrast: Double = 4.5) {
        self.bandLines = bandLines
        self.minimumBand = minimumBand
        self.angleDegrees = angleDegrees
        self.dark = dark
        self.light = light
        self.minimumContrast = minimumContrast
    }

    /// The band colour for a theme: the deep red (dark background) or the pale red (light), moved towards black or
    /// white, whichever is further from the text, until the theme's foreground keeps `minimumContrast` on it (or at
    /// least the contrast it has on its own background, for themes that are under that themselves).
    public func band(background: RGB, foreground: RGB) -> RGB {
        let base = background.luminance < 0.4 ? dark : light
        let target = min(minimumContrast, Self.contrast(foreground, background))
        let toward: RGB = foreground.luminance > base.luminance ? .black : .white
        var band = base
        var step = 0.0
        while Self.contrast(foreground, band) < target, step < 1 {
            step = min(1, step + 0.05)
            band = base.mixed(step, with: toward)
        }
        return band
    }

    /// `band(background:foreground:)` for "#rrggbb" theme colours (an unparseable background: black; foreground:
    /// white).
    public func band(backgroundHex: String, foregroundHex: String) -> RGB {
        band(background: RGB(hex: backgroundHex) ?? .black, foreground: RGB(hex: foregroundHex) ?? .white)
    }

    /// WCAG contrast ratio of two colours (1...21).
    public static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let la = a.luminance, lb = b.luminance
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// Width of one band for a terminal font whose line is `lineHeight` tall.
    public func stripeWidth(lineHeight: Double) -> Double { max(minimumBand, bandLines * lineHeight) }

    /// Band plus gap (the gap is as wide as the band).
    public func period(lineHeight: Double) -> Double { 2 * stripeWidth(lineHeight: lineHeight) }

    /// The bands' centre lines over a pane whose frame starts at `origin` (window coordinates) and is `width` by
    /// `height`, in the pane's own coordinates. `yUp`: y grows upwards (AppKit); else downwards (GTK). Stroke each
    /// with `stripeWidth(lineHeight:)` and clip to the pane.
    public func stripes(origin: (x: Double, y: Double), width: Double, height: Double, lineHeight: Double,
                        yUp: Bool) -> [Segment] {
        guard width > 0, height > 0 else { return [] }
        let angle = angleDegrees * .pi / 180, s = sin(angle), c = cos(angle)
        let band = stripeWidth(lineHeight: lineHeight), period = 2 * band
        // u: position across the bands, window coordinates. Lines of constant u run "/" in either y direction.
        func u(_ x: Double, _ y: Double) -> Double { yUp ? x * s - y * c : x * s + y * c }
        let corners = [(0.0, 0.0), (width, 0), (0, height), (width, height)].map { u($0.0 + origin.x, $0.1 + origin.y) }
        let low = corners.min()!, high = corners.max()!
        let reach = band // run the lines past the edges so the stroke covers the corners
        let y0 = -reach, y1 = height + reach
        var out: [Segment] = []
        var k = ((low - band / 2) / period).rounded(.down) - 1
        while k * period + band / 2 <= high + period {
            let line = k * period + band / 2 - u(origin.x, origin.y) // the centre line in pane coordinates
            func x(_ y: Double) -> Double { yUp ? (line + y * c) / s : (line - y * c) / s }
            out.append(Segment(x0: x(y0), y0: y0, x1: x(y1), y1: y1))
            k += 1
        }
        return out
    }

    /// Whether a "#rrggbb" (or "#rgb") background is dark: WCAG relative luminance under 0.4. Unparseable: dark
    /// (the black default theme).
    public static func isDark(hex: String) -> Bool {
        guard let (r, g, b) = rgb(hex: hex) else { return true }
        return luminance(red: r, green: g, blue: b) < 0.4
    }

    /// WCAG relative luminance of a 0...1 sRGB colour.
    public static func luminance(red: Double, green: Double, blue: Double) -> Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(red) + 0.7152 * lin(green) + 0.0722 * lin(blue)
    }

    static func rgb(hex: String) -> (Double, Double, Double)? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (Double(v >> 16 & 0xff) / 255, Double(v >> 8 & 0xff) / 255, Double(v & 0xff) / 255)
    }
}
