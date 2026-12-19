import Accelerate
import CoreML
import Foundation

public struct TranscriptionResult: Sendable {
    public let text: String
    public let audioDurationSeconds: Double
    public let inferenceDurationSeconds: Double
    public let tokenCount: Int
}

public enum ParakeetError: LocalizedError, Sendable {
    case modelDirectoryNotFound(URL)
    case missingModelFile(String)
    case invalidVocabulary(URL)
    case modelNotLoaded
    case invalidAudio
    case missingModelOutput(String)

    public var errorDescription: String? {
        switch self {
        case .modelDirectoryNotFound(let url):
            return "Parakeet CoreML model directory not found at \(url.path)"
        case .missingModelFile(let name):
            return "Missing required model artifact: \(name)"
        case .invalidVocabulary(let url):
            return "Failed to load vocabulary from \(url.path)"
        case .modelNotLoaded:
            return "Parakeet engine has not been loaded yet."
        case .invalidAudio:
            return "Audio buffer is empty."
        case .missingModelOutput(let name):
            return "CoreML model did not return expected output '\(name)'."
        }
    }
}

public struct ParakeetModel: Sendable, Equatable {
    public let directoryName: String
    public let encoderFile: String
    public let blankId: Int32
    public let fixedAudioSamples: Int?

    public static let v2 = ParakeetModel(
        directoryName: "parakeet-tdt-0.6b-v2-coreml", encoderFile: "Encoder.mlmodelc", blankId: 1024, fixedAudioSamples: nil
    )
    public static let v3 = ParakeetModel(
        directoryName: "parakeet-tdt-0.6b-v3-coreml", encoderFile: "Encoder.mlmodelc", blankId: 8192, fixedAudioSamples: 240_000
    )
    public static let v3Int8 = ParakeetModel(
        directoryName: "parakeet-tdt-0.6b-v3-coreml", encoderFile: "Encoder_v2.mlmodelc", blankId: 8192, fixedAudioSamples: 240_000
    )
    public static let byName: [String: ParakeetModel] = ["v2": .v2, "v3": .v3, "v3-int8": .v3Int8]
}

