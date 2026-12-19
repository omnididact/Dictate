import Foundation

actor PromptWorker {
    static let shared = PromptWorker()
    private var ready: Worker?
    private var expiry: Task<Void, Never>?
    private static let shutdownLock = NSLock()
    private nonisolated(unsafe) static var activeProcesses: [ObjectIdentifier: Process] = [:]

    nonisolated static func terminateAllSubprocesses() {
        shutdownLock.lock()
        let procs = Array(activeProcesses.values)
        activeProcesses.removeAll()
        shutdownLock.unlock()
        for proc in procs where proc.isRunning {
            proc.terminate()
        }
    }

    private nonisolated static func track(_ process: Process) {
        shutdownLock.lock()
        activeProcesses[ObjectIdentifier(process)] = process
        shutdownLock.unlock()
    }

    private nonisolated static func untrack(_ process: Process) {
        shutdownLock.lock()
        activeProcesses.removeValue(forKey: ObjectIdentifier(process))
        shutdownLock.unlock()
    }

    func prepare(executable: URL, arguments: [String]) {
        if ready?.matches(executable, arguments) == true { return }
        discard()
        ready = try? Worker(executable: executable, arguments: arguments)
        expiry = Task {
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { discard() }
        }
    }

    func discard() {
        expiry?.cancel()
        expiry = nil
        ready = nil
    }

    func send(executable: URL, arguments: [String], input: String, provider: PromptProvider,
              timeout: Duration) async throws -> Data {
        try Task.checkCancellation()
        let process: Worker
        if let ready, ready.matches(executable, arguments) {
            process = ready
            discard()
        } else {
            discard()
            do { process = try Worker(executable: executable, arguments: arguments) }
            catch { throw PromptError.failed(provider) }
        }
        let deadline = ContinuousClock.now + timeout
        try Task.checkCancellation()
        var data = Data(input.utf8)
        while !data.isEmpty {
            try Task.checkCancellation()
            let written = data.withUnsafeBytes { Darwin.send(process.writer, $0.baseAddress, $0.count, MSG_DONTWAIT) }
            if written > 0 {
                data.removeFirst(written)
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                guard ContinuousClock.now < deadline else { throw PromptError.timeout }
                try await Task.sleep(for: .milliseconds(10))
            } else { throw PromptError.failed(provider) }
        }
        shutdown(process.writer, SHUT_WR)
        while process.child.isRunning {
            guard ContinuousClock.now < deadline else { throw PromptError.timeout }
            try await Task.sleep(for: .milliseconds(30))
        }
        try Task.checkCancellation()
        try process.output.seek(toOffset: 0)
        let outputData = try process.output.read(upToCount: 256_000) ?? Data()
        guard process.child.terminationStatus == 0 else {
            if provider == .claude, let message = PromptEnhancer.claudeErrorMessage(from: outputData) {
                throw PromptError.providerMessage(provider, message)
            }
            try? process.errors.seek(toOffset: 0)
            if let errorData = try? process.errors.readToEnd(),
               let message = PromptError.summary(ofStandardError: errorData) {
                throw PromptError.providerMessage(provider, message)
            }
            throw PromptError.failed(provider)
        }
        return outputData
    }

    private final class Worker {
        let child = Process()
        let folder: URL
        let writer: Int32
        let output: FileHandle
        let errors: FileHandle

        init(executable: URL, arguments: [String]) throws {
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("Dictate-\(UUID())", isDirectory: true)
            folder = dir
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var sockets: [Int32] = [-1, -1]
            do {
                let url = dir.appendingPathComponent("output")
                try Data().write(to: url)
                output = try FileHandle(forUpdating: url)
                try fm.removeItem(at: url)
                let errorsURL = dir.appendingPathComponent("errors")
                try Data().write(to: errorsURL)
                errors = try FileHandle(forUpdating: errorsURL)
                try fm.removeItem(at: errorsURL)
                guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { throw CocoaError(.fileWriteUnknown) }
                writer = sockets[1]
                let reader = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
                defer { try? reader.close() }
                var yes: Int32 = 1
                guard setsockopt(writer, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4) == 0 else { throw CocoaError(.fileWriteUnknown) }
                child.executableURL = executable
                child.arguments = arguments
                child.currentDirectoryURL = dir
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = CLIEnvironment.childPATH(for: executable, searchPaths: PromptProvider.searchPaths)
                env["PWD"] = dir.path
                child.environment = env
                child.standardInput = reader
                child.standardOutput = output
                child.standardError = errors
                try child.run()
                PromptWorker.track(child)
            } catch {
                if sockets[1] != -1 { close(sockets[1]) }
                try? fm.removeItem(at: dir)
                throw error
            }
        }

        func matches(_ executable: URL, _ arguments: [String]) -> Bool {
            child.isRunning && child.executableURL == executable && child.arguments == arguments
        }

        deinit {
            PromptWorker.untrack(child)
            if child.isRunning { child.terminate() }
            close(writer)
            try? output.close()
            try? errors.close()
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
