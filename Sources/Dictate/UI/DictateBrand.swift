import AppKit
import SwiftUI

@MainActor
enum DictateBrand {
    static func symbol() -> NSBezierPath {
        let mark = NSBezierPath()
        for (x, height) in [(4.0, 16.0), (15.0, 40.0), (26.0, 26.0)] {
            let frame = CGRect(x: x, y: 32 - height / 2, width: 7, height: height)
            mark.appendRoundedRect(frame, xRadius: 3.5, yRadius: 3.5)
        }
        mark.move(to: NSPoint(x: 30, y: 6))
        mark.line(to: NSPoint(x: 34, y: 6))
        mark.appendArc(withCenter: NSPoint(x: 34, y: 32), radius: 26, startAngle: -90, endAngle: 90)
        mark.line(to: NSPoint(x: 30, y: 58))
        mark.appendArc(withCenter: NSPoint(x: 30, y: 54), radius: 4, startAngle: 90, endAngle: 270)
        mark.line(to: NSPoint(x: 34, y: 50))
        mark.appendArc(withCenter: NSPoint(x: 34, y: 32), radius: 18, startAngle: 90, endAngle: -90, clockwise: true)
        mark.line(to: NSPoint(x: 30, y: 14))
        mark.appendArc(withCenter: NSPoint(x: 30, y: 10), radius: 4, startAngle: 90, endAngle: 270)
        mark.close()
        return mark
    }

    static let mark: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let path = symbol()
            path.transform(using: AffineTransform(scale: 18.0 / 64))
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Dictate"
        return image
    }()

    /// The menu-bar mark with a dot in the top-right corner, shown when an update is waiting.
    static let markWithBadge: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let path = symbol()
            path.transform(using: AffineTransform(scale: 18.0 / 64))
            NSColor.black.setFill()
            path.fill()
            let dot = NSRect(x: rect.maxX - 6, y: rect.maxY - 6, width: 6, height: 6)
            // Clear a ring around the dot so it reads as separate from the mark.
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Dictate, update available"
        return image
    }()
}

struct DictateBrandIcon: View {
    var size: CGFloat = 28

    var body: some View {
        let radius = size * 0.25
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.15), Color(white: 0.05)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.30), .white.opacity(0.10)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
            Image(nsImage: DictateBrand.mark)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size * 0.56, height: size * 0.56)
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.36), radius: 5, y: 2)
    }
}
