@preconcurrency import AVFoundation
import CoreAudio
import Foundation

struct AudioInputDevice: Identifiable, Hashable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

final class SampleBuffer: @unchecked Sendable {
    /// Audio kept from before the speech gate opens (375 ms at 16 kHz).
    static let preRollSamples = 6_000

    private let lock = NSLock()
    private var samples: [Float] = []
    private var pending = PreRollBuffer(capacity: SampleBuffer.preRollSamples)
    private var captured = 0
    private var lastVoice = 0
    private var voicedFrames = 0
    private var muted = false
    private var captureVersion = 0

    func reset() {
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        if samples.capacity < 16_000 * 30 {
            samples.reserveCapacity(16_000 * 30)
        }
        pending.removeAll()
        captured = 0
        lastVoice = 0
        voicedFrames = 0
        muted = false
        captureVersion += 1
        lock.unlock()
    }

    func activeCaptureVersion() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return muted ? nil : captureVersion
    }

    func append(_ newSamples: UnsafeBufferPointer<Float>, version: Int, voiceFrames: Int) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard !muted, captureVersion == version else { return nil }
        captured += newSamples.count
        if captured - lastVoice > 9_600 { voicedFrames = 0 }
        if voiceFrames > 0 {
            voicedFrames += voiceFrames
            lastVoice = captured
        }
        if voicedFrames >= 7 {
            pending.drain(into: &samples)
            samples.append(contentsOf: newSamples)
        } else {
            pending.append(newSamples)
        }
        return captured
    }

    func setMuted(_ muted: Bool) {
        lock.lock()
        self.muted = muted
        if muted {
            pending.removeAll()
            voicedFrames = 0
        }
        captureVersion += 1
        lock.unlock()
    }

    func recentIfChanged(from offset: Int, since previousCount: Int) -> (samples: [Float], count: Int)? {
        lock.lock()
        defer { lock.unlock() }
        guard !muted, samples.count > previousCount else { return nil }
        return (Array(samples.dropFirst(offset)), samples.count)
    }

    func drain() -> [Float] {
        lock.lock()
        let copy = samples
        samples.removeAll(keepingCapacity: false)
        lock.unlock()
        return copy
    }
}

@MainActor
final class AudioRecorder {
    nonisolated static let waveformBarCount = 14

    private var engine: AVAudioEngine?
    private let sampleBuffer = SampleBuffer()
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    var onLevelsUpdate: (@Sendable ([Float], Double) -> Void)?
    var onSpectrumUpdate: (@Sendable (AudioSpectrum) -> Void)?
    var onConfigurationLost: (() -> Void)?
    private var isRecording = false
    private var wantsRecording = false
    private var selectedDeviceUID: String?
    private var restartTask: Task<Void, Never>?
    private var minVoicePower: Float = 0.00001
    private var voiceFloorMultiplier: Float = 5.0
    private nonisolated(unsafe) var configObserver: NSObjectProtocol?

    init() {}

    func setVoiceGate(minPower: Float, floorMultiplier: Float) {
        minVoicePower = minPower
        voiceFloorMultiplier = floorMultiplier
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    }

