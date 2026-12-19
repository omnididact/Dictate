import SwiftUI

struct PillPulseExhaleView: View {
    let pillSize: CGSize
    @State private var startedAt: TimeInterval = Date.timeIntervalSinceReferenceDate
    @State private var motes: [Mote]
    @State private var finished = false
    @State private var staticOpacity = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let duration: Double = 0.46

    private struct Mote {
        let x0: Double
        let y0: Double
        let vx: Double
        let vy: Double
        let lift: Double
        let swirlPhase: Double
        let delay: Double
        let lifeMul: Double
        let radius: Double
        let peakAlpha: Double
        let color: Color
    }

    init(pillSize: CGSize) {
        self.pillSize = pillSize
        self._motes = State(initialValue: Self.generateMotes(pillSize: pillSize))
    }

    private static func generateMotes(pillSize: CGSize) -> [Mote] {
        let palette: [Color] = [
            Color(red: 0.96, green: 0.98, blue: 1.00),
            Color(red: 0.56, green: 0.89, blue: 1.00),
            Color(red: 0.64, green: 0.77, blue: 1.00),
            Color(red: 0.74, green: 0.67, blue: 1.00),
            Color(red: 0.88, green: 0.68, blue: 0.96),
            Color(red: 0.96, green: 0.73, blue: 0.88)
        ]

        var state: UInt64 = 0x5EED_CAFE_1234_9876
        func nextUnit() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double((state >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF)
        }

        let pw = Double(pillSize.width)
        let ph = Double(pillSize.height)
        let r = ph * 0.5
        let straight = max(0.0, pw - ph)
        let perim = 2.0 * straight + 2.0 * .pi * r
        let count = 210

        var result: [Mote] = []
        result.reserveCapacity(count)

        for _ in 0..<count {
            let onRim = nextUnit() < 0.44
            var x = 0.0
            var y = 0.0
            if onRim {
                let d = nextUnit() * perim
                if d < straight {
                    x = -straight * 0.5 + d
                    y = -r
                } else if d < straight + .pi * r {
                    let a = -.pi * 0.5 + (d - straight) / r
                    x = straight * 0.5 + cos(a) * r
                    y = sin(a) * r
                } else if d < 2.0 * straight + .pi * r {
                    x = straight * 0.5 - (d - straight - .pi * r)
                    y = r
                } else {
                    let a = .pi * 0.5 + (d - 2.0 * straight - .pi * r) / r
                    x = -straight * 0.5 + cos(a) * r
                    y = sin(a) * r
                }
            } else {
                var placed = false
                for _ in 0..<6 {
                    let tx = (nextUnit() - 0.5) * pw
                    let ty = (nextUnit() - 0.5) * ph
                    let clampedX = max(-straight * 0.5, min(straight * 0.5, tx))
                    let dx = tx - clampedX
                    if dx * dx + ty * ty <= r * r {
                        x = tx
                        y = ty
                        placed = true
                        break
                    }
                }
                if !placed {
                    x = (nextUnit() - 0.5) * straight
                    y = (nextUnit() - 0.5) * ph * 0.65
                }
            }

            let u = (x + pw * 0.5) / max(1.0, pw)
            let angle = atan2(y, x * 0.45) + (nextUnit() - 0.5) * 0.85
            let sizeRoll = pow(nextUnit(), 2.4)
            let radius = 0.36 + sizeRoll * 0.94
            let speed = (10.0 + nextUnit() * 16.0) * (1.15 - sizeRoll * 0.35)
            let colorIndex = min(palette.count - 1, max(0, Int(((u * 0.78 + nextUnit() * 0.30).truncatingRemainder(dividingBy: 1.0)) * Double(palette.count))))

            result.append(Mote(
                x0: x,
                y0: y,
                vx: cos(angle) * speed,
                vy: sin(angle) * speed * 0.66,
                lift: (5.0 + nextUnit() * 12.0) * (1.1 - sizeRoll * 0.25),
                swirlPhase: nextUnit() * .pi * 2.0,
                delay: nextUnit() * 0.055,
                lifeMul: 0.65 + nextUnit() * 0.35,
                radius: radius,
                peakAlpha: 0.36 + sizeRoll * 0.32,
                color: palette[colorIndex]
            ))
        }
        return result
    }

