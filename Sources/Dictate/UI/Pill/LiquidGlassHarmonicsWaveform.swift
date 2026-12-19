import SwiftUI

@MainActor
private final class WaveformFluidState {
    private var lastTime: TimeInterval?
    private(set) var elapsed: Double = 1.85
    private(set) var flowPhase: Double = 4.2
    private(set) var amp: Double = 0
    private(set) var low: Double = 0
    private(set) var mid: Double = 0
    private(set) var high: Double = 0
    private(set) var pitch: Double = 0.52

    func step(now: TimeInterval, levels: [Float], spectrum: AudioSpectrum) {
        let dt: Double
        if let lastTime {
            dt = min(0.05, max(0.0, now - lastTime))
        } else {
            dt = 1.0 / 120.0
        }
        lastTime = now

        let recentPeak = levels.isEmpty ? 0.0 : Double(levels.suffix(4).max() ?? 0)
        let targetAmp = min(1.0, max(Double(spectrum.level), recentPeak * 0.88))
        let targetLow = min(1.0, max(Double(spectrum.low), targetAmp * 0.42))
        let targetMid = min(1.0, max(Double(spectrum.mid), targetAmp * 0.52))
        let targetHigh = min(1.0, max(Double(spectrum.high), targetAmp * 0.36))
        let totalBand = targetLow + targetMid + targetHigh
        let targetPitch: Double = totalBand > 0.02
            ? min(1.0, max(0.0, (targetHigh * 1.1 + targetMid * 0.45) / (totalBand + 0.001)))
            : pitch

        func smooth(_ current: Double, target: Double, attackTau: Double, releaseTau: Double) -> Double {
            let tau = target > current ? attackTau : releaseTau
            let alpha = 1.0 - exp(-dt / tau)
            return current + (target - current) * alpha
        }

        amp = smooth(amp, target: targetAmp, attackTau: 0.065, releaseTau: 0.22)
        low = smooth(low, target: targetLow, attackTau: 0.075, releaseTau: 0.24)
        mid = smooth(mid, target: targetMid, attackTau: 0.065, releaseTau: 0.21)
        high = smooth(high, target: targetHigh, attackTau: 0.055, releaseTau: 0.18)
        pitch = smooth(pitch, target: targetPitch, attackTau: 0.26, releaseTau: 0.26)

        elapsed += dt
        let glideSpeed = 2.0 + pitch * 2.4 + amp * 1.1
        flowPhase += dt * glideSpeed
    }
}

struct LiquidGlassHarmonicsWaveform: View {
    let appState: AppState
    var fillsWidth: Bool = true
    @State private var fluid = WaveformFluidState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct PeakSpec {
        let center: Double
        let sigma: Double
        let band: Int
        let rate: Double
        let phase: Double
        let gain: Double
    }

    private struct BorderSpec {
        let c0: Color
        let c1: Color
        let c2: Color
        let dt: Double
        let freqMul: Double
        let ampMul: Double
        let alpha: Double
        let blur: CGFloat
    }

    private struct InnerWaveSpec {
        let color: Color
        let cycles: Double
        let speedMul: Double
        let phase: Double
        let ampScale: Double
        let alpha: Double
        let lineWidth: CGFloat
        let ribbonAlpha: Double
        let blur: CGFloat
    }

    private static let peaks: [PeakSpec] = [
        PeakSpec(center: 0.14, sigma: 0.038, band: 0, rate: 2.1, phase: 0.2, gain: 0.78),
        PeakSpec(center: 0.25, sigma: 0.042, band: 0, rate: 2.6, phase: 2.1, gain: 1.04),
        PeakSpec(center: 0.36, sigma: 0.038, band: 1, rate: 3.3, phase: 4.0, gain: 0.96),
        PeakSpec(center: 0.47, sigma: 0.040, band: 1, rate: 3.8, phase: 1.2, gain: 1.12),
        PeakSpec(center: 0.58, sigma: 0.038, band: 1, rate: 4.3, phase: 3.3, gain: 1.02),
        PeakSpec(center: 0.69, sigma: 0.036, band: 2, rate: 5.0, phase: 5.1, gain: 0.96),
        PeakSpec(center: 0.79, sigma: 0.032, band: 2, rate: 5.7, phase: 2.4, gain: 0.84),
        PeakSpec(center: 0.88, sigma: 0.028, band: 2, rate: 6.4, phase: 0.7, gain: 0.64)
    ]

