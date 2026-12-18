import Foundation
import ParakeetCore
import Testing
@testable import Dictate

@Suite struct ModelDownloadTests {
    @Test func completeOnlyWhenEveryManifestFileExists() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        for file in ModelDownload.files.dropLast() {
            let url = directory.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        #expect(!ModelDownload.isComplete(directory))
        FileManager.default.createFile(atPath: directory.appendingPathComponent(ModelDownload.files.last!.path).path, contents: nil)
        #expect(ModelDownload.isComplete(directory))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DICTATE_DOWNLOAD_INTO"] != nil))
    func downloadsAWorkingModel() async throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DICTATE_DOWNLOAD_INTO"]!)
        let directory = root.appendingPathComponent(ParakeetModel.v2.directoryName)
        let start = Date()
        nonisolated(unsafe) var first: Double?
        try await ModelDownload.run(into: directory) { progress in
            if first == nil { first = progress; print("first progress \(progress)") }
        }
        let seconds = Date().timeIntervalSince(start)
        print("downloaded in \(Int(seconds)) s, \(Int(Double(ModelDownload.totalBytes) / 1_000_000 / seconds)) MB/s")
        #expect(ModelDownload.isComplete(directory))

        let engine = ParakeetEngine(modelsRoot: root)
        try await engine.warmUp()
        #expect(await engine.isLoaded)
    }
}
