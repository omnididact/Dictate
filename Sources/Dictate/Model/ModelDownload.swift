import CryptoKit
import Foundation
import ParakeetCore

enum ModelDownload {
    struct File: Sendable {
        let path: String
        let size: Int64
        let sha256: String?
    }

    enum Failure: LocalizedError {
        case http(Int, String)
        case corrupt(String)

        var errorDescription: String? {
            switch self {
            case .http(let status, let path): "The server answered \(status) for \(path)."
            case .corrupt(let path): "\(path) did not match its checksum and will be downloaded again."
            }
        }
    }

    static let totalBytes = files.reduce(0) { $0 + $1.size }

    static let dictateRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Dictate/Models", isDirectory: true)

    static var modelsRoot: URL {
        let legacy = ParakeetEngine.defaultModelsRoot
        let name = ParakeetModel.v2.directoryName
        if !isComplete(dictateRoot.appendingPathComponent(name)), isComplete(legacy.appendingPathComponent(name)) {
            return legacy
        }
        return dictateRoot
    }

    static func isComplete(_ directory: URL) -> Bool {
        files.allSatisfy { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.path).path) }
    }

    static func run(into directory: URL, progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let staging = directory.appendingPathExtension("partial")
        var done: Int64 = 0
        for file in files {
            let destination = staging.appendingPathComponent(file.path)
            if !fm.fileExists(atPath: destination.path) {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                let part = destination.appendingPathExtension("part")
                let base = done
                try await fetch(file, to: part) { written in await progress(Double(base + written) / Double(totalBytes)) }
                try verify(file, at: part)
                try fm.moveItem(at: part, to: destination)
            }
            done += file.size
            await progress(Double(done) / Double(totalBytes))
        }
        if fm.fileExists(atPath: directory.path) { try fm.removeItem(at: directory) }
        try fm.moveItem(at: staging, to: directory)
    }

    private static func fetch(_ file: File, to part: URL, progress: @Sendable (Int64) async -> Void) async throws {
        if !FileManager.default.fileExists(atPath: part.path) {
            FileManager.default.createFile(atPath: part.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        var written = Int64(try handle.seekToEnd())
        guard written < file.size else { return }

        let url = URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file.path)")!
        var request = URLRequest(url: url)
        if written > 0 { request.setValue("bytes=\(written)-", forHTTPHeaderField: "Range") }
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 200, written > 0 {
            try handle.truncate(atOffset: 0)
            written = 0
        }
        guard status == 200 || status == 206 else { throw Failure.http(status, file.path) }

        let chunkSize = 1 << 20
        var buffer = Data(capacity: chunkSize)
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count == chunkSize {
                try handle.write(contentsOf: buffer)
                written += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                await progress(written)
            }
        }
        try handle.write(contentsOf: buffer)
        await progress(written + Int64(buffer.count))
    }

    private static func verify(_ file: File, at url: URL) throws {
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        var matches = size == file.size
        if matches, let expected = file.sha256 {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
            matches = hasher.finalize().map { String(format: "%02x", $0) }.joined() == expected
        }
        if !matches {
            try? FileManager.default.removeItem(at: url)
            throw Failure.corrupt(file.path)
        }
    }
}
