import Foundation

enum MicProximityMode: String, CaseIterable, Identifiable, Sendable {
    case room
    case balanced
    case closeMic = "close"
    case calibrated

    var id: String { rawValue }

    var label: String {
        switch self {
        case .room: return "Room"
        case .balanced: return "Balanced"
        case .closeMic: return "Close mic"
        case .calibrated: return "My voice"
        }
    }

    var description: String {
        switch self {
        case .room:
            return "Picks up quiet or distant speech (-50 dB gate)."
        case .balanced:
            return "Filters distant chatter and room noise (-42 dB gate)."
        case .closeMic:
            return "Near-field only — ignores TVs and nearby voices (-34 dB gate)."
        case .calibrated:
            return "Tuned to your calibrated close-mic speaking volume."
        }
    }

    func gateParameters(calibratedVoiceDB: Double?) -> (minPower: Float, floorMultiplier: Float, gateDB: Double) {
        switch self {
        case .room:
            return (Self.linearPower(fromDBFS: -50), 5.0, -50)
        case .balanced:
            return (Self.linearPower(fromDBFS: -42), 6.0, -42)
        case .closeMic:
            return (Self.linearPower(fromDBFS: -34), 7.0, -34)
        case .calibrated:
            if let voiceDB = calibratedVoiceDB {
                let gateDB = max(-46.0, min(-22.0, voiceDB - 10.5))
                return (Self.linearPower(fromDBFS: gateDB), 6.0, gateDB)
            }
            return (Self.linearPower(fromDBFS: -42), 6.0, -42)
        }
    }

    static func linearPower(fromDBFS dbfs: Double) -> Float {
        Float(pow(10.0, dbfs / 10.0))
    }

    static func dbfs(fromLinearPower power: Float) -> Double {
        10.0 * log10(Double(max(power, 1e-10)))
    }

    static func calibratedVoiceDB(fromVoicedPowers powers: [Float]) -> Double? {
        let valid = powers.filter { $0.isFinite && $0 > 1e-6 }.sorted()
        guard valid.count >= 15 else { return nil }
        let median = valid[valid.count / 2]
        return max(-40.0, min(-8.0, dbfs(fromLinearPower: median)))
    }
}
