import AppKit

extension AppState {
    nonisolated static var historyFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Dictate/history.json")
    }

    func copyLatest() {
        guard let entry = history.first else { return }
        copyEntry(entry)
        if canOpenPrompt {
            lastDelivery = .copied
            showFeedback(.completed(entry, pasted: false), for: 0.48)
        }
    }

    func copyEntry(_ entry: TranscriptionEntry) {
        copyHandler(entry.text)
    }

    func copyEnhanced(_ entry: TranscriptionEntry) {
        copyHandler(entry.enhanced?.text ?? entry.text)
    }

    func deleteEntry(_ entry: TranscriptionEntry) {
        if case .promptReview(let review) = dictationState, review.entry.id == entry.id {
            dismissPrompt()
        }
        history.removeAll { $0.id == entry.id }
        saveHistory()
    }

    func clearHistory() {
        if promptActive { dismissPrompt() }
        history.removeAll()
        saveHistory()
    }

    static func formattedTimestamp(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    static func formattedDuration(_ seconds: Double) -> String? {
        guard seconds > 0.05 else { return nil }
        if seconds < 60 {
            return String(format: "%.1fs", seconds)
        }
        let total = Int(seconds.rounded())
        return "\(total / 60)m \(total % 60)s"
    }

    func appendHistory(_ entry: TranscriptionEntry) {
        history.insert(entry, at: 0)
        if history.count > 40 {
            history = Array(history.prefix(40))
        }
        saveHistory()
    }

    func saveHistory() {
        let snapshot = history
        if useFileHistoryStorage {
            let url = Self.historyFileURL
            Task.detached(priority: .utility) {
                guard let encoded = try? JSONEncoder().encode(snapshot) else { return }
                let dir = url.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? encoded.write(to: url, options: .atomic)
            }
        } else if let encoded = try? JSONEncoder().encode(snapshot) {
            defaults.set(encoded, forKey: Keys.history)
        }
    }
}
