import Foundation
import Testing
@testable import Dictate

struct PromptAndHistoryTests {
    private static let good = #"{"id":"0DD7C1E4-83EC-4009-AAC8-9F9B68EEE114","text":"A","timestamp":12,"audioDuration":3,"inferenceDuration":0.1}"#
    private static let unknownEnums = #"{"id":"1DD7C1E4-83EC-4009-AAC8-9F9B68EEE114","text":"B","timestamp":12,"audioDuration":3,"inferenceDuration":0.1,"enhanced":{"text":"B2","provider":"gemini","style":"Poetry"}}"#
    private static let bad = #"{"id":"nope","text":5}"#

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DictateTests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func historyDecodingDropsOnlyBadEntriesAndKeepsUnknownProviders() throws {
        let decoded = try #require(HistoryStore.decode(Data("[\(Self.good),\(Self.bad),\(Self.unknownEnums)]".utf8)))
        #expect(decoded.entries.map(\.text) == ["A", "B"])
        #expect(decoded.dropped == 1)
        #expect(decoded.entries[1].enhanced == PromptRevision(text: "B2", provider: .codex, style: .general))
        #expect(HistoryStore.decode(Data("[\(Self.good),{\"id\"".utf8)) == nil)

        let revision = PromptRevision(text: "x", provider: .claude, style: .code)
        #expect(try JSONDecoder().decode(PromptRevision.self, from: JSONEncoder().encode(revision)) == revision)
    }

    @Test func unreadableHistoryIsMovedAsideAndPartialHistoryIsCopied() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("history.json")
        let now = Date(timeIntervalSince1970: 1000)
        #expect(HistoryStore.load(from: url) == nil)

