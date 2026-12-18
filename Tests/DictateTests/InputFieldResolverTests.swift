import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import Dictate

@MainActor
struct InputFieldResolverTests {
    private let desktopWindow = CGRect(x: 0, y: 33, width: 1512, height: 858)

    private func candidate(
        id: Int,
        role: String = "AXTextField",
        subrole: String = "",
        frame: CGRect,
        placeholder: String = "",
        description: String = "",
        title: String = "",
        identifier: String = "",
        isEditable: Bool = true,
        isSecure: Bool = false,
        isFocusable: Bool = true,
        inToolbar: Bool = false,
        inWebArea: Bool = false
    ) -> InputFieldCandidate {
        InputFieldCandidate(
            id: id,
            role: role,
            subrole: subrole,
            frame: frame,
            placeholder: placeholder,
            description: description,
            title: title,
            identifier: identifier,
            isEditable: isEditable,
            isSecure: isSecure,
            isFocusable: isFocusable,
            inToolbar: inToolbar,
            inWebArea: inWebArea
        )
    }

    @Test func selectsPrimaryComposerEvenWhenSidebarSearchAndFiltersExist() {
        let candidates = [
            candidate(id: 0, role: "AXComboBox", frame: CGRect(x: 40, y: 99, width: 112, height: 21), description: "Search threads"),
            candidate(id: 1, role: "AXComboBox", frame: CGRect(x: 192, y: 95, width: 28, height: 28), description: "Projects"),
            candidate(id: 2, role: "AXTextArea", frame: CGRect(x: 465, y: 772, width: 710, height: 54), description: "Message Install Project")
        ]
        #expect(InputFieldResolver.resolve(candidates: candidates, windowFrame: desktopWindow) == .select(2))
    }

    @Test func selectsSingleChatComposerLikeOrcaOrChatGPT() {
        let candidates = [
            candidate(id: 0, role: "AXTextArea", frame: CGRect(x: 503, y: 776, width: 723, height: 48), description: "Ask anything, @ or /")
        ]
        #expect(InputFieldResolver.resolve(candidates: candidates, windowFrame: desktopWindow) == .select(0))
    }

    @Test func ignoresBrowserAddressBarAndSystemSettingsSearchBar() {
        let chromeURL = [
            candidate(id: 0, role: "AXTextField", frame: CGRect(x: 158, y: 84, width: 1135, height: 24),
                      placeholder: "Search Google or type a URL", description: "Address and search bar")
        ]
        #expect(InputFieldResolver.resolve(candidates: chromeURL, windowFrame: desktopWindow) == .none)

        let settingsWindow = CGRect(x: 0, y: 33, width: 723, height: 858)
        let settingsSearch = [
            candidate(id: 0, role: "AXTextField", subrole: "AXSearchField",
                      frame: CGRect(x: 305, y: 94, width: 195, height: 28), placeholder: "Search")
        ]
        #expect(InputFieldResolver.resolve(candidates: settingsSearch, windowFrame: settingsWindow) == .none)

        let chromeWithComposer = [
            chromeURL[0],
            candidate(id: 1, role: "AXTextArea", frame: CGRect(x: 360, y: 740, width: 780, height: 60), placeholder: "Message ChatGPT")
        ]
        #expect(InputFieldResolver.resolve(candidates: chromeWithComposer, windowFrame: desktopWindow) == .select(1))
    }

    @Test func treatsMultipleComposersAndFormsAsAmbiguous() {
        let channelAndThread = [
            candidate(id: 0, role: "AXTextArea", frame: CGRect(x: 260, y: 780, width: 720, height: 48), description: "Message #general"),
            candidate(id: 1, role: "AXTextArea", frame: CGRect(x: 1020, y: 780, width: 420, height: 48), description: "Reply...")
        ]
        #expect(InputFieldResolver.resolve(candidates: channelAndThread, windowFrame: desktopWindow) == .ambiguous([0, 1]))

        let mailCompose = [
            candidate(id: 0, role: "AXTextField", frame: CGRect(x: 100, y: 120, width: 500, height: 24), description: "To"),
            candidate(id: 1, role: "AXTextField", frame: CGRect(x: 100, y: 160, width: 500, height: 24), description: "Subject"),
            candidate(id: 2, role: "AXTextArea", frame: CGRect(x: 40, y: 210, width: 640, height: 480), description: "Message body")
        ]
        #expect(InputFieldResolver.resolve(candidates: mailCompose, windowFrame: desktopWindow) == .ambiguous([2, 0, 1]))

        let multiFieldForm = [
            candidate(id: 0, role: "AXTextField", frame: CGRect(x: 120, y: 200, width: 240, height: 26), placeholder: "First name"),
            candidate(id: 1, role: "AXTextField", frame: CGRect(x: 120, y: 240, width: 240, height: 26), placeholder: "Last name")
        ]
        #expect(InputFieldResolver.resolve(candidates: multiFieldForm, windowFrame: desktopWindow) == .ambiguous([0, 1]))
    }