    private static let borders: [BorderSpec] = [
        BorderSpec(
            c0: Color(red: 0.54, green: 0.89, blue: 1.00),
            c1: Color(red: 0.64, green: 0.74, blue: 1.00),
            c2: Color(red: 0.78, green: 0.67, blue: 1.00),
            dt: 0.00, freqMul: 1.00, ampMul: 1.03, alpha: 0.62, blur: 4.6
        ),
        BorderSpec(
            c0: Color(red: 0.71, green: 0.66, blue: 1.00),
            c1: Color(red: 0.89, green: 0.65, blue: 0.95),
            c2: Color(red: 0.98, green: 0.70, blue: 0.86),
            dt: -0.08, freqMul: 1.05, ampMul: 0.98, alpha: 0.56, blur: 5.2
        ),
        BorderSpec(
            c0: Color(red: 0.97, green: 0.73, blue: 0.89),
            c1: Color(red: 0.75, green: 0.87, blue: 1.00),
            c2: Color(red: 0.61, green: 0.91, blue: 1.00),
            dt: -0.17, freqMul: 1.10, ampMul: 0.94, alpha: 0.46, blur: 4.2
        )
    ]

    private static let innerWaves: [InnerWaveSpec] = [
        InnerWaveSpec(color: Color(red: 0.97, green: 0.99, blue: 1.00), cycles: 2.4, speedMul: 1.05, phase: 0.2, ampScale: 0.76, alpha: 0.84, lineWidth: 0.95, ribbonAlpha: 0.07, blur: 2.6),
        InnerWaveSpec(color: Color(red: 0.56, green: 0.89, blue: 1.00), cycles: 3.8, speedMul: -1.24, phase: 1.7, ampScale: 0.64, alpha: 0.72, lineWidth: 0.85, ribbonAlpha: 0.07, blur: 2.8),
        InnerWaveSpec(color: Color(red: 0.84, green: 0.70, blue: 1.00), cycles: 5.2, speedMul: 1.52, phase: 3.2, ampScale: 0.50, alpha: 0.62, lineWidth: 0.78, ribbonAlpha: 0.05, blur: 2.4),
        InnerWaveSpec(color: Color(red: 0.96, green: 0.76, blue: 0.89), cycles: 6.4, speedMul: -1.78, phase: 4.5, ampScale: 0.36, alpha: 0.48, lineWidth: 0.70, ribbonAlpha: 0.03, blur: 2.0)
    ]

    private static let borderBlur: CGFloat = 4.7
    private static let innerBlur: CGFloat = 2.5

    private struct Contour {
        let path: Path
        let xs: [CGFloat]
        let halfs: [CGFloat]
        let cy: CGFloat
    }