public actor ParakeetEngine {
    public static let sampleRate: Int = 16_000
    public static let maxChunkSamples: Int = 240_000
    public static let chunkStepSamples: Int = 208_000
    private static let encoderMelFrames: Int = 1501
    private static let melBins: Int = 128
    private static let encoderDim: Int = 1024
    private static let decoderHiddenDim: Int = 640
    private static let maxSymbolsPerStep: Int = 10

    public static var defaultModelsRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/FluidAudio/Models", isDirectory: true)
    }

    public let model: ParakeetModel
    public nonisolated let modelDirectory: URL

    private var preprocessor: MLModel?
    private var encoder: MLModel?
    private var decoder: MLModel?
    private var jointDecision: MLModel?
    private var buffers: ReusableBuffers?
    private var vocab: [String?] = []

    public var isLoaded: Bool {
        preprocessor != nil && encoder != nil && decoder != nil && jointDecision != nil && buffers != nil
    }

    public init(model: ParakeetModel = .v2, modelsRoot: URL = ParakeetEngine.defaultModelsRoot) {
        self.model = model
        self.modelDirectory = modelsRoot.appendingPathComponent(model.directoryName, isDirectory: true)
    }

    public func load() async throws {
        if isLoaded { return }

        let fm = FileManager.default
        guard fm.fileExists(atPath: modelDirectory.path) else {
            throw ParakeetError.modelDirectoryNotFound(modelDirectory)
        }

        let preprocessorURL = modelDirectory.appendingPathComponent("Preprocessor.mlmodelc", isDirectory: true)
        let encoderURL = modelDirectory.appendingPathComponent(model.encoderFile, isDirectory: true)
        let decoderURL = modelDirectory.appendingPathComponent("Decoder.mlmodelc", isDirectory: true)
        let jointURL = modelDirectory.appendingPathComponent("JointDecision.mlmodelc", isDirectory: true)
        let vocabURL = modelDirectory.appendingPathComponent("parakeet_vocab.json")

        for url in [preprocessorURL, encoderURL, decoderURL, jointURL, vocabURL] {
            guard fm.fileExists(atPath: url.path) else {
                throw ParakeetError.missingModelFile(url.lastPathComponent)
            }
        }

        let fixedAudioSamples = model.fixedAudioSamples

        async let loadedPre = Self.loadModel(at: preprocessorURL, computeUnits: .cpuOnly)
        async let loadedEnc = Self.loadModel(at: encoderURL, computeUnits: .cpuAndNeuralEngine)
        async let loadedDec = Self.loadModel(at: decoderURL, computeUnits: .cpuOnly)
        async let loadedJoint = Self.loadModel(at: jointURL, computeUnits: .cpuOnly)
        async let loadedVocab = Self.loadVocab(at: vocabURL, size: Int(model.blankId))
        async let loadedBuffers = Task.detached(priority: .userInitiated) {
            try ReusableBuffers(
                fixedAudioSamples: fixedAudioSamples,
                melBins: Self.melBins,
                encoderMelFrames: Self.encoderMelFrames,
                encoderDim: Self.encoderDim,
                decoderHiddenDim: Self.decoderHiddenDim
            )
        }.value

        let (pre, enc, dec, joint, parsedVocab, reusable) = try await (
            loadedPre, loadedEnc, loadedDec, loadedJoint, loadedVocab, loadedBuffers
        )

        self.preprocessor = pre.model
        self.encoder = enc.model
        self.decoder = dec.model
        self.jointDecision = joint.model
        self.vocab = parsedVocab
        self.buffers = reusable
    }

    private struct SendableModelBox: @unchecked Sendable {
        let model: MLModel
    }

    private nonisolated static func loadModel(at url: URL, computeUnits: MLComputeUnits) async throws -> SendableModelBox {
        try await Task.detached(priority: .userInitiated) {
            try autoreleasepool {
                let cfg = MLModelConfiguration()
                cfg.computeUnits = computeUnits
                return SendableModelBox(model: try MLModel(contentsOf: url, configuration: cfg))
            }
        }.value
    }

    private nonisolated static func loadVocab(at url: URL, size: Int) async throws -> [String?] {
        try await Task.detached(priority: .userInitiated) {
            let vocabData = try Data(contentsOf: url)
            guard let rawVocab = try JSONSerialization.jsonObject(with: vocabData) as? [String: String] else {
                throw ParakeetError.invalidVocabulary(url)
            }
            var parsedVocab = [String?](repeating: nil, count: size)
            for (key, value) in rawVocab {
                if let id = Int(key), id >= 0 && id < parsedVocab.count {
                    parsedVocab[id] = value
                }
            }
            return parsedVocab
        }.value
    }

    public func unload() {
        autoreleasepool {
            preprocessor = nil
            encoder = nil
            decoder = nil
            jointDecision = nil
            buffers = nil
            vocab = []
        }
    }

    public func warmUp() async throws {
        try await load()
        let silence = [Float](repeating: 0, count: 4_000)
        _ = try transcribe(samples: silence)
    }

    public func transcribe(samples: [Float]) throws -> TranscriptionResult {
        try Task.checkCancellation()
        guard isLoaded else {
            throw ParakeetError.modelNotLoaded
        }
        guard !samples.isEmpty else {
            throw ParakeetError.invalidAudio
        }

        let startTime = CFAbsoluteTimeGetCurrent()
        let audioDuration = Double(samples.count) / Double(Self.sampleRate)

        let text: String
        let totalTokens: Int

        if samples.count <= Self.maxChunkSamples {
            let tokens = try transcribeChunk(samples: samples[...])
            text = decodeTokens(tokens)
            totalTokens = tokens.count
        } else {
            var mergedWords: [String] = []
            var count = 0
            var offset = 0
            while offset < samples.count {
                let end = min(offset + Self.maxChunkSamples, samples.count)
                let slice = samples[offset..<end]
                if slice.count < 1_600 && offset > 0 { break }
                let tokens = try transcribeChunk(samples: slice)
                count += tokens.count
                let chunkText = decodeTokens(tokens)
                let words = chunkText.split(separator: " ").map(String.init)
                mergedWords = Self.mergeOverlappingWords(existing: mergedWords, incoming: words)
                if end >= samples.count { break }
                offset += Self.chunkStepSamples
            }
            text = mergedWords.joined(separator: " ")
            totalTokens = count
        }

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        return TranscriptionResult(
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            audioDurationSeconds: audioDuration,
            inferenceDurationSeconds: elapsed,
            tokenCount: totalTokens
        )
    }

    private func transcribeChunk(samples: ArraySlice<Float>) throws -> [Int32] {
        try Task.checkCancellation()
        guard let preprocessor, let encoder, let decoder, let jointDecision, let buffers else {
            throw ParakeetError.modelNotLoaded
        }

        let sampleCount = samples.count

        let (encoderTensor, encoderLength): (MLMultiArray, Int) = try autoreleasepool {
            let audioSignal = try buffers.reusableAudioSignal(sampleCount: sampleCount)
            let audioPtr = audioSignal.dataPointer.assumingMemoryBound(to: Float.self)
            let audioStride = audioSignal.strides[1].intValue
            let bucketCount = audioSignal.shape[1].intValue
            samples.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                if audioStride == 1 {
                    audioPtr.update(from: base, count: sampleCount)
                    if bucketCount > sampleCount {
                        memset(audioPtr.advanced(by: sampleCount), 0, (bucketCount - sampleCount) * MemoryLayout<Float>.size)
                    }
                } else {
                    for i in 0..<sampleCount {
                        audioPtr[i * audioStride] = base[i]
                    }
                    if bucketCount > sampleCount {
                        for i in sampleCount..<bucketCount {
                            audioPtr[i * audioStride] = 0
                        }
                    }
                }
            }

            buffers.audioLengthPtr[0] = Int32(sampleCount)
            let preOut = try preprocessor.prediction(from: buffers.preprocessorProvider)
            try Task.checkCancellation()

            guard let rawMel = preOut.featureValue(for: "mel")?.multiArrayValue else {
                throw ParakeetError.missingModelOutput("mel")
            }
            guard let rawMelLength = preOut.featureValue(for: "mel_length")?.multiArrayValue else {
                throw ParakeetError.missingModelOutput("mel_length")
            }

            let melFrames = rawMel.shape[2].intValue
            let validMelLength = min(Int(rawMelLength.dataPointer.assumingMemoryBound(to: Int32.self)[0]), Self.encoderMelFrames)

            let paddedMel = buffers.paddedMel
            let dstMelPtr = paddedMel.dataPointer.assumingMemoryBound(to: Float.self)
            let dstS1 = paddedMel.strides[1].intValue
            let dstS2 = paddedMel.strides[2].intValue

            let srcMelPtr = rawMel.dataPointer.assumingMemoryBound(to: Float.self)
            let srcS1 = rawMel.strides[1].intValue
            let srcS2 = rawMel.strides[2].intValue
            let copyFrames = min(melFrames, Self.encoderMelFrames)
            let trailingFrames = Self.encoderMelFrames - copyFrames

            if srcS2 == 1 && dstS2 == 1 {
                for bin in 0..<Self.melBins {
                    let srcRow = srcMelPtr.advanced(by: bin * srcS1)
                    let dstRow = dstMelPtr.advanced(by: bin * dstS1)
                    if copyFrames > 0 {
                        dstRow.update(from: srcRow, count: copyFrames)
                    }
                    if trailingFrames > 0 {
                        memset(dstRow.advanced(by: copyFrames), 0, trailingFrames * MemoryLayout<Float>.size)
                    }
                }
            } else {
                memset(dstMelPtr, 0, paddedMel.strides[0].intValue * MemoryLayout<Float>.size)
                for bin in 0..<Self.melBins {
                    let srcBase = bin * srcS1
                    let dstBase = bin * dstS1
                    for frame in 0..<copyFrames {
                        dstMelPtr[dstBase + frame * dstS2] = srcMelPtr[srcBase + frame * srcS2]
                    }
                }
            }

            buffers.encMelLengthPtr[0] = Int32(validMelLength)
            let encOut = try encoder.prediction(from: buffers.encoderProvider)
            try Task.checkCancellation()

            guard let encTensor = encOut.featureValue(for: "encoder")?.multiArrayValue else {
                throw ParakeetError.missingModelOutput("encoder")
            }
            guard let encLengthArr = encOut.featureValue(for: "encoder_length")?.multiArrayValue else {
                throw ParakeetError.missingModelOutput("encoder_length")
            }

            let maxEncFrames = encTensor.shape[2].intValue
            let encLen = min(Int(encLengthArr.dataPointer.assumingMemoryBound(to: Int32.self)[0]), maxEncFrames)
            return (encTensor, encLen)
        }

        if encoderLength <= 0 {
            return []
        }

        defer {
            buffers.decoderProvider.hIn = buffers.zeroHValue
            buffers.decoderProvider.cIn = buffers.zeroCValue
            buffers.jointProvider.decoderStep = buffers.zeroHValue
        }
        buffers.decoderProvider.hIn = buffers.zeroHValue
        buffers.decoderProvider.cIn = buffers.zeroCValue

        let blankId = model.blankId
        try runDecoder(decoder, token: blankId, buffers: buffers)

        let encStepPtr = buffers.encoderStepPtr
        let encStepStride = buffers.encoderStepStride

        let encPtr = encoderTensor.dataPointer.assumingMemoryBound(to: Float.self)
        let encS1 = encoderTensor.strides[1].intValue
        let encS2 = encoderTensor.strides[2].intValue

        var emittedTokens: [Int32] = []
        emittedTokens.reserveCapacity(64)

        var t = 0
        while t < encoderLength {
            try Task.checkCancellation()
            let frameOffset = t * encS2
            vDSP_mmov(
                encPtr.advanced(by: frameOffset),
                encStepPtr,
                1,
                vDSP_Length(Self.encoderDim),
                vDSP_Length(encS1),
                vDSP_Length(encStepStride)
            )

            var symbolsOnFrame = 0
            while symbolsOnFrame < Self.maxSymbolsPerStep {
                let (tokenId, duration): (Int32, Int) = try autoreleasepool {
                    let jointOut = try jointDecision.prediction(from: buffers.jointProvider)
                    guard let tokenIdArr = jointOut.featureValue(for: "token_id")?.multiArrayValue,
                          let durationArr = jointOut.featureValue(for: "duration")?.multiArrayValue else {
                        throw ParakeetError.missingModelOutput("token_id/duration")
                    }
                    let id = tokenIdArr.dataPointer.assumingMemoryBound(to: Int32.self)[0]
                    let dur = Int(durationArr.dataPointer.assumingMemoryBound(to: Int32.self)[0])
                    return (id, dur)
                }

                if tokenId == blankId {
                    t += max(1, duration)
                    break
                } else {
                    emittedTokens.append(tokenId)
                    try runDecoder(decoder, token: tokenId, buffers: buffers)

                    symbolsOnFrame += 1
                    if duration > 0 {
                        t += duration
                        break
                    }
                    if symbolsOnFrame >= Self.maxSymbolsPerStep {
                        t += 1
                        break
                    }
                }
            }
        }

        return emittedTokens
    }

    private func runDecoder(_ decoder: MLModel, token: Int32, buffers: ReusableBuffers) throws {
        buffers.targetPtr[0] = token
        let (dec, hOut, cOut) = try autoreleasepool {
            let out = try decoder.prediction(from: buffers.decoderProvider)
            guard let dec = out.featureValue(for: "decoder"),
                  let hOut = out.featureValue(for: "h_out"),
                  let cOut = out.featureValue(for: "c_out") else {
                throw ParakeetError.missingModelOutput("decoder/h_out/c_out")
            }
            return (dec, hOut, cOut)
        }
        buffers.jointProvider.decoderStep = dec
        buffers.decoderProvider.hIn = hOut
        buffers.decoderProvider.cIn = cOut
    }

    private func decodeTokens(_ tokens: [Int32]) -> String {
        var result = ""
        result.reserveCapacity(tokens.count * 4)
        for id in tokens {
            let index = Int(id)
            guard index >= 0 && index < vocab.count else { continue }
            if let piece = vocab[index], piece != "<unk>" {
                result.append(piece)
            }
        }
        return result
            .replacingOccurrences(of: "\u{2581}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func mergeOverlappingWords(existing: [String], incoming: [String]) -> [String] {
        guard !existing.isEmpty, !incoming.isEmpty else {
            return existing + incoming
        }
        let incomingKeys = incoming.map(overlapKey)
        for (base, minOverlap) in [(existing, 1), (Array(existing.dropLast()), 2)] {
            let maxOverlap = min(12, base.count, incoming.count)
            guard maxOverlap >= minOverlap else { continue }
            for overlap in stride(from: maxOverlap, through: minOverlap, by: -1) {
                let tail = base.suffix(overlap).map(overlapKey)
                guard tail.contains(where: { !$0.isEmpty }) else { continue }
                if tail == Array(incomingKeys.prefix(overlap)) {
                    return mergeSeam(base: base, incoming: incoming, overlap: overlap)
                }
            }
        }
        let maxFuzzy = min(12, existing.count, incoming.count)
        if maxFuzzy >= 4 {
            for overlap in stride(from: maxFuzzy, through: 4, by: -1) {
                let tail = existing.suffix(overlap).map(overlapKey)
                let head = incomingKeys.prefix(overlap)
                let mismatches = zip(tail, head).filter { $0 != $1 }
                if mismatches.count == 1, tail.allSatisfy({ !$0.isEmpty }), head.allSatisfy({ !$0.isEmpty }) {
                    return mergeSeam(base: existing, incoming: incoming, overlap: overlap)
                }
            }
        }
        return existing + incoming
    }

    private static func overlapKey(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters)
    }

    /// Joins two chunks over `overlap` shared words. The incoming chunk heard what came after the seam,
    /// so its punctuation (and, past the first word, its casing) wins; the first shared word keeps the
    /// existing chunk's casing because the incoming chunk had no left context for it. A word the chunks
    /// disagree on keeps the existing chunk's spelling.
    private static func mergeSeam(base: [String], incoming: [String], overlap: Int) -> [String] {
        var merged = Array(base.dropLast(overlap))
        let tail = base.suffix(overlap)
        for (offset, (old, new)) in zip(tail, incoming.prefix(overlap)).enumerated() {
            let oldCore = old.trimmingCharacters(in: .punctuationCharacters)
            let newCore = new.trimmingCharacters(in: .punctuationCharacters)
            guard oldCore.lowercased() == newCore.lowercased(), !oldCore.isEmpty else {
                merged.append(old)
                continue
            }
            if offset > 0 {
                merged.append(new)
            } else if let range = new.range(of: newCore) {
                merged.append(new.replacingCharacters(in: range, with: oldCore))
            } else {
                merged.append(new)
            }
        }
        return merged + incoming.dropFirst(overlap)
    }

}

