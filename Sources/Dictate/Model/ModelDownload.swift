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

    /// What to do with a response to a request that may have asked to resume at `written` bytes.
    enum ResumeDecision: Equatable {
        /// The body continues the partial file.
        case append
        /// The body is the whole file; drop what was written.
        case replace
        /// The server answered with a different range; ask again for the whole file.
        case restart
        case fail
    }

    static func resumeDecision(status: Int, contentRange: String?, written: Int64) -> ResumeDecision {
        switch status {
        case 200:
            return written > 0 ? .replace : .append
        case 206:
            guard written > 0 else { return .restart }
            return contentRangeStart(contentRange) == written ? .append : .restart
        case 416:
            return written > 0 ? .restart : .fail
        default:
            return .fail
        }
    }

    /// The first byte of a `Content-Range: bytes START-END/TOTAL` header.
    static func contentRangeStart(_ header: String?) -> Int64? {
        guard let header = header?.trimmingCharacters(in: .whitespaces).lowercased(),
              header.hasPrefix("bytes ") else { return nil }
        let range = header.dropFirst("bytes ".count)
        guard let dash = range.firstIndex(of: "-") else { return nil }
        return Int64(range[..<dash].trimmingCharacters(in: .whitespaces))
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
        for _ in 0..<2 {
            var request = URLRequest(url: url)
            if written > 0 { request.setValue("bytes=\(written)-", forHTTPHeaderField: "Range") }
            let download = ChunkedDownload(request: request)
            var decided = false
            var restart = false
            for try await event in download.events {
                switch event {
                case .response(let status, let contentRange):
                    switch resumeDecision(status: status, contentRange: contentRange, written: written) {
                    case .append:
                        break
                    case .replace:
                        try handle.truncate(atOffset: 0)
                        written = 0
                    case .restart:
                        restart = true
                    case .fail:
                        download.cancel()
                        throw Failure.http(status, file.path)
                    }
                    decided = true
                case .data(let data):
                    guard decided, !restart else { continue }
                    try handle.write(contentsOf: data)
                    written += Int64(data.count)
                    await progress(written)
                }
                if restart {
                    download.cancel()
                    break
                }
            }
            guard restart else { return }
            try handle.truncate(atOffset: 0)
            written = 0
        }
        throw Failure.http(206, file.path)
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

/// Streams one HTTP request in the chunks URLSession delivers (typically tens of kilobytes),
/// instead of handing over the body one byte at a time.
private final class ChunkedDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case response(status: Int, contentRange: String?)
        case data(Data)
    }

    let events: AsyncThrowingStream<Event, Error>
    private let continuation: AsyncThrowingStream<Event, Error>.Continuation
    private var session: URLSession?
    private var task: URLSessionDataTask?
    // Delegate callbacks arrive on the session's serial delegate queue.
    private var sentResponse = false

    init(request: URLRequest) {
        let (stream, continuation) = AsyncThrowingStream<Event, Error>.makeStream()
        self.events = stream
        self.continuation = continuation
        super.init()
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        let task = session.dataTask(with: request)
        self.session = session
        self.task = task
        continuation.onTermination = { [weak self] _ in self?.cancel() }
        task.resume()
    }

    func cancel() {
        task?.cancel()
        session?.invalidateAndCancel()
    }

    private func sendResponse(of task: URLSessionTask) {
        guard !sentResponse else { return }
        sentResponse = true
        let http = task.response as? HTTPURLResponse
        continuation.yield(.response(
            status: http?.statusCode ?? 0,
            contentRange: http?.value(forHTTPHeaderField: "Content-Range")
        ))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        sendResponse(of: dataTask)
        continuation.yield(.data(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            continuation.finish(throwing: error)
        } else {
            sendResponse(of: task)
            continuation.finish()
        }
        session.finishTasksAndInvalidate()
    }
}
