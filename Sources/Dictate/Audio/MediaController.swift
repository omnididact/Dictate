import Foundation

@MainActor
final class MediaController {
    private typealias GetPlayingFn = @convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void
    private typealias GetPIDFn = @convention(c) (DispatchQueue, @escaping @convention(block) (Int32) -> Void) -> Void
    private typealias SendCommandFn = @convention(c) (UInt32, CFDictionary?) -> Bool

    private static let kMRPlay: UInt32 = 0
    private static let kMRPause: UInt32 = 1
    /// MediaRemote is restricted for third-party apps since macOS 15.4 and may never answer.
    private static let answerTimeout: Duration = .milliseconds(300)

    private let getPlaying: GetPlayingFn?
    private let getPlayingPID: GetPIDFn?
    private let sendCommand: SendCommandFn?
    private var pausedByDictate = false
    private var pausedPID: Int32?
    private var resumeCheck: (token: Int, pid: Int32)?
    private var sessionToken = 0

    init() {
        if let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY) {
            getPlaying = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying")
                .map { unsafeBitCast($0, to: GetPlayingFn.self) }
            getPlayingPID = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationPID")
                .map { unsafeBitCast($0, to: GetPIDFn.self) }
            sendCommand = dlsym(handle, "MRMediaRemoteSendCommand")
                .map { unsafeBitCast($0, to: SendCommandFn.self) }
        } else {
            getPlaying = nil
            getPlayingPID = nil
            sendCommand = nil
        }
    }

    func pauseIfPlaying() {
        guard let getPlaying, let sendCommand else { return }
        sessionToken += 1
        if let check = resumeCheck {
            // Still deciding whether to resume the last pause: the media is ours and stays paused.
            resumeCheck = nil
            pausedByDictate = true
            pausedPID = check.pid
            return
        }
        let token = sessionToken
        pausedByDictate = false
        pausedPID = nil
        getPlaying(.main) { [weak self] isPlaying in
            MainActor.assumeIsolated {
                guard let self, self.sessionToken == token, isPlaying else { return }
                if sendCommand(Self.kMRPause, nil) {
                    self.pausedByDictate = true
                    self.recordPausedPID(token: token)
                }
            }
        }
        Task { [weak self] in
            try? await Task.sleep(for: Self.answerTimeout)
            guard let self, self.sessionToken == token, !self.pausedByDictate else { return }
            // No answer in time: ignore a late one so media never pauses after dictation has moved on.
            self.sessionToken += 1
        }
    }

    func resumeIfPaused() {
        sessionToken += 1
        resumeCheck = nil
        guard pausedByDictate, let sendCommand else { return }
        pausedByDictate = false
        let expectedPID = pausedPID
        pausedPID = nil
        guard let expectedPID, let getPlayingPID else {
            _ = sendCommand(Self.kMRPlay, nil)
            return
        }
        let token = sessionToken
        resumeCheck = (token, expectedPID)
        getPlayingPID(.main) { [weak self] pid in
            MainActor.assumeIsolated {
                guard let self, self.resumeCheck?.token == token else { return }
                self.resumeCheck = nil
                // Another app took over Now Playing while we were dictating: don't start it.
                if pid == expectedPID { _ = sendCommand(Self.kMRPlay, nil) }
            }
        }
        Task { [weak self] in
            try? await Task.sleep(for: Self.answerTimeout)
            guard let self, self.resumeCheck?.token == token else { return }
            self.resumeCheck = nil
            _ = self.sendCommand?(Self.kMRPlay, nil)
        }
    }

    private func recordPausedPID(token: Int) {
        guard let getPlayingPID else { return }
        getPlayingPID(.main) { [weak self] pid in
            MainActor.assumeIsolated {
                guard let self, self.sessionToken == token, pid > 0 else { return }
                self.pausedPID = pid
            }
        }
    }
}