private final class PreprocessorFeatureProvider: NSObject, MLFeatureProvider {
    let featureNames: Set<String> = ["audio_signal", "audio_length"]
    var audioSignal: MLFeatureValue
    let audioLength: MLFeatureValue

    init(audioSignal: MLFeatureValue, audioLength: MLFeatureValue) {
        self.audioSignal = audioSignal
        self.audioLength = audioLength
    }

    func featureValue(for featureName: String) -> MLFeatureValue? {
        switch featureName {
        case "audio_signal": return audioSignal
        case "audio_length": return audioLength
        default: return nil
        }
    }
}

private final class EncoderFeatureProvider: NSObject, MLFeatureProvider {
    let featureNames: Set<String> = ["mel", "mel_length"]
    let mel: MLFeatureValue
    let melLength: MLFeatureValue

    init(mel: MLFeatureValue, melLength: MLFeatureValue) {
        self.mel = mel
        self.melLength = melLength
    }

    func featureValue(for featureName: String) -> MLFeatureValue? {
        switch featureName {
        case "mel": return mel
        case "mel_length": return melLength
        default: return nil
        }
    }
}

private final class DecoderFeatureProvider: NSObject, MLFeatureProvider {
    let featureNames: Set<String> = ["targets", "target_length", "h_in", "c_in"]
    let targets: MLFeatureValue
    let targetLength: MLFeatureValue
    var hIn: MLFeatureValue
    var cIn: MLFeatureValue

