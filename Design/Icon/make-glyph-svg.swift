// Generates the app icon's foreground layer: a capital "C" from Great Vibes
// (SIL OFL 1.1, see Design/Fonts/GreatVibes/OFL.txt) as an SVG outline on a
// 1024x1024 canvas, centred on its ink bounds.
//
// Usage: swift Design/Icon/make-glyph-svg.swift <font.ttf> <out.svg> [fillHex] [scale] [weight]
//          [glow.svg] [glowOpacity] [glowBlur] [glowHex]
//
// weight: extra stroke width in canvas points (1024-pt canvas) unioned with the
// outline to embolden it evenly, like a synthetic bold. 0 = the font's own weight.
import CoreGraphics
import CoreText
import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: make-glyph-svg.swift <font.ttf> <out.svg> [fillHex] [scale] [weight] [glow.svg] [glowOpacity] "
        + "[glowBlur] [glowHex]")
    exit(1)
}

let fill = args.count > 3 ? args[3] : "#FFB333"
let target = args.count > 4 ? Double(args[4])! : 0.62 // glyph's longer side vs canvas
let weight = args.count > 5 ? Double(args[5])! : 14 // extra stroke, canvas points
// Optional glow layer: the same outline, Gaussian-blurred (SVG filter, still vector), placed behind the C.
let glowOut = args.count > 6 ? args[6] : nil
let glowOpacity = args.count > 7 ? Double(args[7])! : 0.45
let glowBlur = args.count > 8 ? Double(args[8])! : 22 // stdDeviation, canvas points
let glowFill = args.count > 9 ? args[9] : fill // the glow's colour (default: the C's)
let canvas = 1024.0

guard let descs =
    CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: args[1]) as CFURL) as? [CTFontDescriptor],
    let desc = descs.first else { fatalError("can't load font") }
let font = CTFontCreateWithFontDescriptor(desc, 1000, nil)
var chars: [UniChar] = Array("C".utf16)
var glyph = CGGlyph()
guard CTFontGetGlyphsForCharacters(font, &chars, &glyph, 1),
      let path = CTFontCreatePathForGlyph(font, glyph, nil) else { fatalError("no glyph") }

let ink = path.boundingBoxOfPath
let scale = canvas * target / max(ink.width, ink.height)
/// Font space is y-up; SVG is y-down. Flip and centre.
var transform = CGAffineTransform(translationX: canvas / 2, y: canvas / 2)
    .scaledBy(x: scale, y: -scale)
    .translatedBy(x: -ink.midX, y: -ink.midY)
guard var placed = path.copy(using: &transform) else { fatalError() }
if weight > 0 {
    // Grow the outline by weight/2 on every side, with round joins so curves stay smooth.
    let halo = placed.copy(strokingWithWidth: weight, lineCap: .round, lineJoin: .round, miterLimit: 10)
    placed = placed.union(halo, using: .winding)
}

var d = ""
func f(_ v: CGFloat) -> String {
    String(format: "%.2f", v)
}

placed.applyWithBlock { el in
    let p = el.pointee.points
    switch el.pointee.type {
    case .moveToPoint: d += "M\(f(p[0].x)) \(f(p[0].y))"
    case .addLineToPoint: d += "L\(f(p[0].x)) \(f(p[0].y))"
    case .addQuadCurveToPoint: d += "Q\(f(p[0].x)) \(f(p[0].y)) \(f(p[1].x)) \(f(p[1].y))"
    case .addCurveToPoint: d += "C\(f(p[0].x)) \(f(p[0].y)) \(f(p[1].x)) \(f(p[1].y)) \(f(p[2].x)) \(f(p[2].y))"
    case .closeSubpath: d += "Z"
    @unknown default: break
    }
}

let svg = """
<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <!-- Capital C from Great Vibes (SIL Open Font License 1.1), converted to outlines and emboldened (weight \(weight)). -->
  <path fill="\(fill)" fill-rule="nonzero" d="\(d)"/>
</svg>

"""
try! svg.write(toFile: args[2], atomically: true, encoding: .utf8)
print("wrote \(args[2]) (\(d.count) path chars)")

if let glowOut {
    let glow = """
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
      <!-- Glow behind the C: same outline, Gaussian-blurred. -->
      <defs>
        <filter id="glow" x="-20%" y="-20%" width="140%" height="140%">
          <feGaussianBlur stdDeviation="\(glowBlur)"/>
        </filter>
      </defs>
      <path fill="\(glowFill)" fill-opacity="\(glowOpacity)" filter="url(#glow)" d="\(d)"/>
    </svg>

    """
    try! glow.write(toFile: glowOut, atomically: true, encoding: .utf8)
    print("wrote \(glowOut) (opacity \(glowOpacity), blur \(glowBlur))")
}
