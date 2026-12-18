import AppKit
import Testing
@testable import Dictate

struct SpeechAndEditingTests {
    @Test func silenceAndFillersStayEmpty() {
        for phrase in ["Okay.", "OK!", "Um, okay.", "Um...", "Uh, hmm.", "Ummm.", " . ", "Okay. Okay.", "Mm.", "Mmm.", "Mm-hmm.", "Uh-huh."] {
            #expect(SpeechCleanup.clean(phrase, corrections: true).isEmpty)
        }
        #expect(SpeechCleanup.clean("Is that okay?", corrections: true) == "Is that okay?")
        #expect(SpeechCleanup.clean("The the album is um, ready.", corrections: true) == "The album is ready.")
        #expect(SpeechCleanup.clean("Update the summary.", corrections: true) == "Update the summary.")
        #expect(SpeechCleanup.clean("Mm, let's ship it.", corrections: true) == "Let's ship it.")
        #expect(SpeechCleanup.clean("I think mm we should fix that.", corrections: true) == "I think we should fix that.")
        #expect(SpeechCleanup.clean("Use a 5 mm bolt and 10mm wrench.", corrections: true) == "Use a 5 mm bolt and 10mm wrench.")
    }

    @Test func correctionsOnlyAffectTheCurrentUtterance() {
        let format = TranscriptFormatting(dictionary: [], spokenPrefix: nil)
        #expect(format.apply(to: "Keep this. Drop this. Scratch that.") == "Keep this.")
        #expect(format.apply(to: "Discard this. Scratch that.") == "")
        #expect(format.apply(to: "Bad first try, replace that with ship the fix.") == "ship the fix.")
        #expect(format.apply(to: "Meet at five, actually make it six.") == "Meet at six.")
        #expect(SpeechCleanup.clean("Scratch that.", corrections: false) == "Scratch that.")
    }

    @Test func noVoiceNeverReachesASnapshotOrFinalBuffer() throws {
        let buffer = SampleBuffer()
        buffer.reset()
        let version = try #require(buffer.activeCaptureVersion())
        let meter = SpeechMeter()
        var seed: UInt32 = 123
        for tick in 0..<500 {
            var frame = (0..<320).map { _ -> Float in
                seed = 1664525 &* seed &+ 1013904223
                return tick < 150 ? 0 : (Float(seed) / Float(UInt32.max) - 0.5) * 0.006
            }
            if tick % 100 == 0 { frame[123] = 0.9 }
            frame.withUnsafeBufferPointer {
                let before = meter.voicedFrames
                _ = meter.levels(in: $0)
                _ = buffer.append($0, version: version, voiceFrames: meter.voicedFrames - before)
            }
        }
        #expect(buffer.recentIfChanged(from: 0, since: 0) == nil)
        #expect(buffer.drain().isEmpty)
    }

    @Test func longPausesStopGrowingTheRecognizerBuffer() throws {
        let buffer = SampleBuffer()
        buffer.reset()
        let version = try #require(buffer.activeCaptureVersion())
        func feed(_ count: Int, voice: Int) {
            let samples = [Float](repeating: voice == 0 ? 0 : 0.1, count: 320)
            for _ in 0..<count {
                _ = samples.withUnsafeBufferPointer { buffer.append($0, version: version, voiceFrames: voice) }
            }
        }
        feed(100, voice: 0)
        feed(20, voice: 2)
        feed(35, voice: 0)
        let size = try #require(buffer.recentIfChanged(from: 0, since: 0)?.count)
        feed(120, voice: 0)
        feed(1, voice: 1)
        #expect(buffer.recentIfChanged(from: 0, since: size) == nil)
        feed(15, voice: 2)
        let result = buffer.drain()
        #expect(result.count > size)
        #expect(result.count < 32_000)
        #expect(result.filter { $0 > 0 }.count >= 35 * 320)
    }

    @Test func repeatedLocalCorrectionsBecomeEditableRules() {
        var learner = VocabularyLearner()
        #expect(learner.observe(original: "Use swift UI here", edited: "Use SwiftUI here") == nil)
        let rule = learner.observe(original: "Test swift UI today.", edited: "Test SwiftUI today.")
        #expect(rule?.heardAs == "swift UI")
        #expect(rule?.spelling == "SwiftUI")
        #expect(learner.observe(original: "Hello", edited: "Hello there") == nil)
    }

