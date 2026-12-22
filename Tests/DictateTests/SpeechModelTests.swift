import Foundation
import ParakeetCore
import Testing
@testable import Dictate

/// Repair of a damaged model. Temp directories and a fake download only; the real model is never touched.
@Suite @MainActor struct SpeechModelTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var directory: URL { root.appendingPathComponent("model", isDirectory: true) }
    private var aside: URL { directory.appendingPathExtension("damaged") }

    @Test func aDamagedModelIsDownloadedAgainAndReloaded() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeModel(to: directory, contents: "damaged")
        let transcriber = FileTranscriber(directory: directory)
        let started = Wakeup()
        let finish = Wakeup()
        let model = SpeechModel(transcriber: transcriber, directory: directory, idleUnloadDelay: nil) { directory, progress in
            await progress(0.5)
            started.fire()
            await finish.wait()
            try Self.writeModel(to: directory, contents: "good")
        }
        model.load()
        await waitUntil { model.canRedownload }
        #expect(model.status == .error(ParakeetError.modelNotLoaded.localizedDescription))

        model.retry()
        await started.wait()
        #expect(model.status == .downloading(0.5))
        #expect(FileManager.default.fileExists(atPath: aside.path))
        finish.fire()

        await waitUntil { model.status == .ready }
        #expect(!FileManager.default.fileExists(atPath: aside.path))
        #expect(await transcriber.unloads == 1)
    }

    @Test func aFailedRedownloadCanBeRetried() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeModel(to: directory, contents: "damaged")
        let attempts = root.appendingPathComponent("first-attempt-failed")
        let model = SpeechModel(transcriber: FileTranscriber(directory: directory), directory: directory,
                                idleUnloadDelay: nil) { directory, _ in
            guard FileManager.default.fileExists(atPath: attempts.path) else {
                FileManager.default.createFile(atPath: attempts.path, contents: nil)
                throw URLError(.notConnectedToInternet)
            }
            try Self.writeModel(to: directory, contents: "good")
        }
        model.load()
        await waitUntil { model.canRedownload }

        model.retry()
        await waitUntil { model.downloadError != nil }
        #expect(model.downloadError?.hasPrefix("Model download failed.") == true)
        #expect(model.isMissing)
        #expect(!model.canRedownload)

        model.retry()
        await waitUntil { model.status == .ready }
        #expect(model.downloadError == nil)
    }

    @Test func aModelInUseIsNotReplaced() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeModel(to: directory, contents: "damaged")
        let model = SpeechModel(transcriber: FileTranscriber(directory: directory), directory: directory,
                                idleUnloadDelay: nil) { _, _ in Issue.record("Downloaded while in use") }
        model.load()
        await waitUntil { model.canRedownload }

        let use = model.use()
        model.retry()
        #expect(!model.isMissing)
        #expect(!FileManager.default.fileExists(atPath: aside.path))
        use.release()
    }

    private nonisolated static func writeModel(to directory: URL, contents: String) throws {
        for file in ModelDownload.files {
            let url = directory.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
        }
    }
}

/// Fails to load while the files on disk are damaged.
private actor FileTranscriber: DictationTranscriber {
    private let directory: URL
    private(set) var unloads = 0

    init(directory: URL) { self.directory = directory }

    func warmUp() async throws {
        let file = directory.appendingPathComponent(ModelDownload.files[0].path)
        guard try String(contentsOf: file, encoding: .utf8) == "good" else { throw ParakeetError.modelNotLoaded }
    }
    func unload() async { unloads += 1 }
    func transcribe(samples: [Float]) async throws -> TranscriptionResult { throw ParakeetError.modelNotLoaded }
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct SpeechModelWaitTests {
    @Test func waitingForASlowLoadTimesOutOnTheInjectedClock() async {
        let clock = ManualClock()
        let finish = Wakeup()
        let model = SpeechModel(transcriber: SlowTranscriber(finish: finish), directory: nil,
                                idleUnloadDelay: nil, clock: clock)
        model.warmUp()
        let use = model.use()
        defer { use.release() }
        let waiting = Task { try await use.waitUntilReady(timeout: .seconds(20)) }
        await clock.waitForSleepers(timeouts: true)
        clock.advance(by: .seconds(20))
        await #expect(throws: DictationSession.Failure.modelLoadTimedOut) { try await waiting.value }

        let cancelled = Task { try await use.waitUntilReady(timeout: nil) }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }

        finish.fire()
        await #expect(throws: Never.self) { try await use.waitUntilReady(timeout: .seconds(20)) }
    }
}

private struct SlowTranscriber: DictationTranscriber {
    let finish: Wakeup
    func warmUp() async throws { await finish.wait() }
    func unload() async {}
    func transcribe(samples: [Float]) async throws -> TranscriptionResult { throw ParakeetError.modelNotLoaded }
}
