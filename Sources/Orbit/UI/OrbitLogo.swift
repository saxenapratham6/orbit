import SwiftUI
import AppKit

/// Orbit's logo, drawn in code so the app icon, menu-bar icon, widget and browser extension
/// all come from one shape: a planet with a tilted ring and a small satellite.
enum OrbitBrand {
    static let stops: [(CGFloat, CGFloat, CGFloat)] = [
        (1.00, 0.66, 0.30),   // amber
        (0.96, 0.42, 0.55),   // rose
        (0.56, 0.42, 1.00),   // violet
        (0.27, 0.56, 1.00),   // blue
    ]

    static var colors: [Color] { stops.map { Color(red: $0.0, green: $0.1, blue: $0.2) } }

    static func gradient() -> CGGradient {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let comps: [CGFloat] = stops.flatMap { [$0.0, $0.1, $0.2, 1] }
        return CGGradient(colorSpace: cs, colorComponents: comps, locations: [0, 0.36, 0.7, 1], count: stops.count)!
    }

    static let ink = CGColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1)
    static let lime = CGColor(srgbRed: 0.70, green: 0.95, blue: 0.45, alpha: 1)

    /// Fills `rect` (clip first for a shape) with the near-black tile and a soft lift at the top-left.
    static func drawBackground(_ ctx: CGContext, in rect: CGRect, yDown: Bool) {
        ctx.setFillColor(ink)
        ctx.fill(rect)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let glowStops: [CGFloat] = [1, 1, 1, 0.16, 1, 1, 1, 0]
        let glow = CGGradient(colorSpace: cs, colorComponents: glowStops, locations: [0, 1], count: 2)!
        let c = CGPoint(x: rect.minX + rect.width * 0.25, y: yDown ? rect.minY + rect.height * 0.15 : rect.maxY - rect.height * 0.15)
        ctx.drawRadialGradient(glow, startCenter: c, startRadius: 0, endCenter: c, endRadius: rect.width * 0.75, options: [])
    }

    /// The planet-and-ring mark, centred in `rect`. `yDown` is true for SwiftUI canvases.
    static func drawGlyph(_ ctx: CGContext, in rect: CGRect, color: CGColor, accent: CGColor? = nil, yDown: Bool) {
        let ring = accent ?? color
        let s = min(rect.width, rect.height)
        ctx.saveGState()
        ctx.translateBy(x: rect.midX, y: rect.midY)
        if yDown { ctx.scaleBy(x: 1, y: -1) }
        ctx.rotate(by: 0.44)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineCap(.round)

        let rx = 0.42 * s, ry = 0.092 * s, planet = 0.205 * s, line = 0.052 * s
        func arc(_ from: CGFloat, _ to: CGFloat) -> CGPath {
            let p = CGMutablePath()
            let steps = 48
            for i in 0...steps {
                let t = from + (to - from) * CGFloat(i) / CGFloat(steps)
                let pt = CGPoint(x: rx * cos(t), y: ry * sin(t))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            return p
        }
        // Far side of the ring, then the planet in front of it.
        ctx.setLineWidth(line)
        ctx.setStrokeColor(ring)
        ctx.addPath(arc(0.12, .pi - 0.12)); ctx.strokePath()
        ctx.fillEllipse(in: CGRect(x: -planet, y: -planet, width: planet * 2, height: planet * 2))
        // Near side: cut a gap through the planet so the ring reads as passing in front.
        ctx.setBlendMode(.destinationOut)
        ctx.setLineCap(.butt)
        ctx.setLineWidth(line + 0.05 * s)
        ctx.addPath(arc(.pi + 0.35, 2 * .pi - 0.35)); ctx.strokePath()
        ctx.setBlendMode(.normal)
        ctx.setLineCap(.round)
        ctx.setLineWidth(line)
        ctx.addPath(arc(.pi - 0.12, 2 * .pi + 0.12)); ctx.strokePath()
        // A small moon up and to the right.
        ctx.setFillColor(ring)
        let moon = CGPoint(x: 0.17 * s, y: 0.31 * s)
        let r = 0.05 * s
        ctx.fillEllipse(in: CGRect(x: moon.x - r, y: moon.y - r, width: r * 2, height: r * 2))

        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// Monochrome mark for the menu bar (macOS tints template images for light and dark bars).
    static func menuBarImage() -> NSImage {
        let img = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            drawGlyph(ctx, in: rect.insetBy(dx: 0, dy: -1), color: .black, yDown: false)
            return true
        }
        img.isTemplate = true
        return img
    }

    enum IconStyle { case macApp, fullBleed }

    /// Renders the full-colour icon. `macApp` follows the macOS icon grid (margin + shadow).
    static func renderIcon(pixels: Int, style: IconStyle) -> CGImage {
        let n = CGFloat(pixels)
        let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let body = style == .macApp ? CGRect(x: n * 0.0977, y: n * 0.0977, width: n * 0.8046, height: n * 0.8046)
                                    : CGRect(x: 0, y: 0, width: n, height: n)
        let shape = CGPath(roundedRect: body, cornerWidth: body.width * 0.2237, cornerHeight: body.width * 0.2237, transform: nil)
        if style == .macApp {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -n * 0.012), blur: n * 0.03, color: CGColor(gray: 0, alpha: 0.35))
            ctx.addPath(shape); ctx.setFillColor(CGColor(gray: 0.2, alpha: 1)); ctx.fillPath()
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.addPath(shape); ctx.clip()
        drawBackground(ctx, in: body, yDown: false)
        ctx.setShadow(offset: CGSize(width: 0, height: -body.width * 0.012), blur: body.width * 0.03, color: CGColor(gray: 0, alpha: 0.22))
        drawGlyph(ctx, in: body.insetBy(dx: body.width * 0.06, dy: body.width * 0.06), color: CGColor(gray: 1, alpha: 1), accent: lime, yDown: false)
        ctx.restoreGState()
        return ctx.makeImage()!
    }
}

/// The colour logo: gradient tile (circle or rounded square) with the white mark.
struct OrbitLogo: View {
    var size: CGFloat
    var circular = false

    var body: some View {
        Canvas { context, canvasSize in
            let rect = CGRect(origin: .zero, size: canvasSize)
            context.withCGContext { ctx in
                let path = circular ? CGPath(ellipseIn: rect, transform: nil)
                    : CGPath(roundedRect: rect, cornerWidth: rect.width * 0.2237, cornerHeight: rect.width * 0.2237, transform: nil)
                ctx.addPath(path); ctx.clip()
                OrbitBrand.drawBackground(ctx, in: rect, yDown: true)
                let inset = rect.width * (circular ? 0.1 : 0.06)
                OrbitBrand.drawGlyph(ctx, in: rect.insetBy(dx: inset, dy: inset), color: CGColor(gray: 1, alpha: 1), accent: OrbitBrand.lime, yDown: true)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Just the mark, in one colour, for small buttons.
struct OrbitGlyph: View {
    var size: CGFloat
    var color: Color = .white

    var body: some View {
        Canvas { context, canvasSize in
            context.withCGContext { ctx in
                OrbitBrand.drawGlyph(ctx, in: CGRect(origin: .zero, size: canvasSize), color: NSColor(color).cgColor, yDown: true)
            }
        }
        .frame(width: size, height: size)
    }
}
