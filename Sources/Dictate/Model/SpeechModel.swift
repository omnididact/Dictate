import Foundation
import Observation
import OSLog
import ParakeetCore

/// The one owner of the speech model: its files, whether it is in memory and who is using it.
/// The transcriber is private, so transcribing takes a `Use`, and the model stays loaded while one is out.
@Observable
@MainActor
final class SpeechModel {
    /// A claim on the model. Nothing unloads it until every claim is released.
    @MainActor
    final class Use {
        private let model: SpeechModel
        private var released = false

        fileprivate init(model: SpeechModel) {
            self.model = model
            model.uses += 1
            model.cancelIdleUnload()
        }

        func release() {
            guard !released else { return }
            released = true
            model.uses -= 1
            model.scheduleIdleUnloadIfNeeded()
        }

        var isReady: Bool { model.isReady }

        /// Loads an unloaded model and waits for it; a nil timeout waits as long as it takes.
        func waitUntilReady(timeout: Duration?) async throws {
            if model.state == .standby { model.warmUp() }
            let (events, event) = AsyncStream<Bool>.makeStream()
            let expiry = timeout.map { timeout in
                Task { [clock = model.clock] in
                    try await clock.sleep(for: timeout, tolerance: .zero)
                    event.yield(true)
                }
            }
            defer { expiry?.cancel() }
            var next = events.makeAsyncIterator()
            while let warmUp = model.warmUpTask {
                Task {
                    await warmUp.value
                    event.yield(false)
                }
                // Cancelling the waiting task ends the stream, so this returns at once.
                let timedOut = await next.next()
                try Task.checkCancellation()
                if timedOut == true, model.warmUpTask != nil { throw DictationSession.Failure.modelLoadTimedOut }
            }
            try Task.checkCancellation()
            guard model.state == .ready else { throw DictationSession.Failure.modelUnavailable }
        }

        func transcribe(samples: [Float]) async throws -> TranscriptionResult {
            try await model.transcriber.transcribe(samples: samples)
        }
    }

    typealias Download = @Sendable (URL, @escaping @MainActor @Sendable (Double) -> Void) async throws -> Void

    var status: ModelStatus {
        if let downloadProgress { return .downloading(downloadProgress) }
        if let downloadError { return .error(downloadError) }
        return state
    }
    var isReady: Bool { state == .ready }
    var path: String { directory?.path ?? "" }
    var isMissing: Bool { directory.map { !ModelDownload.isComplete($0) } ?? false }
    /// True when the model files are all present but the model failed to load, so they may be damaged.
    var canRedownload: Bool {
        guard downloadProgress == nil, case .error = state else { return false }
        return !isMissing
    }
    var downloadProgress: Double?
    var downloadError: String?

    /// nil keeps the model loaded.
    var idleUnloadDelay: Duration? {
        didSet {
            guard idleUnloadDelay != oldValue else { return }
            if idleUnloadDelay == nil {
                cancelIdleUnload()
            } else {
                scheduleIdleUnloadIfNeeded()
            }
        }
    }
    /// Memory pressure leaves the model loaded while this is true; the idle timer ignores it.
    @ObservationIgnored var spareUnderPressure: () -> Bool = { false }

    /// What is in memory. Never `.downloading`.
    private var state: ModelStatus = .loading
    @ObservationIgnored private var uses = 0
    @ObservationIgnored private var unloading: Task<Void, Never>?
    @ObservationIgnored private var warmUpTask: Task<Void, Never>?
    @ObservationIgnored private var idleUnloadTask: Task<Void, Never>?
    @ObservationIgnored private var memoryPressure: MemoryPressureMonitor?
    private let transcriber: any DictationTranscriber
    private let directory: URL?
    private let clock: any Clock<Duration>
    private let download: Download
    private let logger = Logger(subsystem: "io.github.omnididact.Dictate", category: "SpeechModel")

    init(
        transcriber: any DictationTranscriber,
        directory: URL?,
        idleUnloadDelay: Duration?,
        clock: any Clock<Duration> = ContinuousClock(),
        download: @escaping Download = { try await ModelDownload.run(into: $0, progress: $1) }
    ) {
        self.transcriber = transcriber
        self.directory = directory
        self.idleUnloadDelay = idleUnloadDelay
        self.clock = clock
        self.download = download
        self.memoryPressure = MemoryPressureMonitor { [weak self] in
            self?.handleMemoryPressure()
        }
    }

