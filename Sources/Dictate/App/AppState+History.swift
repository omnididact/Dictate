import AppKit

extension AppState {
    static let historyLimit = 500

    nonisolated static var historyFileURL: URL { HistoryStore.defaultFileURL }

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
        if history.count > Self.historyLimit {
            history = Array(history.prefix(Self.historyLimit))
        }
        saveHistory()
    }

    func saveHistory() {
        let snapshot = history
        if useFileHistoryStorage {
            HistoryWriter.shared.save(snapshot)
        } else if let encoded = try? JSONEncoder().encode(snapshot) {
            defaults.set(encoded, forKey: Keys.history)
        }
    }

    /// Reads history.json, falling back to the copy older builds kept in UserDefaults. That copy is removed
    /// only once the file holding it has been written.
    static func loadHistory(defaults: UserDefaults, fromFile: Bool) -> [TranscriptionEntry] {
        if fromFile, let entries = HistoryStore.load(from: HistoryStore.defaultFileURL) {
            return entries
        }
        guard let data = defaults.data(forKey: Keys.history) else { return [] }
        let entries = HistoryStore.decode(data)?.entries ?? []
        if fromFile, !entries.isEmpty, HistoryStore.write(entries, to: HistoryStore.defaultFileURL) {
            defaults.removeObject(forKey: Keys.history)
        }
        return entries
    }
}

enum HistoryStore {
    static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Dictate/history.json")
    }

    private struct Lossy: Decodable {
        let entry: TranscriptionEntry?
        init(from decoder: any Decoder) throws { entry = try? TranscriptionEntry(from: decoder) }
    }

    /// Decodes every entry it can. Nil only when the data isn't a JSON array at all.
    static func decode(_ data: Data) -> (entries: [TranscriptionEntry], dropped: Int)? {
        guard let items = try? JSONDecoder().decode([Lossy].self, from: data) else { return nil }
        let entries = items.compactMap(\.entry)
        return (entries, items.count - entries.count)
    }

    /// The saved history, or nil when there is no file. A file that can't be read in full is first copied
    /// aside as `history.corrupt-<timestamp>.json`, so the next save doesn't destroy what's in it.
    static func load(from url: URL, now: Date = Date()) -> [TranscriptionEntry]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoded = decode(data)
        if decoded == nil || (decoded?.dropped ?? 0) > 0 {
            preserveCorrupt(url, now: now, move: decoded == nil)
        }
        return decoded?.entries ?? []
    }

    static func corruptCopyURL(for url: URL, now: Date) -> URL {
        let stamp = Int(now.timeIntervalSince1970)
        let base = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent().appendingPathComponent("\(base).corrupt-\(stamp).json")
    }

    private static func preserveCorrupt(_ url: URL, now: Date, move: Bool) {
        let fm = FileManager.default
        var destination = corruptCopyURL(for: url, now: now)
        var suffix = 1
        while fm.fileExists(atPath: destination.path) {
            destination = corruptCopyURL(for: url, now: now.addingTimeInterval(Double(suffix)))
            suffix += 1
        }
        if move {
            try? fm.moveItem(at: url, to: destination)
        } else {
            try? fm.copyItem(at: url, to: destination)
        }
    }

    @discardableResult
    static func write(_ entries: [TranscriptionEntry], to url: URL) -> Bool {
        guard let encoded = try? JSONEncoder().encode(entries) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoded.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

/// Writes history snapshots one at a time, in order, always the latest; `flush()` finishes before quit.
final class HistoryWriter: @unchecked Sendable {
    static let shared = HistoryWriter(url: HistoryStore.defaultFileURL)

    private let url: URL
    private let queue = DispatchQueue(label: "io.github.omnididact.Dictate.history", qos: .utility)
    private let lock = NSLock()
    private var pending: [TranscriptionEntry]?

    init(url: URL) {
        self.url = url
    }

    func save(_ entries: [TranscriptionEntry]) {
        lock.lock()
        pending = entries
        lock.unlock()
        queue.async { self.writePending() }
    }

    /// Blocks until every snapshot handed to `save` is on disk.
    func flush() {
        queue.sync { self.writePending() }
    }

    private func writePending() {
        lock.lock()
        let snapshot = pending
        pending = nil
        lock.unlock()
        guard let snapshot else { return }
        HistoryStore.write(snapshot, to: url)
    }
}