    init(targets: MLFeatureValue, targetLength: MLFeatureValue, hIn: MLFeatureValue, cIn: MLFeatureValue) {
        self.targets = targets
        self.targetLength = targetLength
        self.hIn = hIn
        self.cIn = cIn
    }

    func featureValue(for featureName: String) -> MLFeatureValue? {
        switch featureName {
        case "targets": return targets
        case "target_length": return targetLength
        case "h_in": return hIn
        case "c_in": return cIn
        default: return nil
        }
    }
}

private final class JointFeatureProvider: NSObject, MLFeatureProvider {
    let featureNames: Set<String> = ["encoder_step", "decoder_step"]
    let encoderStep: MLFeatureValue
    var decoderStep: MLFeatureValue

    init(encoderStep: MLFeatureValue, decoderStep: MLFeatureValue) {
        self.encoderStep = encoderStep
        self.decoderStep = decoderStep
    }

    func featureValue(for featureName: String) -> MLFeatureValue? {
        switch featureName {
        case "encoder_step": return encoderStep
        case "decoder_step": return decoderStep
        default: return nil
        }
    }
}

private final class ReusableBuffers: @unchecked Sendable {
    private let fixedAudioSamples: Int?
    private var cachedAudioSignal: MLMultiArray
    private var cachedAudioSampleCount: Int
    let audioLength: MLMultiArray
    let audioLengthPtr: UnsafeMutablePointer<Int32>
    let preprocessorProvider: PreprocessorFeatureProvider