    @Test func contextOnlyUsesTheAppCategory() {
        #expect(EnhancementContext.resolve(bundle: "com.apple.mail", enabled: true) == .email)
        #expect(EnhancementContext.resolve(bundle: "com.tinyspeck.slackmacgap", enabled: true) == .chat)
        #expect(EnhancementContext.resolve(bundle: "com.openai.codex", enabled: true) == .code)
        #expect(EnhancementContext.resolve(bundle: "com.anthropic.claudefordesktop", enabled: true) == .assistant)
        #expect(EnhancementContext.resolve(bundle: "com.apple.mail", enabled: false) == .standard)
        #expect(EnhancementContext.resolve(bundle: "org.example.editor", enabled: true) == .standard)
    }

    @Test func expandingAndSnappingStayWithinScreen() {
        let screen = CGRect(x: -1400, y: 20, width: 1400, height: 990)
        let frame = CGRect(x: -1390, y: 29, width: 308, height: 38)
        let center = PillLayout.snappedCenter(frame: frame, visible: screen)
        let small = PillLayout.listeningSize(characters: 0, expanded: false)
        let wide = PillLayout.listeningSize(characters: 64, expanded: false)
        let large = PillLayout.listeningSize(characters: 64, expanded: true)
        #expect(small.width < wide.width)
        #expect(wide.height < large.height)
        for size in [small, wide, large] {
            let target = PillLayout.frame(size: size, in: screen, center: center)
            #expect(target.minX == screen.minX + 8)
            #expect(target.minY == screen.minY + 8)
            #expect(screen.contains(target))
        }
    }

    @Test func preparedWorkerUsesOneDraftAndForgetsIt() async throws {
        let worker = PromptWorker()
        let cat = URL(fileURLWithPath: "/bin/cat")
        await worker.prepare(executable: cat, arguments: [])
        for draft in ["First private draft", "Second private draft"] {
            let result = try await worker.send(executable: cat, arguments: [], input: draft, provider: .codex, timeout: .seconds(2))
            #expect(result == Data(draft.utf8))
        }
    }

    @Test func proximityModeComputesMonotonicThresholdsAndCalibrationGate() {
        let room = MicProximityMode.room.gateParameters(calibratedVoiceDB: nil)
        let balanced = MicProximityMode.balanced.gateParameters(calibratedVoiceDB: nil)
        let close = MicProximityMode.closeMic.gateParameters(calibratedVoiceDB: nil)
        #expect(room.minPower < balanced.minPower)
        #expect(balanced.minPower < close.minPower)

        let speakingPower = MicProximityMode.linearPower(fromDBFS: -22.0)
        let powers = Array(repeating: speakingPower, count: 30)
        let calibratedDB = MicProximityMode.calibratedVoiceDB(fromVoicedPowers: powers)
        #expect(calibratedDB != nil)
        if let calibratedDB {
            #expect(abs(calibratedDB - (-22.0)) < 0.2)
            let gate = MicProximityMode.calibrated.gateParameters(calibratedVoiceDB: calibratedDB)
            #expect(abs(gate.gateDB - (-32.5)) < 0.3)
        }
        #expect(MicProximityMode.calibratedVoiceDB(fromVoicedPowers: [speakingPower]) == nil)
    }

    @Test func speechMeterExtractsVolumeAndDistinctLowMidHighFrequencyBands() {
        func runTone(freqHz: Double, amplitude: Float) -> AudioSpectrum {
            let meter = SpeechMeter(minPowerThreshold: 0.00001, floorMultiplier: 5.0)
            var samples = [Float](repeating: 0, count: 4_800)
            for i in 0..<samples.count {
                let t = Double(i) / 16_000.0
                let carrier = sin(2.0 * .pi * freqHz * t)
                let harmonic = 0.25 * sin(2.0 * .pi * (freqHz * 1.03) * t)
                samples[i] = amplitude * Float(carrier + harmonic)
            }
            samples.withUnsafeBufferPointer { _ = meter.levels(in: $0) }
            return meter.spectrum
        }

        let lowSpec = runTone(freqHz: 250, amplitude: 0.25)
        let midSpec = runTone(freqHz: 1_200, amplitude: 0.25)
        let highSpec = runTone(freqHz: 4_200, amplitude: 0.25)

        #expect(lowSpec.level > 0.3)
        #expect(lowSpec.low > lowSpec.high)
        #expect(midSpec.mid > midSpec.low)
        #expect(midSpec.mid > midSpec.high)
        if highSpec.level > 0 {
            #expect(highSpec.high > highSpec.low)
        }
    }
}
