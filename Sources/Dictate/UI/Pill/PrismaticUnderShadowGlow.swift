import SwiftUI

@MainActor
private final class UnderGlowFluidState {
    private var lastTime: TimeInterval?
    private(set) var elapsed: Double = 1.85
    private(set) var low: Double = 0
    private(set) var mid: Double = 0
    private(set) var high: Double = 0
    private(set) var level: Double = 0

    func step(now: TimeInterval, spectrum: AudioSpectrum) {
        let dt: Double
        if let lastTime {
            dt = min(0.05, max(0.0, now - lastTime))
        } else {
            dt = 1.0 / 120.0
        }
        lastTime = now
        elapsed += dt

        func smooth(_ current: Double, target: Double) -> Double {
            let tau = target > current ? 0.09 : 0.26
            let alpha = 1.0 - exp(-dt / tau)
            return current + (target - current) * alpha
        }

        level = smooth(level, target: Double(spectrum.level))
        low = smooth(low, target: Double(spectrum.low))
        mid = smooth(mid, target: Double(spectrum.mid))
        high = smooth(high, target: Double(spectrum.high))
    }
}

struct PrismaticUnderShadowGlow: View {
    let appState: AppState
    let size: CGSize
    let state: DictationState?
    @State private var fluid = UnderGlowFluidState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activityLevel: Double {
        switch state {
        case .listening:
            return appState.isMicrophoneMuted ? 0.0 : 1.0
        case .enhancing, .transcribing:
            return 0.42
        default:
            return 0.0
        }
    }

    var body: some View {
        let activity = activityLevel
        let spectrum = appState.audioSpectrum
        let isPrompt = appState.promptRecording
        let paused = reduceMotion || activity <= 0.01
        // Audio-reactive while listening; a slow idle drift is enough while waiting on transcription or enhancement.
        let frameInterval = state == .listening ? 1.0 / 30.0 : 1.0 / 15.0

        Group {
            if activity > 0.01 {
                TimelineView(.animation(minimumInterval: frameInterval, paused: paused)) { timeline in
                    Canvas { context, canvasSize in
                        if !paused {
                            fluid.step(now: timeline.date.timeIntervalSinceReferenceDate, spectrum: spectrum)
                        }
                        let t = fluid.elapsed
                        let low = fluid.low
                        let mid = fluid.mid
                        let high = fluid.high
                        let lvl = fluid.level
                        let energy = activity * (0.38 + 0.62 * min(1.0, 0.45 * lvl + 0.35 * mid + 0.20 * low))

                        let w = size.width
                        let cx = canvasSize.width / 2
                        let underY = (canvasSize.height + size.height) / 2 + 2.5

                        let d1 = sin(t * 0.90) * min(34.0, w * 0.11)
                        let d2 = cos(t * 0.72 + 1.4) * min(30.0, w * 0.10)
                        let d3 = sin(t * 1.08 + 2.8) * min(26.0, w * 0.09)
                        let scale = 1.0 + 0.14 * mid

                        let cyan = Color(red: 0.50, green: 0.87, blue: 1.00)
                        let lav = isPrompt
                            ? Color(red: 0.78, green: 0.60, blue: 1.00)
                            : Color(red: 0.69, green: 0.62, blue: 1.00)
                        let rose = Color(red: 0.95, green: 0.68, blue: 0.89)

                        context.drawLayer { layer in
                            layer.addFilter(.blur(radius: 8.5))
                            layer.blendMode = .screen

                            func drawLobe(x: Double, y: Double, rx: Double, ry: Double, color: Color, alpha: Double) {
                                let rect = CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)
                                layer.fill(
                                    Path(ellipseIn: rect),
                                    with: .color(color.opacity(min(0.62, alpha)))
                                )
                            }

                            drawLobe(
                                x: cx - w * 0.18 + d1,
                                y: underY,
                                rx: min(68.0, w * 0.24) * scale,
                                ry: 6.5 * scale,
                                color: cyan,
                                alpha: 0.36 * energy * (0.72 + 0.45 * low)
                            )
                            drawLobe(
                                x: cx + d2,
                                y: underY + 1.0,
                                rx: min(74.0, w * 0.26) * scale,
                                ry: 7.0 * scale,
                                color: lav,
                                alpha: 0.36 * energy * (0.72 + 0.45 * mid)
                            )
                            drawLobe(
                                x: cx + w * 0.18 + d3,
                                y: underY,
                                rx: min(62.0, w * 0.22) * scale,
                                ry: 6.0 * scale,
                                color: rose,
                                alpha: 0.30 * energy * (0.72 + 0.45 * high)
                            )
                        }
                    }
                }
                .frame(width: size.width + PillLayout.glowMargin * 2, height: size.height + PillLayout.glowMargin * 2)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: activity)
    }
}