    let paddedMel: MLMultiArray
    let encMelLength: MLMultiArray
    let encMelLengthPtr: UnsafeMutablePointer<Int32>
    let encoderProvider: EncoderFeatureProvider

    let zeroHState: MLMultiArray
    let zeroCState: MLMultiArray
    let zeroHValue: MLFeatureValue
    let zeroCValue: MLFeatureValue

    let targetArray: MLMultiArray
    let targetPtr: UnsafeMutablePointer<Int32>
    let targetLenArray: MLMultiArray
    let decoderProvider: DecoderFeatureProvider

    let encoderStep: MLMultiArray
    let encoderStepPtr: UnsafeMutablePointer<Float>
    let encoderStepStride: Int
    let jointProvider: JointFeatureProvider

    init(fixedAudioSamples: Int?, melBins: Int, encoderMelFrames: Int, encoderDim: Int, decoderHiddenDim: Int) throws {
        self.fixedAudioSamples = fixedAudioSamples
        let initialAudio = try MLMultiArray(shape: [1, 16_000], dataType: .float32)
        self.cachedAudioSignal = initialAudio
        self.cachedAudioSampleCount = 16_000

        let audioLength = try MLMultiArray(shape: [1], dataType: .int32)
        self.audioLength = audioLength
        self.audioLengthPtr = audioLength.dataPointer.assumingMemoryBound(to: Int32.self)
        self.preprocessorProvider = PreprocessorFeatureProvider(
            audioSignal: MLFeatureValue(multiArray: initialAudio),
            audioLength: MLFeatureValue(multiArray: audioLength)
        )

        let paddedMel = try MLMultiArray(
            shape: [1, NSNumber(value: melBins), NSNumber(value: encoderMelFrames)],
            dataType: .float32
        )
        memset(paddedMel.dataPointer, 0, paddedMel.strides[0].intValue * MemoryLayout<Float>.size)
        self.paddedMel = paddedMel

        let encMelLength = try MLMultiArray(shape: [1], dataType: .int32)
        self.encMelLength = encMelLength
        self.encMelLengthPtr = encMelLength.dataPointer.assumingMemoryBound(to: Int32.self)
        self.encoderProvider = EncoderFeatureProvider(
            mel: MLFeatureValue(multiArray: paddedMel),
            melLength: MLFeatureValue(multiArray: encMelLength)
        )

        let zeroH = try Self.makeZeroFloatArray(shape: [2, 1, NSNumber(value: decoderHiddenDim)])
        let zeroC = try Self.makeZeroFloatArray(shape: [2, 1, NSNumber(value: decoderHiddenDim)])
        self.zeroHState = zeroH
        self.zeroCState = zeroC
        self.zeroHValue = MLFeatureValue(multiArray: zeroH)
        self.zeroCValue = MLFeatureValue(multiArray: zeroC)

        let targetArray = try MLMultiArray(shape: [1, 1], dataType: .int32)
        self.targetArray = targetArray
        self.targetPtr = targetArray.dataPointer.assumingMemoryBound(to: Int32.self)

        let targetLenArray = try MLMultiArray(shape: [1], dataType: .int32)
        targetLenArray.dataPointer.assumingMemoryBound(to: Int32.self)[0] = 1
        self.targetLenArray = targetLenArray

        self.decoderProvider = DecoderFeatureProvider(
            targets: MLFeatureValue(multiArray: targetArray),
            targetLength: MLFeatureValue(multiArray: targetLenArray),
            hIn: zeroHValue,
            cIn: zeroCValue
        )

        let encoderStep = try MLMultiArray(shape: [1, NSNumber(value: encoderDim), 1], dataType: .float32)
        self.encoderStep = encoderStep
        self.encoderStepPtr = encoderStep.dataPointer.assumingMemoryBound(to: Float.self)
        self.encoderStepStride = encoderStep.strides[1].intValue
        self.jointProvider = JointFeatureProvider(
            encoderStep: MLFeatureValue(multiArray: encoderStep),
            decoderStep: zeroHValue
        )
    }

    func reusableAudioSignal(sampleCount: Int) throws -> MLMultiArray {
        let bucketStep = 32_000
        let bucket = min(
            ParakeetEngine.maxChunkSamples,
            max(16_000, ((sampleCount + bucketStep - 1) / bucketStep) * bucketStep)
        )
        let targetCount = max(sampleCount, fixedAudioSamples ?? bucket)
        if cachedAudioSampleCount != targetCount {
            let newArray = try MLMultiArray(shape: [1, NSNumber(value: targetCount)], dataType: .float32)
            cachedAudioSignal = newArray
            cachedAudioSampleCount = targetCount
            preprocessorProvider.audioSignal = MLFeatureValue(multiArray: newArray)
        }
        return cachedAudioSignal
    }

    private static func makeZeroFloatArray(shape: [NSNumber]) throws -> MLMultiArray {
        let arr = try MLMultiArray(shape: shape, dataType: .float32)
        memset(arr.dataPointer, 0, arr.count * MemoryLayout<Float>.size)
        return arr
    }
}