    @Test func neverAutoFocusesPasswordOrLoginForms() {
        let passwordOnly = [
            candidate(id: 0, role: "AXTextField", subrole: kAXSecureTextFieldSubrole,
                      frame: CGRect(x: 120, y: 200, width: 260, height: 26), placeholder: "Password", isSecure: true)
        ]
        #expect(InputFieldResolver.resolve(candidates: passwordOnly, windowFrame: desktopWindow) == .none)

        let loginForm = [
            candidate(id: 0, role: "AXTextField", frame: CGRect(x: 120, y: 160, width: 260, height: 26), placeholder: "Email"),
            candidate(id: 1, role: "AXTextField", subrole: kAXSecureTextFieldSubrole,
                      frame: CGRect(x: 120, y: 200, width: 260, height: 26), placeholder: "Password", isSecure: true)
        ]
        #expect(InputFieldResolver.resolve(candidates: loginForm, windowFrame: desktopWindow) == .ambiguous([]))
    }

    @Test func selectsSingleProminentDialogFieldAndSkipsTinyOrNumericFields() {
        let dialogWindow = CGRect(x: 400, y: 300, width: 420, height: 180)
        let renameField = [
            candidate(id: 0, role: "AXTextField", frame: CGRect(x: 430, y: 370, width: 360, height: 26), placeholder: "New name")
        ]
        #expect(InputFieldResolver.resolve(candidates: renameField, windowFrame: dialogWindow) == .select(0))

        let tinyField = [
            candidate(id: 0, role: "AXTextField", frame: CGRect(x: 430, y: 370, width: 72, height: 22), placeholder: "12")
        ]
        #expect(InputFieldResolver.resolve(candidates: tinyField, windowFrame: dialogWindow) == .none)

        let portField = [
            candidate(id: 0, role: "AXTextField", frame: CGRect(x: 430, y: 370, width: 180, height: 24), placeholder: "Port")
        ]
        #expect(InputFieldResolver.resolve(candidates: portField, windowFrame: dialogWindow) == .none)
    }

    @Test func selectsCompactLauncherSearchBar() {
        let launcherWindow = CGRect(x: 400, y: 260, width: 680, height: 72)
        let bar = [
            candidate(id: 0, role: "AXTextField", subrole: "AXSearchField",
                      frame: CGRect(x: 440, y: 278, width: 600, height: 36), placeholder: "Search apps and commands")
        ]
        #expect(InputFieldResolver.resolve(candidates: bar, windowFrame: launcherWindow) == .select(0))
    }

    @Test func ignoresReadOnlyOffscreenAndToolbarFields() {
        let candidates = [
            candidate(id: 0, role: "AXTextArea", frame: CGRect(x: 20, y: 100, width: 800, height: 500), isEditable: false),
            candidate(id: 1, role: "AXTextArea", frame: CGRect(x: -2000, y: 700, width: 600, height: 50), description: "Hidden tab"),
            candidate(id: 2, role: "AXTextField", frame: CGRect(x: 100, y: 40, width: 220, height: 26), inToolbar: true),
            candidate(id: 3, role: "AXTextArea", frame: CGRect(x: 260, y: 760, width: 700, height: 50), description: "Write a message")
        ]
        #expect(InputFieldResolver.resolve(candidates: candidates, windowFrame: desktopWindow) == .select(3))
    }

