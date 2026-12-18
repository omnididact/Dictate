import Accelerate
import Foundation
import libfvad

struct AudioSpectrum: Equatable, Sendable {
    static let rest = AudioSpectrum(level: 0, low: 0, mid: 0, high: 0)

    let level: Float
    let low: Float
    let mid: Float
    let high: Float
}

final class SpeechMeter {
    static let rest = Array(repeating: Float.zero, count: AudioRecorder.waveformBarCount)
    private let detector = fvad_new()
    private var frame = [Int16](repeating: 0, count: 160)
    private var filled = 0
    private var energy: Float = 0
    private var consecutive = 0
    private(set) var voicedFrames = 0
    private(set) var voicedFramePowers: [Float] = []
    private(set) var spectrum: AudioSpectrum = .rest
    private let recordVoicedPowers: Bool
    private var bars = rest
    private var floorPower: Float = 0.000001
    private let minPowerThreshold: Float
    private let floorMultiplier: Float

    private static let fftSize = 256
    private static let halfFFT = 128
    private let dftSetup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(fftSize), .FORWARD)
    private var ring = [Float](repeating: 0, count: fftSize)
    private var ringIndex = 0
    private var hannWindow: [Float]
    private var windowed = [Float](repeating: 0, count: fftSize)
    private var splitRealIn = [Float](repeating: 0, count: halfFFT)
    private var splitImagIn = [Float](repeating: 0, count: halfFFT)
    private var splitRealOut = [Float](repeating: 0, count: halfFFT)
    private var splitImagOut = [Float](repeating: 0, count: halfFFT)
    private var magnitudes = [Float](repeating: 0, count: halfFFT)
    private var smoothLevel: Float = 0
    private var smoothLow: Float = 0
    private var smoothMid: Float = 0
    private var smoothHigh: Float = 0

    init(minPowerThreshold: Float = 0.00001, floorMultiplier: Float = 5.0, recordVoicedPowers: Bool = false) {
        self.minPowerThreshold = minPowerThreshold
        self.floorMultiplier = floorMultiplier
        self.recordVoicedPowers = recordVoicedPowers
        var win = [Float](repeating: 0, count: Self.fftSize)
        vDSP_hann_window(&win, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
        self.hannWindow = win
        if let detector {
            fvad_set_sample_rate(detector, 16_000)
            fvad_set_mode(detector, 2)
        }
    }

    deinit {
        if let detector { fvad_free(detector) }
        if let dftSetup { vDSP_DFT_DestroySetup(dftSetup) }
    }

    func levels(in samples: UnsafeBufferPointer<Float>) -> [Float] {
        guard let detector else { return Self.rest }
        for sample in samples {
            let value = sample.isFinite ? max(-1, min(1, sample)) : 0
            ring[ringIndex] = value
            ringIndex = (ringIndex + 1) & (Self.fftSize - 1)
            frame[filled] = Int16(value * 32767)
            energy += value * value
            filled += 1
            guard filled == frame.count else { continue }
            let power = energy / Float(filled)
            let speech = fvad_process(detector, frame, filled) == 1
            filled = 0
            energy = 0

            if !speech { floorPower += (min(power, 0.0001) - floorPower) * 0.06 }
            if speech, recordVoicedPowers, power > 1e-6 {
                voicedFramePowers.append(power)
            }
            let gate = max(minPowerThreshold, floorPower * floorMultiplier)
            guard speech, power > gate else {
                consecutive = 0
                bars = Self.rest
                decaySpectrum()
                continue
            }
            consecutive += 1
            guard consecutive >= 2 else { continue }
            voicedFrames += 1
            let height = min(1, max(0, (10 * log10(power) + 52) / 34))
            bars.removeFirst()
            bars.append(height)
            updateSpectrum(level: height)
        }
        return bars
    }

    private func decaySpectrum() {
        smoothLevel *= 0.72
        smoothLow *= 0.72
        smoothMid *= 0.72
        smoothHigh *= 0.72
        if smoothLevel < 0.008 {
            smoothLevel = 0; smoothLow = 0; smoothMid = 0; smoothHigh = 0
            spectrum = .rest
        } else {
            spectrum = AudioSpectrum(level: smoothLevel, low: smoothLow, mid: smoothMid, high: smoothHigh)
        }
    }

    private func updateSpectrum(level: Float) {
        guard let dftSetup else {
            smoothLevel = Self.smooth(smoothLevel, target: level)
            spectrum = AudioSpectrum(level: smoothLevel, low: smoothLevel, mid: smoothLevel, high: smoothLevel)
            return
        }
        let n = Self.fftSize
        let firstPart = n - ringIndex
        for i in 0..<firstPart {
            windowed[i] = ring[ringIndex + i] * hannWindow[i]
        }
        for i in 0..<ringIndex {
            windowed[firstPart + i] = ring[i] * hannWindow[firstPart + i]
        }
        let half = Self.halfFFT
        for i in 0..<half {
            splitRealIn[i] = windowed[2 * i]
            splitImagIn[i] = windowed[2 * i + 1]
        }
        vDSP_DFT_Execute(dftSetup, splitRealIn, splitImagIn, &splitRealOut, &splitImagOut)

        let invScale: Float = 1.0 / Float(n * n)
        for i in 1..<half {
            let re = splitRealOut[i]
            let im = splitImagOut[i]
            magnitudes[i] = (re * re + im * im) * invScale
        }

        let lowE = Self.bandLevel(in: magnitudes, range: 1...7, floorDB: -56, spanDB: 34)
        let midE = Self.bandLevel(in: magnitudes, range: 8...35, floorDB: -60, spanDB: 34)
        let highE = Self.bandLevel(in: magnitudes, range: 36...104, floorDB: -66, spanDB: 34)

        smoothLevel = Self.smooth(smoothLevel, target: level)
        smoothLow = Self.smooth(smoothLow, target: lowE)
        smoothMid = Self.smooth(smoothMid, target: midE)
        smoothHigh = Self.smooth(smoothHigh, target: highE)
        spectrum = AudioSpectrum(level: smoothLevel, low: smoothLow, mid: smoothMid, high: smoothHigh)
    }

    private static func bandLevel(in mags: [Float], range: ClosedRange<Int>, floorDB: Float, spanDB: Float) -> Float {
        var sum: Float = 0
        for bin in range { sum += mags[bin] }
        let avg = sum / Float(range.count)
        let db = 10.0 * log10(max(avg, 1e-10))
        return min(1, max(0, (db - floorDB) / spanDB))
    }

    private static func smooth(_ current: Float, target: Float) -> Float {
        let coeff: Float = target > current ? 0.52 : 0.24
        return current + (target - current) * coeff
    }
}