        try Data("[\(Self.good),{\"id\"".utf8).write(to: url)
        #expect(HistoryStore.load(from: url, now: now) == [])
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("history.corrupt-1000.json").path))

        try Data("[\(Self.good),\(Self.bad)]".utf8).write(to: url)
        #expect(HistoryStore.load(from: url, now: now)?.map(\.text) == ["A"])
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("history.corrupt-1001.json").path))
    }

    @Test func historyWriterKeepsTheLatestSnapshot() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("nested/history.json")
        let writer = HistoryWriter(url: url)
        for index in 0..<50 {
            writer.save([TranscriptionEntry(text: "Entry \(index)", audioDuration: 0, inferenceDuration: 0)])
        }
        writer.flush()
        #expect(HistoryStore.load(from: url)?.map(\.text) == ["Entry 49"])
    }

    @MainActor
    @Test func historyInDefaultsLoadsLeniently() throws {
        let suite = "PromptAndHistoryTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("[\(Self.good),\(Self.bad)]".utf8), forKey: AppState.Keys.history)
        #expect(AppState.loadHistory(defaults: defaults, fromFile: false).map(\.text) == ["A"])
        #expect(defaults.data(forKey: AppState.Keys.history) != nil)
    }

    @Test func eachProviderOffersOnlyEffortsItAccepts() {
        #expect(PromptProvider.codex.efforts == ["minimal", "low", "medium", "high", "xhigh"])
        #expect(PromptProvider.claude.efforts == ["low", "medium", "high", "xhigh", "max"])
        #expect(PromptProvider.codex.validEffort("max") == PromptProvider.defaultEffort)
        #expect(PromptProvider.claude.validEffort("minimal") == PromptProvider.defaultEffort)
        #expect(PromptProvider.claude.validEffort("max") == "max")
        #expect(PromptProvider.codex.validEffort(nil) == PromptProvider.defaultEffort)
        for provider in PromptProvider.allCases {
            #expect(provider.efforts.contains(PromptProvider.defaultEffort))
        }
        let codex = PromptEnhancer(provider: .codex, style: .code, effort: "max").arguments
        #expect(codex.contains("model_reasoning_effort=\"low\""))
    }

    @Test func onlyProviderFailuresFallBack() {
        #expect(PromptError.failed(.codex).allowsFallback)
        #expect(PromptError.missing(.claude).allowsFallback)
        #expect(PromptError.providerMessage(.claude, "limit").allowsFallback)
        #expect(!PromptError.timeout.allowsFallback)
        #expect(!PromptError.empty.allowsFallback)
        #expect(!PromptError.tooLong.allowsFallback)
        #expect(PromptEnhancer.attemptTimeout <= .seconds(45))
    }

    @Test func standardErrorSummaryPicksTheErrorLine() {
        let noisy = Data("\u{1B}[31mstarting\u{1B}[0m\nERROR: unauthorized\nbye\n\n".utf8)
        #expect(PromptError.summary(ofStandardError: noisy) == "ERROR: unauthorized")
        #expect(PromptError.summary(ofStandardError: Data("env: node: No such file or directory\n".utf8))
            == "env: node: No such file or directory")
        #expect(PromptError.summary(ofStandardError: Data(" \n".utf8)) == nil)
    }

    @Test func failingCLIReportsItsStandardError() async throws {
        let script = "echo 'ERROR: not signed in' >&2; exit 3"
        await #expect(throws: PromptError.providerMessage(.codex, "ERROR: not signed in")) {
            try await PromptWorker().send(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                                          input: "", provider: .codex, timeout: .seconds(3))
        }
    }

    @Test func searchPathsCoverVersionManagersAndLoginShell() throws {
        let home = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: home) }
        for version in ["v18.2.0", "v22.11.0", "v9.0.0"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(".nvm/versions/node/\(version)/bin"),
                                                    withIntermediateDirectories: true)
        }
        let nvm = CLIEnvironment.nvmBinDirectories(home: home.path)
        #expect(nvm == ["v22.11.0", "v18.2.0", "v9.0.0"].map { "\(home.path)/.nvm/versions/node/\($0)/bin" })

        let output = "motd\n\n\(CLIEnvironment.marker)\n/opt/x/bin/codex\nalias claude=foo\n\(CLIEnvironment.pathMarker)/opt/x/bin:/usr/bin:relative\n"
        let shell = try #require(CLIEnvironment.parseLoginShellOutput(output))
        #expect(shell == CLIEnvironment.LoginShell(executables: ["/opt/x/bin/codex"], path: ["/opt/x/bin", "/usr/bin"]))
        #expect(CLIEnvironment.parseLoginShellOutput("no marker") == nil)

        let paths = CLIEnvironment.searchPaths(home: home.path, environmentPATH: "/usr/bin:/sbin:relative", loginShell: shell)
        #expect(paths.first == "/opt/x/bin")
        #expect(paths.count == Set(paths).count)
        for expected in [".volta/bin", ".claude/local", ".asdf/shims", ".local/share/mise/shims", "Library/pnpm",
                         ".local/bin", ".bun/bin", ".nvm/versions/node/v22.11.0/bin"] {
            #expect(paths.contains("\(home.path)/\(expected)"))
        }
        #expect(paths.contains("/sbin"))
        #expect(!paths.contains("relative"))
    }

    @Test func childPATHStartsWithTheCLIsOwnFolders() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let real = folder.appendingPathComponent("lib/node_modules/codex/bin/codex.js")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: real)
        let bin = folder.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let link = bin.appendingPathComponent("codex")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        let path = CLIEnvironment.childPATH(for: link, searchPaths: ["/usr/bin", bin.path]).split(separator: ":").map(String.init)
        #expect(path == [real.resolvingSymlinksInPath().deletingLastPathComponent().path, bin.path, "/usr/bin"])
    }

    @Test func codexModelsAreReadAgainOnlyWhenTheCacheChanges() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = folder.appendingPathComponent("models_cache.json")
        #expect(PromptProvider.codexModels(cacheURL: cache) == nil)
        try Data(#"{"models":[{"slug":"a","visibility":"list"},{"slug":"b","visibility":"hide"}]}"#.utf8).write(to: cache)
        #expect(PromptProvider.codexModels(cacheURL: cache) == ["a"])
        try Data(#"{"models":[{"slug":"c","visibility":"list"}]}"#.utf8).write(to: cache)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 100)], ofItemAtPath: cache.path)
        #expect(PromptProvider.codexModels(cacheURL: cache) == ["c"])
    }

    @Test func legacySettingsAreCopiedOnceIntoAFreshInstall() throws {
        let suite = "PromptAndHistoryTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy: [String: Any] = ["dictate.autoPaste": false, "SUAutomaticallyUpdate": true,
                                     "NSWindow Frame Settings": "x", "dictate.soundCues": false]
        #expect(LegacyDefaultsMigration.run(legacy: legacy, into: defaults)
            == ["SUAutomaticallyUpdate", "dictate.autoPaste", "dictate.soundCues"])
        #expect(defaults.object(forKey: "dictate.autoPaste") as? Bool == false)
        #expect(defaults.object(forKey: "NSWindow Frame Settings") == nil)
        #expect(LegacyDefaultsMigration.run(legacy: ["dictate.learn": true], into: defaults).isEmpty)

        let setUpSuite = "PromptAndHistoryTests-\(UUID())"
        let setUp = try #require(UserDefaults(suiteName: setUpSuite))
        defer { setUp.removePersistentDomain(forName: setUpSuite) }
        setUp.set(true, forKey: "dictate.onboarding.seenWelcome")
        #expect(LegacyDefaultsMigration.run(legacy: ["dictate.learn": true], into: setUp).isEmpty)
        #expect(setUp.bool(forKey: LegacyDefaultsMigration.migratedKey))
    }
}