    @Test func youtubeSearchBarAndBrowserEdgeCases() {
        let chromeURL = candidate(
            id: 0, role: "AXTextField",
            frame: CGRect(x: 158, y: 84, width: 1135, height: 24),
            placeholder: "Search Google or type a URL",
            description: "Address and search bar",
            inWebArea: false
        )
        let youtubeSearch = candidate(
            id: 1, role: "AXComboBox",
            frame: CGRect(x: 420, y: 132, width: 540, height: 40),
            placeholder: "Search",
            description: "Search",
            inWebArea: true
        )
        #expect(InputFieldResolver.resolve(candidates: [chromeURL, youtubeSearch], windowFrame: desktopWindow) == .select(1))

        let youtubeComment = candidate(
            id: 2, role: "AXTextArea",
            frame: CGRect(x: 120, y: 680, width: 760, height: 44),
            placeholder: "Add a comment...",
            inWebArea: true
        )
        #expect(InputFieldResolver.resolve(candidates: [chromeURL, youtubeSearch, youtubeComment], windowFrame: desktopWindow) == .ambiguous([2, 1]))

        #expect(InputFieldResolver.isDirectKeyboardApp(bundleIdentifier: "com.apple.Terminal"))
        #expect(InputFieldResolver.isDirectKeyboardApp(bundleIdentifier: "com.mitchellh.ghostty"))
        #expect(!InputFieldResolver.isDirectKeyboardApp(bundleIdentifier: "com.google.Chrome"))
        #expect(!InputFieldResolver.isDirectKeyboardApp(bundleIdentifier: "com.t3tools.t3code"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DICTATE_LIVE_AX_TEST"] == "1"))
    func liveCrossProcessAutoFocusWorksOnRealAppKitWindows() async throws {
        try #require(TextInjector.isAccessibilityGranted)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dictate-ax-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("host.swift")
        let bin = dir.appendingPathComponent("host")
        let hostCode = #"""
        import AppKit
        let mode = CommandLine.arguments.last ?? "composer"
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x: 240, y: 240, width: 640, height: 420),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "DictateLiveAX-\(mode)"
        let content = window.contentView!
        let anchor = NSButton(title: "Anchor", target: nil, action: nil)
        anchor.frame = NSRect(x: 20, y: 370, width: 100, height: 28)
        content.addSubview(anchor)
        var textView: NSTextView?
        var searchField: NSSearchField?
        switch mode {
        case "composer":
            let search = NSSearchField(frame: NSRect(x: 20, y: 320, width: 180, height: 26))
            search.placeholderString = "Search conversations"
            content.addSubview(search)
            let scroll = NSScrollView(frame: NSRect(x: 20, y: 20, width: 600, height: 260))
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 260))
            tv.isEditable = true
            tv.isRichText = false
            scroll.documentView = tv
            content.addSubview(scroll)
            textView = tv
        case "ambiguous":
            let f1 = NSTextField(frame: NSRect(x: 20, y: 260, width: 260, height: 26))
            f1.placeholderString = "First name"
            let f2 = NSTextField(frame: NSRect(x: 20, y: 210, width: 260, height: 26))
            f2.placeholderString = "Last name"
            content.addSubview(f1)
            content.addSubview(f2)
        case "searchonly":
            let search = NSSearchField(frame: NSRect(x: 20, y: 320, width: 220, height: 26))
            search.placeholderString = "Search"
            content.addSubview(search)
        case "alreadyfocused":
            let search = NSSearchField(frame: NSRect(x: 20, y: 320, width: 220, height: 26))
            search.placeholderString = "Search"
            content.addSubview(search)
            searchField = search
        default: break
        }
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        window.makeFirstResponder(mode == "alreadyfocused" ? searchField : anchor)
        signal(SIGUSR1, SIG_IGN)
        let sig = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        sig.setEventHandler {
            print("TEXT:\(textView?.string ?? "")")
            fflush(stdout)
        }
        sig.resume()
        print("READY")
        fflush(stdout)
        app.run()
        """#
        try hostCode.write(to: src, atomically: true, encoding: .utf8)

        let compile = Process()
        compile.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        compile.arguments = [src.path, "-o", bin.path]
        try compile.run()
        compile.waitUntilExit()
        try #require(compile.terminationStatus == 0)

        func runHost(mode: String, body: (pid_t, Pipe) async throws -> Void) async throws {
            let proc = Process()
            proc.executableURL = bin
            proc.arguments = [mode]
            let pipe = Pipe()
            proc.standardOutput = pipe
            try proc.run()
            defer {
                proc.terminate()
                proc.waitUntilExit()
            }
            for _ in 0..<80 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == proc.processIdentifier { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            try await Task.sleep(for: .milliseconds(120))
            try await body(proc.processIdentifier, pipe)
        }

        try await runHost(mode: "composer") { pid, _ in
            let result = InputFieldResolver.resolveAndFocus(in: pid)
            guard case .focused = result else {
                Issue.record("Expected .focused on composer window, got \(result)")
                return
            }
            try await Task.sleep(for: .milliseconds(60))
            let typer = LiveTyper(pid: pid, autoFocus: true)
            #expect(typer.update(to: "Dictated into unfocused composer."))
            #expect(typer.typed == "Dictated into unfocused composer.")
        }

        try await runHost(mode: "ambiguous") { pid, _ in
            InputFieldResolver.clearMemory()
            let result = InputFieldResolver.resolveAndFocus(in: pid)
            #expect(result == .ambiguous)
            let typer = LiveTyper(pid: pid, autoFocus: true)
            #expect(typer.update(to: "Typed at the keyboard focus"))
        }

        try await runHost(mode: "searchonly") { pid, _ in
            let result = InputFieldResolver.resolveAndFocus(in: pid)
            #expect(result == .none)
            let typer = LiveTyper(pid: pid, autoFocus: true)
            #expect(typer.update(to: "Typed at the keyboard focus"))
        }

        try await runHost(mode: "alreadyfocused") { pid, _ in
            let result = InputFieldResolver.resolveAndFocus(in: pid)
            #expect(result == .alreadyFocused)
        }
    }
}
