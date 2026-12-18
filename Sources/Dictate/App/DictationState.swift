import Foundation

struct TranscriptionEntry: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let text: String
    let timestamp: Date
    let audioDuration: Double
    let inferenceDuration: Double
    var enhanced: PromptRevision?

    init(
        id: UUID = UUID(),
        text: String,
        timestamp: Date = Date(),
        audioDuration: Double,
        inferenceDuration: Double
    ) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.audioDuration = audioDuration
        self.inferenceDuration = inferenceDuration
    }
}

enum ModelStatus: Equatable, Sendable {
    case downloading(Double)
    case loading
    case ready
    case standby
    case error(String)
}

enum DictationState: Equatable, Sendable {
    case idle
    case microphonePermission
    case listening
    case transcribing
    case enhancing(String)
    case promptReview(PromptReview)
    case completed(TranscriptionEntry, pasted: Bool)
    case error(String)

    var isReview: Bool {
        if case .promptReview = self { return true }
        return false
    }
}

