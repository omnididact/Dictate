import Foundation

@MainActor
final class MediaController {
    private typealias GetPlayingFn = @convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void
    private typealias SendCommandFn = @convention(c) (UInt32, CFDictionary?) -> Bool

    private static let kMRPlay: UInt32 = 0
    private static let kMRPause: UInt32 = 1

    private let getPlaying: GetPlayingFn?
    private let sendCommand: SendCommandFn?
    private var pausedByDictate = false
    private var sessionToken = 0

    init() {
        if let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY) {
            getPlaying = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying")
                .map { unsafeBitCast($0, to: GetPlayingFn.self) }
            sendCommand = dlsym(handle, "MRMediaRemoteSendCommand")
                .map { unsafeBitCast($0, to: SendCommandFn.self) }
        } else {
            getPlaying = nil
            sendCommand = nil
        }
    }

    func pauseIfPlaying() {
        guard let getPlaying, let sendCommand else { return }
        sessionToken += 1
        let token = sessionToken
        pausedByDictate = false
        getPlaying(.main) { [weak self] isPlaying in
            MainActor.assumeIsolated {
                guard let self, self.sessionToken == token, isPlaying else { return }
                if sendCommand(Self.kMRPause, nil) {
                    self.pausedByDictate = true
                }
            }
        }
    }

    func resumeIfPaused() {
        sessionToken += 1
        guard pausedByDictate, let sendCommand else { return }
        pausedByDictate = false
        _ = sendCommand(Self.kMRPlay, nil)
    }
}