    var body: some View {
        let totalW = pillSize.width + PillLayout.glowMargin * 2
        let totalH = pillSize.height + PillLayout.glowMargin * 2

        Group {
            if reduceMotion {
                // A plain check that fades out; no particles.
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(DictateTheme.success)
                    .opacity(staticOpacity)
            } else {
                TimelineView(.animation(paused: finished)) { timeline in
                    let elapsed = max(0.0, timeline.date.timeIntervalSinceReferenceDate - startedAt)
                    let p = min(1.0, elapsed / Self.duration)

                    Canvas { context, size in
                        let cx = size.width * 0.5
                        let cy = size.height * 0.5
                        drawEvaporation(context: &context, cx: cx, cy: cy, p: p)
                    }
                }
            }
        }
        .frame(width: totalW, height: totalH)
        .onAppear {
            startedAt = Date.timeIntervalSinceReferenceDate
            if reduceMotion {
                withAnimation(.easeOut(duration: 0.35).delay(0.25)) { staticOpacity = 0 }
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(Self.duration + 0.05))
            finished = true
        }
        .accessibilityHidden(true)
    }

    private func drawEvaporation(context: inout GraphicsContext, cx: CGFloat, cy: CGFloat, p: Double) {
        guard p < 1.0 else { return }

        if p < 0.17 {
            let rimT = p / 0.17
            let easeOut = 1.0 - pow(1.0 - rimT, 2.0)
            let alpha = pow(1.0 - rimT, 2.2) * 0.42
            let scale = 1.0 - 0.03 * sin(rimT * .pi) + 0.015 * easeOut
            let w = pillSize.width * scale
            let h = pillSize.height * scale
            let rect = CGRect(x: cx - w * 0.5, y: cy - h * 0.5, width: w, height: h)
            let pillPath = Path(roundedRect: rect, cornerRadius: h * 0.5, style: .continuous)

            let siriRim = Gradient(stops: [
                .init(color: Color(red: 0.56, green: 0.89, blue: 1.0).opacity(alpha), location: 0.0),
                .init(color: Color(red: 0.78, green: 0.72, blue: 1.0).opacity(alpha * 1.15), location: 0.5),
                .init(color: Color(red: 0.96, green: 0.73, blue: 0.88).opacity(alpha), location: 1.0)
            ])
            context.drawLayer { layer in
                layer.blendMode = .screen
                layer.addFilter(.blur(radius: CGFloat(1.2 + rimT * 4.5)))
                layer.stroke(
                    pillPath,
                    with: .linearGradient(siriRim, startPoint: CGPoint(x: rect.minX, y: cy), endPoint: CGPoint(x: rect.maxX, y: cy)),
                    lineWidth: 1.1
                )
            }
        }

        context.drawLayer { layer in
            layer.blendMode = .screen
            for m in motes {
                let localP = (p - m.delay) / (0.92 * m.lifeMul)
                guard localP > 0.0 && localP < 1.0 else { continue }

                let brake = 1.0 - pow(1.0 - localP, 3.0)
                let fi = min(1.0, localP / 0.10)
                let fadeIn = fi * fi * (3.0 - 2.0 * fi)
                let fadeOut = pow(1.0 - localP, 2.0)
                let alpha = fadeIn * fadeOut * m.peakAlpha
                guard alpha > 0.008 else { continue }

                let swirl = sin(localP * 3.2 + m.swirlPhase) * 1.8 * localP
                let x = cx + CGFloat(m.x0 + m.vx * brake + swirl)
                let y = cy + CGFloat(m.y0 + m.vy * brake - m.lift * brake)
                let r = CGFloat(m.radius * (0.55 + 0.45 * (1.0 - localP)))
                let haloR = r * 2.25

                let haloRect = CGRect(x: x - haloR, y: y - haloR, width: haloR * 2, height: haloR * 2)
                let haloGrad = Gradient(stops: [
                    .init(color: .white.opacity(min(0.90, alpha * 0.95)), location: 0.0),
                    .init(color: m.color.opacity(min(0.82, alpha * 0.78)), location: 0.34),
                    .init(color: m.color.opacity(alpha * 0.16), location: 0.72),
                    .init(color: .clear, location: 1.0)
                ])
                layer.fill(
                    Path(ellipseIn: haloRect),
                    with: .radialGradient(haloGrad, center: CGPoint(x: x, y: y), startRadius: 0, endRadius: haloR)
                )
            }
        }
    }
}
