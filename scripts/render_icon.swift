import AppKit

@main @MainActor
struct RenderIcon {
    static func main() throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        drawTile()
        NSGraphicsContext.restoreGraphicsState()
        try bitmap.representation(using: .png, properties: [:])!.write(to: output, options: .atomic)
    }

    static func tile(inset: CGFloat) -> NSBezierPath {
        let side = 824 - inset * 2
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 512, y: 512 - side / 2))
        for quadrant in 0..<4 {
            func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                var a = x - 0.5, b = y - 0.5
                for _ in 0..<quadrant { (a, b) = (-b, a) }
                return NSPoint(x: 512 + a * side, y: 512 + b * side)
            }
            path.line(to: point(0.66, 0))
            path.curve(to: point(1, 0.34), controlPoint1: point(0.918, 0), controlPoint2: point(1, 0.082))
            path.line(to: point(1, 0.5))
        }
        path.close()
        return path
    }

    static func gray(_ value: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(white: value, alpha: alpha)
    }

    static func shadow(_ path: NSBezierPath, blur: CGFloat, offset: CGFloat, alpha: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        let shade = NSShadow()
        shade.shadowColor = NSColor.black.withAlphaComponent(alpha)
        shade.shadowBlurRadius = blur
        shade.shadowOffset = NSSize(width: 0, height: offset)
        shade.set()
        NSColor.black.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    static func drawTile() {
        let base = tile(inset: 0)
        shadow(base, blur: 20, offset: -12, alpha: 0.29)
        NSGradient(colors: [gray(0.07), gray(0.34), gray(0.07), gray(0.74)])!
            .draw(in: base, angle: 75)
        let face = tile(inset: 5)
        NSGradient(colors: [gray(0.09), gray(0.015), gray(0.06), gray(0.16)])!
            .draw(in: face, angle: 78)
        NSGraphicsContext.saveGraphicsState()
        face.addClip()
        func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ alpha: CGFloat) {
            let p = NSPoint(x: x, y: y)
            NSGradient(starting: gray(1, alpha), ending: gray(1, 0))!
                .draw(fromCenter: p, radius: 0, toCenter: p, radius: r, options: [])
        }
        glow(190, 956, 480, 0.27)
        glow(820, 42, 355, 0.16)
        glow(330, 942, 215, 0.11)
        glow(521, 455, 330, 0.055)
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        face.addClip()
        let rim = tile(inset: 7)
        rim.lineWidth = 7
        NSColor.white.withAlphaComponent(0.08).setStroke()
        rim.stroke()
        NSGraphicsContext.restoreGraphicsState()

        let mark = DictateBrand.symbol()
        mark.transform(using: AffineTransform(scale: 10))
        mark.transform(using: AffineTransform(translationByX: 184, byY: 192))
        shadow(mark, blur: 22, offset: -12, alpha: 0.85)
        NSGradient(colors: [gray(0.70), gray(0.86), gray(0.96), .white])!
            .draw(in: mark, angle: 75)
        NSGraphicsContext.saveGraphicsState()
        mark.addClip()
        gray(1, 0.48).setStroke()
        mark.lineWidth = 5
        mark.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
}
