import Foundation
import Testing
@testable import RSSHDesktopCore
import RSSHKit

@Suite struct BroadcastPatternTests {
    let p = BroadcastPattern.standard

    /// iTerm2's look: wide "/" bands at 45 degrees, about 2.75 text lines across, equal gaps, no outline.
    @Test func wideBandsThatFollowTheFont() {
        #expect(p.angleDegrees == 45)
        #expect(abs(p.stripeWidth(lineHeight: 16) - 44) < 0.001)
        #expect(abs(p.period(lineHeight: 16) - 88) < 0.001) // band and gap the same width
        #expect(p.stripeWidth(lineHeight: 20) > p.stripeWidth(lineHeight: 16))
        #expect(p.stripeWidth(lineHeight: 0) >= 8) // a lineless pane still gets visible bands
    }

    /// iTerm2's colours: an opaque deep red band on dark themes (#561414, the gaps stay the theme's black), a pale
    /// red on light ones; white text stays far above WCAG AA on the dark band.
    @Test func deepRedOnDarkPaleRedOnLight() {
        let black = BroadcastPattern.RGB.black, white = BroadcastPattern.RGB.white
        #expect(p.band(background: black, foreground: white).hex == "#561414")
        #expect(p.band(backgroundHex: "#000000", foregroundHex: "#D8DEE6").hex == "#561414")
        #expect(BroadcastPattern.contrast(white, p.dark) > 13)
        let pale = p.band(background: white, foreground: black)
        #expect(pale.hex == "#FFDCDC")
        #expect(pale.luminance > 0.6)
        #expect(BroadcastPattern.contrast(black, pale) > 15)
        // Unparseable theme colours: the black default.
        #expect(p.band(backgroundHex: "nonsense", foregroundHex: "nonsense").hex == "#561414")
    }

    /// Every bundled theme: its text keeps at least 4.5:1 on the band (or, for a theme under that on its own
    /// background, no less than it has there); on dark themes white text keeps 4.5:1 too.
    @Test func everyBundledThemeKeepsItsTextReadableOnTheBand() {
        #expect(TerminalColorSchemes.all.count > 50)
        for scheme in TerminalColorSchemes.all {
            guard let bg = BroadcastPattern.RGB(hex: scheme.background),
                  let fg = BroadcastPattern.RGB(hex: scheme.foreground) else {
                Issue.record("\(scheme.id): colours do not parse")
                continue
            }
            let band = p.band(background: bg, foreground: fg)
            let need = min(4.5, BroadcastPattern.contrast(fg, bg))
            #expect(BroadcastPattern.contrast(fg, band) >= need - 0.001,
                    "\(scheme.id): \(scheme.foreground) on band \(band.hex)")
            if bg.luminance < 0.4 {
                #expect(BroadcastPattern.contrast(.white, band) >= 4.5, "\(scheme.id): white on \(band.hex)")
                #expect(band.red > band.green && band.red > band.blue, "\(scheme.id): \(band.hex) is not red")
            }
        }
    }

    /// A text colour that would fall under 4.5:1 on the deep red pushes the band darker, not lighter.
    @Test func bandMovesAwayFromDimText() {
        let dim = BroadcastPattern.RGB(hex: "#808080")!
        let band = p.band(background: .black, foreground: dim)
        #expect(BroadcastPattern.contrast(dim, p.dark) < 4.5)
        #expect(BroadcastPattern.contrast(dim, band) >= 4.5)
        #expect(band.luminance < p.dark.luminance)
    }

    @Test func contrastRatios() {
        #expect(abs(BroadcastPattern.contrast(.white, .black) - 21) < 0.001)
        #expect(abs(BroadcastPattern.contrast(.black, .black) - 1) < 0.001)
        #expect(BroadcastPattern.RGB(hex: "#fff")?.hex == "#FFFFFF")
    }

    /// The centre line of each band, window coordinates: across-the-stripes position u, modulo the period, is half
    /// a band. Both panes of a split agree, so the bands run on across the divider.
    func phases(_ segments: [BroadcastPattern.Segment], origin: (Double, Double), yUp: Bool, period: Double) -> [Double] {
        let s = sin(p.angleDegrees * .pi / 180), c = cos(p.angleDegrees * .pi / 180)
        return segments.flatMap { seg in [seg.x0, seg.x1].indices.map { i -> Double in
            let x = (i == 0 ? seg.x0 : seg.x1) + origin.0, y = (i == 0 ? seg.y0 : seg.y1) + origin.1
            let u = yUp ? x * s - y * c : x * s + y * c
            return (u.truncatingRemainder(dividingBy: period) + period).truncatingRemainder(dividingBy: period)
        } }
    }

    @Test(arguments: [true, false]) func bandsLineUpAcrossDividers(yUp: Bool) {
        let line = 17.0, width = p.stripeWidth(lineHeight: line), period = p.period(lineHeight: line)
        // 2x2: left/right at x 0 and 401, top/bottom at y 0 and 301 (1-point dividers).
        for origin in [(0.0, 0.0), (401.0, 0.0), (0.0, 301.0), (401.0, 301.0)] {
            let segs = p.stripes(origin: origin, width: 400, height: 300, lineHeight: line, yUp: yUp)
            #expect(!segs.isEmpty)
            for phase in phases(segs, origin: origin, yUp: yUp, period: period) {
                #expect(abs(phase - width / 2) < 0.001 || abs(phase - width / 2 - period) < 0.001)
            }
        }
    }

    /// The bands cover the whole pane: every point lies within half a period of a centre line.
    @Test(arguments: [true, false]) func bandsCoverThePane(yUp: Bool) {
        let line = 15.0, period = p.period(lineHeight: line)
        let origin = (123.0, 45.0), w = 900.0, h = 120.0 // wide and short: the old drawing missed corners
        let segs = p.stripes(origin: origin, width: w, height: h, lineHeight: line, yUp: yUp)
        let s = sin(p.angleDegrees * .pi / 180), c = cos(p.angleDegrees * .pi / 180)
        func u(_ x: Double, _ y: Double) -> Double { yUp ? x * s - y * c : x * s + y * c }
        let lines = segs.map { u($0.x0, $0.y0) }
        for (x, y) in [(0.0, 0.0), (w, 0), (0, h), (w, h), (w / 2, h / 2)] {
            #expect(lines.contains { abs(u(x, y) - $0) <= period / 2 + 0.001 })
        }
        // Each segment runs past the top and bottom edges, so the clip trims it, never the end of a line.
        for seg in segs {
            #expect(min(seg.y0, seg.y1) < 0 && max(seg.y0, seg.y1) > h)
        }
    }

    @Test func darkBackgroundsByLuminance() {
        #expect(BroadcastPattern.isDark(hex: "#000000"))
        #expect(BroadcastPattern.isDark(hex: "#1e1f22"))
        #expect(BroadcastPattern.isDark(hex: "#2e3440"))
        #expect(!BroadcastPattern.isDark(hex: "#fbfbfb"))
        #expect(!BroadcastPattern.isDark(hex: "#fdf6e3"))
        #expect(!BroadcastPattern.isDark(hex: "#fff"))
        #expect(BroadcastPattern.isDark(hex: "nonsense"))
    }
}