    var body: some View {
        let levels = appState.waveformLevels
        let spectrum = appState.audioSpectrum
        let isPrompt = appState.promptRecording
        // Hold a still frame during silence instead of redrawing at display rate.
        let silent = Double(spectrum.level) < 0.015
            && Double(levels.suffix(4).max() ?? 0) < 0.015
            && fluid.amp < 0.015
        let paused = reduceMotion || appState.isMicrophoneMuted || silent

        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: paused)) { timeline in
            Canvas { context, size in
                if !paused {
                    fluid.step(
                        now: timeline.date.timeIntervalSinceReferenceDate,
                        levels: levels,
                        spectrum: spectrum
                    )
                }
                drawWaveform(
                    context: &context,
                    size: size,
                    t: fluid.elapsed,
                    flowPhase: fluid.flowPhase,
                    amp: fluid.amp,
                    low: fluid.low,
                    mid: fluid.mid,
                    high: fluid.high,
                    pitch: fluid.pitch,
                    isPrompt: isPrompt
                )
            }
        }
        .frame(minWidth: 68, maxWidth: fillsWidth ? .infinity : 68, minHeight: 36, maxHeight: 36)
        .accessibilityHidden(true)
    }

    private func drawWaveform(
        context: inout GraphicsContext,
        size: CGSize,
        t: Double,
        flowPhase: Double,
        amp: Double,
        low: Double,
        mid: Double,
        high: Double,
        pitch: Double,
        isPrompt: Bool
    ) {
        let w = size.width
        let h = size.height
        let glowIntensity = 0.40 + 0.60 * amp

        let primary = buildContour(
            w: w, h: h, t: t, flowPhase: flowPhase,
            low: low, mid: mid, high: high, pitch: pitch, freqMul: 1.0, ampMul: 1.0
        )

        let haloAlpha = 0.18 * glowIntensity
        let midTint = isPrompt ? DictateTheme.prompt : Color(red: 0.72, green: 0.77, blue: 1.0)
        let haloGrad = Gradient(stops: [
            .init(color: Color(red: 0.82, green: 0.91, blue: 1.0).opacity(haloAlpha), location: 0.0),
            .init(color: midTint.opacity(haloAlpha * 0.52), location: 0.44),
            .init(color: Color(red: 0.88, green: 0.73, blue: 0.96).opacity(haloAlpha * 0.18), location: 0.72),
            .init(color: .clear, location: 1.0)
        ])
        context.drawLayer { layer in
            layer.blendMode = .screen
            let rx = w * 0.48
            let ry = h * 0.44
            layer.translateBy(x: w * 0.5, y: h * 0.5)
            layer.scaleBy(x: 1.0, y: ry / rx)
            layer.fill(
                Path(ellipseIn: CGRect(x: -rx, y: -rx, width: rx * 2, height: rx * 2)),
                with: .radialGradient(haloGrad, center: .zero, startRadius: 0, endRadius: rx)
            )
        }

        context.drawLayer { layer in
            layer.blendMode = .screen
            let endPt = CGPoint(x: w, y: 0)
            let outerWidth = CGFloat(1.3 + 0.45 * amp)
            let strokes: [(path: Path, grad: Gradient)] = Self.borders.map { b in
                let c = buildContour(
                    w: w, h: h, t: t + b.dt, flowPhase: flowPhase + b.dt * 2.4,
                    low: low, mid: mid, high: high, pitch: pitch, freqMul: b.freqMul, ampMul: b.ampMul
                )
                let sAlpha = min(0.95, b.alpha * (0.46 + 0.80 * glowIntensity))
                let grad = spectralGradient(c0: b.c0, c1: isPrompt ? DictateTheme.prompt : b.c1, c2: b.c2, alpha: sAlpha)
                let fillGrad = spectralGradient(c0: b.c0, c1: b.c1, c2: b.c2, alpha: b.alpha * 0.11 * glowIntensity)
                layer.fill(c.path, with: .linearGradient(fillGrad, startPoint: .zero, endPoint: endPt))
                return (path: c.path, grad: grad)
            }
            // One blur pass for all three glow strokes (their radii were 4.2–5.2).
            layer.drawLayer { blurLayer in
                blurLayer.addFilter(.blur(radius: Self.borderBlur))
                for stroke in strokes {
                    blurLayer.stroke(
                        stroke.path,
                        with: .linearGradient(stroke.grad, startPoint: .zero, endPoint: endPt),
                        style: StrokeStyle(lineWidth: outerWidth, lineJoin: .round)
                    )
                }
            }
            for stroke in strokes {
                layer.stroke(
                    stroke.path,
                    with: .linearGradient(stroke.grad, startPoint: .zero, endPoint: endPt),
                    style: StrokeStyle(lineWidth: 0.75, lineJoin: .round)
                )
            }
        }

        let glassGrad = Gradient(stops: [
            .init(color: .white.opacity(0.13 * (0.72 + 0.48 * amp)), location: 0.0),
            .init(color: Color(red: 0.85, green: 0.91, blue: 1.0).opacity(0.04 * (0.65 + 0.55 * amp)), location: 0.5),
            .init(color: .white.opacity(0.085 * (0.65 + 0.45 * amp)), location: 1.0)
        ])
        context.fill(
            primary.path,
            with: .linearGradient(glassGrad, startPoint: CGPoint(x: 0, y: 2), endPoint: CGPoint(x: 0, y: h - 2))
        )

        drawInnerHarmonics(context: &context, primary: primary, w: w, flowPhase: flowPhase, amp: amp, pitch: pitch)

        context.drawLayer { rim in
            rim.blendMode = .screen
            let endPt = CGPoint(x: w, y: 0)
            let wRim = min(0.92, 0.66 * (0.48 + 0.56 * amp))
            let rimGrad = Gradient(stops: [
                .init(color: .white.opacity(0), location: 0.0),
                .init(color: Color(red: 0.94, green: 0.97, blue: 1.0).opacity(wRim * 0.75), location: 0.15),
                .init(color: .white.opacity(wRim), location: 0.50),
                .init(color: Color(red: 0.94, green: 0.97, blue: 1.0).opacity(wRim * 0.75), location: 0.85),
                .init(color: .white.opacity(0), location: 1.0)
            ])
            rim.drawLayer { softRim in
                softRim.addFilter(.blur(radius: 2.2))
                softRim.stroke(primary.path, with: .linearGradient(rimGrad, startPoint: .zero, endPoint: endPt), lineWidth: 1.1)
            }
            rim.stroke(primary.path, with: .linearGradient(rimGrad, startPoint: .zero, endPoint: endPt), lineWidth: 0.75)
        }
    }

    private func drawInnerHarmonics(
        context: inout GraphicsContext,
        primary: Contour,
        w: CGFloat,
        flowPhase: Double,
        amp: Double,
        pitch: Double
    ) {
        let pts = primary.xs.count - 1
        let endPt = CGPoint(x: w, y: 0)

        context.drawLayer { inner in
            inner.clip(to: primary.path)
            inner.blendMode = .screen

            var lines: [(path: Path, grad: Gradient, width: CGFloat)] = []
            lines.reserveCapacity(Self.innerWaves.count)
            for wave in Self.innerWaves {
                let lineAlpha = min(0.95, wave.alpha * (0.34 + 0.66 * amp))
                let freq = wave.cycles * (0.86 + pitch * 0.36)
                let waveShift = flowPhase * wave.speedMul
                var linePoints: [CGPoint] = []
                linePoints.reserveCapacity(pts + 1)

                for i in 0...pts {
                    let u = Double(i) / Double(pts)
                    let envH = Double(primary.halfs[i])
                    let env = pow(max(0.0, sin(u * .pi)), 0.72)
                    let arg1 = u * .pi * freq - waveShift + wave.phase
                    let arg2 = u * .pi * (freq * 1.80) + waveShift * 1.18 + wave.phase * 1.7
                    let harmonic = sin(arg1) + 0.32 * sin(arg2)
                    let yOff = harmonic * 0.74 * envH * wave.ampScale * (0.36 + 0.64 * env)
                    linePoints.append(CGPoint(x: primary.xs[i], y: primary.cy + CGFloat(yOff)))
                }

                if wave.ribbonAlpha > 0.001 && amp > 0.04, let first = linePoints.first, let last = linePoints.last {
                    var ribbon = Path()
                    ribbon.move(to: CGPoint(x: first.x, y: primary.cy))
                    for pt in linePoints { ribbon.addLine(to: pt) }
                    ribbon.addLine(to: CGPoint(x: last.x, y: primary.cy))
                    ribbon.closeSubpath()
                    inner.fill(ribbon, with: .color(wave.color.opacity(wave.ribbonAlpha * amp)))
                }

                let linePath = smoothOpenPath(points: linePoints)
                let lg = Gradient(stops: [
                    .init(color: wave.color.opacity(0), location: 0.0),
                    .init(color: wave.color.opacity(lineAlpha * 0.88), location: 0.15),
                    .init(color: wave.color.opacity(lineAlpha), location: 0.50),
                    .init(color: wave.color.opacity(lineAlpha * 0.88), location: 0.85),
                    .init(color: wave.color.opacity(0), location: 1.0)
                ])

                lines.append((path: linePath, grad: lg, width: wave.lineWidth))
            }

            // One blur pass for all four glow lines (their radii were 2.0–2.8).
            inner.drawLayer { glowLine in
                glowLine.addFilter(.blur(radius: Self.innerBlur))
                for line in lines {
                    glowLine.stroke(
                        line.path,
                        with: .linearGradient(line.grad, startPoint: .zero, endPoint: endPt),
                        style: StrokeStyle(lineWidth: line.width * 1.35, lineCap: .round, lineJoin: .round)
                    )
                }
            }
            for line in lines {
                inner.stroke(
                    line.path,
                    with: .linearGradient(line.grad, startPoint: .zero, endPoint: endPt),
                    style: StrokeStyle(lineWidth: line.width, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }

    private func spectralGradient(c0: Color, c1: Color, c2: Color, alpha: Double) -> Gradient {
        Gradient(stops: [
            .init(color: c0.opacity(0), location: 0.00),
            .init(color: c0.opacity(alpha * 0.86), location: 0.14),
            .init(color: c1.opacity(alpha), location: 0.50),
            .init(color: c2.opacity(alpha * 0.86), location: 0.86),
            .init(color: c2.opacity(0), location: 1.00)
        ])
    }

    private func buildContour(
        w: CGFloat,
        h: CGFloat,
        t: Double,
        flowPhase: Double,
        low: Double,
        mid: Double,
        high: Double,
        pitch: Double,
        freqMul: Double,
        ampMul: Double
    ) -> Contour {
        let cy = h / 2
        let padX = max(2.5, w * 0.04)
        let span = w - padX * 2
        let pts = 56

        var top: [CGPoint] = []
        var bot: [CGPoint] = []
        var xs: [CGFloat] = []
        var halfs: [CGFloat] = []
        top.reserveCapacity(pts + 1)
        bot.reserveCapacity(pts + 1)
        xs.reserveCapacity(pts + 1)
        halfs.reserveCapacity(pts + 1)

        for i in 0...pts {
            let u = Double(i) / Double(pts)
            let x = padX + CGFloat(u) * span
            let sinPi = sin(u * .pi)
            let tipEnv = pow(max(0, sinPi), 0.72)
            let waveEnv = pow(max(0, sinPi), 0.58)

            let idleRipple = 0.74 + 0.26 * sin(u * .pi * 3.0 - t * 1.2)
            let restHalf = tipEnv * Double(h) * 0.044 * idleRipple

            var spectral = 0.0
            for pk in Self.peaks {
                let drift = 0.012 * sin(t * pk.rate * 0.28 + pk.phase)
                let d = (u - (pk.center + drift)) / pk.sigma
                let g = exp(-0.5 * d * d)
                let bVal = pk.band == 0 ? low : (pk.band == 1 ? mid : high)
                let osc = pow(0.5 + 0.5 * sin(t * pk.rate * freqMul + pk.phase), 1.15)
                spectral += g * pk.gain * bVal * (0.22 + 0.78 * osc)
            }

            let carrier = pow(0.5 + 0.5 * sin(u * .pi * (8.2 + pitch * 4.8) * freqMul - flowPhase * 1.35 * freqMul), 1.15)
            let modulated = (spectral * 0.88 + high * carrier * 0.18) * waveEnv

            let asym = 1.0 + 0.09 * sin(u * .pi * 4.5 + flowPhase * 0.9)
            let activeTop = ampMul * modulated * Double(h) * 0.36 * asym
            let activeBot = ampMul * modulated * Double(h) * 0.36 * (2.0 - asym)

            let hTop = CGFloat(min(Double(h) * 0.39, restHalf + activeTop))
            let hBot = CGFloat(min(Double(h) * 0.39, restHalf + activeBot))
            xs.append(x)
            halfs.append((hTop + hBot) * 0.5)
            top.append(CGPoint(x: x, y: cy - hTop))
            bot.append(CGPoint(x: x, y: cy + hBot))
        }

        var path = smoothOpenPath(points: top)
        for i in stride(from: bot.count - 2, through: 0, by: -1) {
            let prev = bot[i + 1], cur = bot[i]
            path.addQuadCurve(
                to: CGPoint(x: (prev.x + cur.x) * 0.5, y: (prev.y + cur.y) * 0.5),
                control: prev
            )
        }
        path.closeSubpath()
        return Contour(path: path, xs: xs, halfs: halfs, cy: cy)
    }

    private func smoothOpenPath(points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first, let last = points.last else { return path }
        path.move(to: first)
        for i in 1..<points.count {
            let prev = points[i - 1], cur = points[i]
            path.addQuadCurve(
                to: CGPoint(x: (prev.x + cur.x) * 0.5, y: (prev.y + cur.y) * 0.5),
                control: prev
            )
        }
        path.addLine(to: last)
        return path
    }
}