    func use() -> Use { Use(model: self) }

    /// Downloads the model if any of its files are missing, then loads it.
    func load() {
        guard isMissing, let directory else { return warmUp() }
        downloadFiles(into: directory) { [weak self] in self?.warmUp() }
    }

    /// Loads whatever files are there.
    func warmUp() {
        cancelIdleUnload()
        guard warmUpTask == nil else { return }
        state = .loading
        warmUpTask = Task {
            await unloading?.value
            do {
                try await transcriber.warmUp()
                warmUpTask = nil
                state = .ready
                scheduleIdleUnloadIfNeeded()
            } catch {
                warmUpTask = nil
                state = .error(error.localizedDescription)
            }
        }
    }

    /// Starts loading an unloaded model early, e.g. when the dictation key goes down.
    func prewarm() {
        guard state == .standby else { return }
        warmUp()
    }

    /// The fix for `.error`: fetch the files again if they look damaged, otherwise load again.
    func retry() {
        if canRedownload { redownload() } else { load() }
    }

    /// Moves the current model folder aside, downloads a fresh copy, and loads it.
    /// The old folder is deleted once the new one is in place.
    private func redownload() {
        guard downloadProgress == nil, uses == 0, let directory else { return }
        let fm = FileManager.default
        let aside = directory.appendingPathExtension("damaged")
        try? fm.removeItem(at: aside)
        if fm.fileExists(atPath: directory.path) {
            do {
                try fm.moveItem(at: directory, to: aside)
            } catch {
                downloadError = "Couldn’t replace the model. \(error.localizedDescription)"
                return
            }
        }
        downloadFiles(into: directory) { [weak self] in
            try? FileManager.default.removeItem(at: aside)
            self?.reload()
        }
    }

    private func downloadFiles(into directory: URL, onSuccess: @escaping @MainActor () -> Void) {
        guard downloadProgress == nil else { return }
        downloadError = nil
        downloadProgress = 0
        Task {
            do {
                try await download(directory) { [weak self] progress in
                    guard let self, (progress * 1000).rounded() != ((downloadProgress ?? 0) * 1000).rounded() else { return }
                    downloadProgress = progress
                }
                downloadProgress = nil
                onSuccess()
            } catch {
                downloadProgress = nil
                downloadError = "Model download failed. \(error.localizedDescription)"
            }
        }
    }

    /// Unloads the model and loads it again, after its files were replaced.
    private func reload() {
        guard uses == 0, warmUpTask == nil, unloading == nil else { return }
        cancelIdleUnload()
        state = .loading
        unloading = Task {
            await transcriber.unload()
            unloading = nil
            warmUp()
        }
    }

    private func cancelIdleUnload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
    }

    private func scheduleIdleUnloadIfNeeded() {
        cancelIdleUnload()
        guard let delay = idleUnloadDelay, state == .ready, uses == 0, warmUpTask == nil else { return }
        idleUnloadTask = Task { [weak self, clock] in
            try? await clock.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            await self.unloadIfIdle()
        }
    }

    /// Unloads only while nothing is using or loading the model. A warm-up that starts later waits
    /// for this unload to finish first, so a stale unload can never empty a freshly loaded model.
    private func unloadIfIdle() async {
        guard uses == 0, state == .ready, warmUpTask == nil, unloading == nil else { return }
        idleUnloadTask = nil
        state = .standby
        let unload = Task { await transcriber.unload() }
        unloading = unload
        await unload.value
        unloading = nil
        logger.info("Unloaded Parakeet models while idle")
    }

    /// Frees the model only when the system is critically short of memory, and only for people who
    /// opted into unloading. Routine pressure warnings are common on a busy Mac and would make the
    /// next dictation wait for a reload.
    func handleMemoryPressure() {
        guard idleUnloadDelay != nil, uses == 0, !spareUnderPressure() else { return }
        cancelIdleUnload()
        Task { [weak self] in await self?.unloadIfIdle() }
    }
}

/// Calls `handler` on the main actor when the system reports critical memory pressure.
private final class MemoryPressureMonitor {
    private let source: DispatchSourceMemoryPressure

    init(handler: @escaping @MainActor @Sendable () -> Void) {
        source = DispatchSource.makeMemoryPressureSource(eventMask: .critical, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { handler() }
        }
        source.resume()
    }

    deinit {
        source.cancel()
    }
}