    nonisolated static var microphoneAuthorization: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    nonisolated static func requestMicrophoneAccess() async -> Bool {
        switch microphoneAuthorization {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    cont.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    static func availableInputDevices() -> [AudioInputDevice] {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize
        ) == noErr else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else { return [] }

        var results: [AudioInputDevice] = []
        for id in deviceIDs {
            var streamAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            if AudioObjectGetPropertyDataSize(id, &streamAddress, 0, nil, &streamSize) != noErr || streamSize == 0 {
                continue
            }

            let name = getStringProperty(deviceID: id, selector: kAudioObjectPropertyName) ?? "Microphone"
            let uid = getStringProperty(deviceID: id, selector: kAudioDevicePropertyDeviceUID) ?? "\(id)"
            results.append(AudioInputDevice(id: id, uid: uid, name: name))
        }
        return results
    }

    private static func getStringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfStr)
        guard status == noErr, let str = cfStr?.takeRetainedValue() else { return nil }
        return str as String
    }

    func start(deviceID: AudioDeviceID? = nil) throws {
        cancelPendingRestart()
        stopSilently()
        sampleBuffer.reset()
        selectedDeviceUID = deviceID.flatMap { Self.getStringProperty(deviceID: $0, selector: kAudioDevicePropertyDeviceUID) }
        try startEngine(deviceID: deviceID)
        wantsRecording = true
    }

    private func startEngine(deviceID: AudioDeviceID?) throws {
        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        try Self.select(deviceID, on: inputNode, failureMessage: "Could not open this mic. Choose another in Settings.")

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(
                domain: "Dictate.AudioRecorder",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "No active microphone input format available."]
            )
        }

        guard inputFormat.commonFormat == .pcmFormatFloat32,
              let monoInputFormat = AVAudioFormat(standardFormatWithSampleRate: inputFormat.sampleRate, channels: 1),
              let conv = AVAudioConverter(from: monoInputFormat, to: targetFormat) else {
            throw NSError(
                domain: "Dictate.AudioRecorder",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Failed to create audio format converter."]
            )
        }
        self.converter = conv

        Self.installAudioTap(
            on: inputNode,
            inputFormat: inputFormat,
            monoInputFormat: monoInputFormat,
            targetFormat: targetFormat,
            converter: conv,
            buffer: sampleBuffer,
            minVoicePower: minVoicePower,
            floorMultiplier: voiceFloorMultiplier,
            levelCallback: onLevelsUpdate,
            spectrumCallback: onSpectrumUpdate
        )

        audioEngine.prepare()
        try audioEngine.start()
        self.engine = audioEngine
        self.isRecording = true
        observeConfigurationChanges(for: audioEngine)
    }

    private static func select(_ deviceID: AudioDeviceID?, on inputNode: AVAudioInputNode, failureMessage: String) throws {
        guard let deviceID, let audioUnit = inputNode.audioUnit else { return }
        var devID = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &devID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: failureMessage]
            )
        }
    }

    private func observeConfigurationChanges(for audioEngine: AVAudioEngine) {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleConfigurationChange()
            }
        }
    }

    private func handleConfigurationChange() {
        guard wantsRecording else { return }
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: AudioRestartPolicy.debounce)
            guard !Task.isCancelled else { return }
            await self?.restartAfterConfigurationChange()
        }
    }

    /// Reopens the user's selected mic (or the default if it disappeared), retrying for about a second
    /// because a device that is switching profile can briefly report no usable format.
    private func restartAfterConfigurationChange() async {
        for delay in AudioRestartPolicy.attemptDelays {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard wantsRecording, !Task.isCancelled else { return }
            stopSilently()
            let devices = Self.availableInputDevices().map { (uid: $0.uid, id: $0.id) }
            let deviceID = AudioRestartPolicy.deviceToReopen(selectedUID: selectedDeviceUID, available: devices)
            do {
                try startEngine(deviceID: deviceID)
                restartTask = nil
                return
            } catch {
                continue
            }
        }
        guard wantsRecording, !Task.isCancelled else { return }
        restartTask = nil
        wantsRecording = false
        onConfigurationLost?()
    }

    private func cancelPendingRestart() {
        restartTask?.cancel()
        restartTask = nil
    }

    private final class TapScratch: @unchecked Sendable {
        var monoBuffer: AVAudioPCMBuffer?
        var convertedBuffer: AVAudioPCMBuffer?
        let meter: SpeechMeter
        var inputConsumed = false
        var lastCallbackTime: CFAbsoluteTime = 0
        var lastReportedRest = true
        var lastReportedSecond = -1
        private var channelEnergy: [Float] = []
        private var analyzedBuffers = 0
        private var lockedChannel: Int?

        init(minVoicePower: Float, floorMultiplier: Float, recordVoicedPowers: Bool = false) {
            self.meter = SpeechMeter(
                minPowerThreshold: minVoicePower,
                floorMultiplier: floorMultiplier,
                recordVoicedPowers: recordVoicedPowers
            )
        }

        func convert(
            _ pcmBuffer: AVAudioPCMBuffer,
            monoInputFormat: AVAudioFormat,
            targetFormat: AVAudioFormat,
            converter: AVAudioConverter,
            ratio: Double
        ) -> AVAudioPCMBuffer? {
            let isMono = pcmBuffer.format == monoInputFormat
            let monoDestination: AVAudioPCMBuffer? = isMono
                ? nil
                : Self.reuse(&monoBuffer, format: monoInputFormat, frameCapacity: pcmBuffer.frameLength)
            let channel = isMono ? nil : selectChannel(for: pcmBuffer)
            guard let mono = AudioRecorder.monoInput(pcmBuffer, format: monoInputFormat, into: monoDestination, channel: channel) else {
                return nil
            }
            let frameCapacity = AVAudioFrameCount(Double(pcmBuffer.frameLength) * ratio) + 64
            guard let converted = Self.reuse(&convertedBuffer, format: targetFormat, frameCapacity: frameCapacity) else {
                return nil
            }
            var error: NSError?
            inputConsumed = false
            converter.convert(to: converted, error: &error) { _, outStatus in
                if self.inputConsumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                self.inputConsumed = true
                outStatus.pointee = .haveData
                return mono
            }
            guard error == nil, converted.frameLength > 0 else { return nil }
            return converted
        }

        /// Picks the loudest channel by energy accumulated since the start, then keeps it once
        /// speech has been heard, so a multi-channel input doesn't flip between mics mid-sentence.
        private func selectChannel(for buffer: AVAudioPCMBuffer) -> Int {
            if let lockedChannel { return lockedChannel }
            let energies = AudioRecorder.channelEnergies(buffer)
            guard !energies.isEmpty else { return 0 }
            if channelEnergy.count != energies.count {
                channelEnergy = Array(repeating: 0, count: energies.count)
            }
            for index in energies.indices { channelEnergy[index] += energies[index] }
            analyzedBuffers += 1
            let best = AudioRecorder.loudestChannel(channelEnergy)
            if analyzedBuffers >= 24, channelEnergy[best] > 0.5 {
                lockedChannel = best
            }
            return best
        }

        private static func reuse(
            _ buffer: inout AVAudioPCMBuffer?,
            format: AVAudioFormat,
            frameCapacity: AVAudioFrameCount
        ) -> AVAudioPCMBuffer? {
            if let existing = buffer, existing.frameCapacity >= frameCapacity {
                existing.frameLength = 0
                return existing
            }
            guard let created = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity) else {
                return nil
            }
            buffer = created
            return created
        }
    }

    private nonisolated static func installAudioTap(
        on inputNode: AVAudioInputNode,
        inputFormat: AVAudioFormat,
        monoInputFormat: AVAudioFormat,
        targetFormat: AVAudioFormat,
        converter: AVAudioConverter,
        buffer: SampleBuffer,
        minVoicePower: Float,
        floorMultiplier: Float,
        levelCallback: (@Sendable ([Float], Double) -> Void)?,
        spectrumCallback: (@Sendable (AudioSpectrum) -> Void)?
    ) {
        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let scratch = TapScratch(minVoicePower: minVoicePower, floorMultiplier: floorMultiplier)

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { pcmBuffer, _ in
            guard let captureVersion = buffer.activeCaptureVersion() else { return }
            if let converted = scratch.convert(
                pcmBuffer, monoInputFormat: monoInputFormat, targetFormat: targetFormat, converter: converter, ratio: ratio
            ), let channelData = converted.floatChannelData?[0] {
                let count = Int(converted.frameLength)
                let ptr = UnsafeBufferPointer(start: channelData, count: count)
                let before = scratch.meter.voicedFrames
                let levels = scratch.meter.levels(in: ptr)
                let frames = scratch.meter.voicedFrames - before
                guard let total = buffer.append(ptr, version: captureVersion, voiceFrames: frames) else { return }
                let duration = Double(total) / targetFormat.sampleRate
                let now = CFAbsoluteTimeGetCurrent()
                let isRest = (levels == SpeechMeter.rest)
                let wholeSecond = Int(duration)
                let shouldEmit: Bool = {
                    if !isRest && scratch.lastReportedRest { return true }
                    if isRest && !scratch.lastReportedRest { return true }
                    if wholeSecond != scratch.lastReportedSecond { return true }
                    let minInterval = isRest ? 0.25 : 0.033
                    return (now - scratch.lastCallbackTime) >= minInterval
                }()
                if shouldEmit {
                    scratch.lastCallbackTime = now
                    scratch.lastReportedRest = isRest
                    scratch.lastReportedSecond = wholeSecond
                    spectrumCallback?(scratch.meter.spectrum)
                    levelCallback?(levels, duration)
                }
            }
        }
    }

    nonisolated static func channelEnergies(_ input: AVAudioPCMBuffer) -> [Float] {
        guard let inputChannels = input.floatChannelData else { return [] }
        let frameCount = Int(input.frameLength)
        let stride = input.stride
        return (0..<Int(input.format.channelCount)).map { channel in
            let samples = input.format.isInterleaved ? inputChannels[0] + channel : inputChannels[channel]
            var energy: Float = 0
            for frame in 0..<frameCount {
                let sample = samples[frame * stride]
                energy += sample * sample
            }
            return energy
        }
    }

    nonisolated static func loudestChannel(_ energies: [Float]) -> Int {
        var best = 0
        for index in energies.indices where energies[index] > energies[best] {
            best = index
        }
        return best
    }

    /// Copies one channel of `input` into a mono buffer: `channel` if given, otherwise the loudest in this buffer.
    nonisolated static func monoInput(
        _ input: AVAudioPCMBuffer,
        format: AVAudioFormat,
        into reusableBuffer: AVAudioPCMBuffer? = nil,
        channel: Int? = nil
    ) -> AVAudioPCMBuffer? {
        if input.format == format { return input }
        guard let inputChannels = input.floatChannelData,
              let mono = (reusableBuffer.flatMap { $0.frameCapacity >= input.frameLength ? $0 : nil })
                ?? AVAudioPCMBuffer(pcmFormat: format, frameCapacity: input.frameLength),
              let output = mono.floatChannelData?[0] else { return nil }

        let frameCount = Int(input.frameLength)
        let stride = input.stride
        let channelCount = Int(input.format.channelCount)
        let chosen = channel.flatMap { (0..<channelCount).contains($0) ? $0 : nil }
            ?? loudestChannel(channelEnergies(input))
        let strongestChannel = input.format.isInterleaved ? inputChannels[0] + chosen : inputChannels[chosen]

        mono.frameLength = input.frameLength
        if stride == 1 {
            output.update(from: strongestChannel, count: frameCount)
        } else {
            for frame in 0..<frameCount {
                output[frame] = strongestChannel[frame * stride]
            }
        }
        return mono
    }

    func stop() -> [Float] {
        wantsRecording = false
        cancelPendingRestart()
        stopSilently()
        return sampleBuffer.drain()
    }

    func previewSamples(from offset: Int, since count: Int) -> (samples: [Float], count: Int)? {
        sampleBuffer.recentIfChanged(from: offset, since: count)
    }

    func setMuted(_ muted: Bool) {
        sampleBuffer.setMuted(muted)
    }

    func cancel() {
        wantsRecording = false
        cancelPendingRestart()
        stopSilently()
        sampleBuffer.reset()
    }

    static func calibrateVoice(
        deviceID: AudioDeviceID? = nil,
        duration: Duration = .seconds(3),
        onProgress: @escaping @Sendable (Double, Float) -> Void
    ) async throws -> Double? {
        let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        )!
        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        try select(deviceID, on: inputNode, failureMessage: "Could not open this mic for calibration.")

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              inputFormat.commonFormat == .pcmFormatFloat32,
              let monoInputFormat = AVAudioFormat(standardFormatWithSampleRate: inputFormat.sampleRate, channels: 1),
              let conv = AVAudioConverter(from: monoInputFormat, to: targetFormat) else {
            throw NSError(
                domain: "Dictate.AudioRecorder",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Microphone input format unavailable for calibration."]
            )
        }

        final class CalibrationCollector: @unchecked Sendable {
            private let lock = NSLock()
            var latestLevel: Float = 0
            func updateLevel(_ level: Float) {
                lock.lock(); latestLevel = level; lock.unlock()
            }
            func currentLevel() -> Float {
                lock.lock(); defer { lock.unlock() }; return latestLevel
            }
        }

        let scratch = TapScratch(minVoicePower: 1e-6, floorMultiplier: 3.0, recordVoicedPowers: true)
        let collector = CalibrationCollector()
        let ratio = targetFormat.sampleRate / inputFormat.sampleRate

        installCalibrationTap(
            on: inputNode,
            inputFormat: inputFormat,
            monoInputFormat: monoInputFormat,
            targetFormat: targetFormat,
            converter: conv,
            ratio: ratio,
            scratch: scratch,
            onLevel: { level in collector.updateLevel(level) }
        )

        audioEngine.prepare()
        try audioEngine.start()
        defer {
            inputNode.removeTap(onBus: 0)
            audioEngine.stop()
        }

        let totalSeconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        let start = ContinuousClock.now
        while !Task.isCancelled {
            let elapsedDuration = start.duration(to: .now)
            let elapsed = Double(elapsedDuration.components.seconds) + Double(elapsedDuration.components.attoseconds) / 1e18
            let progress = min(1.0, elapsed / max(0.2, totalSeconds))
            onProgress(progress, collector.currentLevel())
            if elapsed >= totalSeconds { break }
            try? await Task.sleep(for: .milliseconds(45))
        }
        try Task.checkCancellation()
        return MicProximityMode.calibratedVoiceDB(fromVoicedPowers: scratch.meter.voicedFramePowers)
    }

    private nonisolated static func installCalibrationTap(
        on inputNode: AVAudioInputNode,
        inputFormat: AVAudioFormat,
        monoInputFormat: AVAudioFormat,
        targetFormat: AVAudioFormat,
        converter: AVAudioConverter,
        ratio: Double,
        scratch: TapScratch,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { pcmBuffer, _ in
            if let converted = scratch.convert(
                pcmBuffer, monoInputFormat: monoInputFormat, targetFormat: targetFormat, converter: converter, ratio: ratio
            ), let channelData = converted.floatChannelData?[0] {
                let ptr = UnsafeBufferPointer(start: channelData, count: Int(converted.frameLength))
                let levels = scratch.meter.levels(in: ptr)
                onLevel(levels.last ?? 0)
            }
        }
    }

    private func stopSilently() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        converter = nil
        isRecording = false
    }
}
