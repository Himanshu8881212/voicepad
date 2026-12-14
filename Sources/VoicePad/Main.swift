import AppKit
import AVFoundation
import MLX
import SwiftUI

@main
struct VoicePadApp {
    static func main() {
        if CommandLine.arguments.contains("--clean") { cleanTest(); return }
        if let i = CommandLine.arguments.firstIndex(of: "--eval"), i + 1 < CommandLine.arguments.count { askEval(CommandLine.arguments[i + 1]); return }
        if CommandLine.arguments.contains("--ask") { askTest(); return }
        if let i = CommandLine.arguments.firstIndex(of: "--notes"), i + 1 < CommandLine.arguments.count { notesTest(CommandLine.arguments[i + 1]); return }
        if let i = CommandLine.arguments.firstIndex(of: "--record-meeting"), i + 1 < CommandLine.arguments.count {
            recordTest(Double(CommandLine.arguments[i + 1]) ?? 10); return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--meeting"), i + 1 < CommandLine.arguments.count { meetingTest(Array(CommandLine.arguments[(i + 1)...])); return }
        if let i = CommandLine.arguments.firstIndex(of: "--render-menu"), i + 1 < CommandLine.arguments.count {
            MainActor.assumeIsolated { renderMenu(to: CommandLine.arguments[i + 1]) }; return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--transcribe"), i + 1 < CommandLine.arguments.count {
            selfTest(CommandLine.arguments[i + 1]); return
        }
        let app = NSApplication.shared, delegate = AppDelegate()
        app.setActivationPolicy(.accessory); app.delegate = delegate; app.run()
    }
}

/// `VoicePad.app/Contents/MacOS/VoicePad --transcribe clip.wav [ask]`: the whole voice → text path without the
/// UI, with timings; with `ask`, the transcript goes through Ask (no selection) instead of the clean-up.
/// Run by test-e2e.command on clips made with `say`.
func selfTest(_ path: String) {
    let voice = Voice(), cleaner = Cleaner()
    Task.detached {
        do {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
            let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
            guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1,
                  let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(file.length)) else {
                print("need 16 kHz mono audio"); exit(2)
            }
            try file.read(into: buf)
            let audio = Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
            let loaded: Error? = await withCheckedContinuation { c in voice.load { c.resume(returning: $0) } }
            if let loaded { throw loaded }
            var t = Date()
            if CommandLine.arguments.contains("ask") {
                let asker = Asker(); try await asker.load()
                t = Date()
                let raw = try await voice.transcribe(audio); let stt = Date().timeIntervalSince(t); t = Date()
                let intent = Ask.intent(raw, selected: false)
                let tools = Tools.offer(raw, selection: "", web: false, today: Ask.day(Date()))
                let answer = try await asker.ask(Ask.prompt(raw, selection: "", intent: intent, tools: !tools.isEmpty), session: intent == .ask,
                                                 tools: tools,
                                                 run: { await Toolbox().run($0) }, maxTokens: 300)
                print(String(format: "phonon %.0f ms | lfm3 %.0f ms | %@", stt * 1000, Date().timeIntervalSince(t) * 1000, intent.rawValue))
                print("heard:  \(raw)"); print("answer: \(answer)")
                exit(0)
            }
            try await cleaner.load()
            t = Date()
            let raw = try await voice.transcribe(audio); let stt = Date().timeIntervalSince(t); t = Date()
            let clean = try await cleaner.polish(raw); let llm = Date().timeIntervalSince(t)
            print(String(format: "phonon %.0f ms | s1-mini %.0f ms", stt * 1000, llm * 1000))
            print("raw:   \(raw)"); print("clean: \(clean)")
        } catch { print("error: \(error)"); exit(1) }
        exit(0)
    }
    dispatchMain()      // model loading reports back on the main queue
}

/// `VoicePad --notes transcript.txt`: LFM3's notes for a transcript ("Speaker: text" lines), raw and parsed.
func notesTest(_ path: String) {
    Task.detached {
        do {
            let t = Date(), e = try await Meeting.extract(try String(contentsOfFile: path, encoding: .utf8), asker: Asker())
            print(String(format: "%.1f s", Date().timeIntervalSince(t)))
            print("title: \(e.title)\nsummary: \(e.summary)\npoints: \(e.points)\ndecisions: \(e.decisions)")
            print("actions: \(e.actions.map { "\($0.who) → \($0.what)" })\npeople: \(e.people)\ntopics: \(e.topics)")
            print("links: \(e.links.map { "\($0.from) -\($0.relation)-> \($0.to)" })")
        } catch { print("error: \(error)"); exit(1) }
        exit(0)
    }
    dispatchMain()
}

/// `VoicePad --record-meeting 20`: records a real meeting (mic and system audio) for that many seconds, then
/// writes its notes into Documents/Meetings, as the menu's Start and Stop do.
func recordTest(_ seconds: Double) {
    let voice = Voice(), meeting = Meeting(voice: voice, asker: Asker())
    voice.load { error in
        if let error { print("error: \(error)"); exit(1) }
        meeting.onChange = {
            print("  \(meeting.state)")
            switch meeting.state { case .done, .failed: exit(0); default: break }
        }
        meeting.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { meeting.stop() }
    }
    dispatchMain()
}

/// `VoicePad --meeting me.wav [them.wav]`: a recorded meeting through speakers, transcript and notes, into a scratch
/// vault (printed). Run by test-e2e.command on a conversation made with `say` in two voices.
func meetingTest(_ files: [String]) {
    let voice = Voice(), asker = Asker()
    Task.detached {
        do {
            let loaded: Error? = await withCheckedContinuation { c in voice.load { c.resume(returning: $0) } }
            if let loaded { throw loaded }
            let vault = FileManager.default.temporaryDirectory.appending(path: "VoicePad-meeting-\(UUID().uuidString.prefix(6))")
            let folder = vault.appending(path: Meeting.stamp(Date()))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let tracks = files.enumerated().map { (i, f) in (i == 0 ? "Me" : "Them", URL(fileURLWithPath: f)) }
            let t = Date()
            let out = try await Meeting.process(folder: folder, tracks: tracks, when: Date(), voice: voice, asker: asker) { print("  \($0)…") }
            print(String(format: "done in %.1f s: %@", Date().timeIntervalSince(t), out.path))
        } catch { print("error: \(error)"); exit(1) }
        exit(0)
    }
    dispatchMain()
}

/// `VoicePad --clean [styling] [prose] [email] < lines.txt`: runs each line (a transcript) through the clean-up, with timings.
func cleanTest() {
    let cleaner = Cleaner(), args = CommandLine.arguments
    let style = Polish.Style(styling: args.first { Polish.Style.stylings.contains($0) } ?? "semi-formal",
                             lists: !args.contains("prose"), email: args.contains("email"))
    Task.detached {
        do {
            try await cleaner.load()
            while let raw = readLine(), !raw.isEmpty {
                let t = Date()
                let out = try await cleaner.polish(raw, style: style)
                print(String(format: "%4.0f ms | %@", Date().timeIntervalSince(t) * 1000, raw))
                print(out.split(separator: "\n").map { "          " + $0 }.joined(separator: "\n"))
            }
        } catch { print("error: \(error)"); exit(1) }
        exit(0)
    }
    dispatchMain()
}

/// `VoicePad --ask --eval Tests/ask-cases.txt`: runs the eval cases (format in that file) through the same
/// routing, prompts, tools and session as the app, and prints pass/fail and latency for each.
func askEval(_ path: String) {
    let asker = Asker()
    Task.detached {
        do {
            try await asker.load()
            let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map(String.init)
                .filter { !$0.hasPrefix("#") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let long = "This report was written in Lisbon.\n" + String(repeating: "The committee reviewed the minutes and agreed to revisit the open items next quarter. ", count: 700) + "\nThe final figure is 7,342."
            var passed = 0, times: [Double] = []
            for line in lines {
                let halves = line.components(separatedBy: " => ")
                let parts = halves[0].replacingOccurrences(of: "\\n", with: "\n").components(separatedBy: " ||| ")
                let selection = parts.count > 1 ? (parts[0] == "@long" ? long : parts[0]) : "", spoken = parts.last!
                let expect = (halves.count > 1 ? halves[1] : "").split(separator: ";").map { String($0.drop { $0 == " " }) }
                let web = expect.contains("web")
                if !expect.contains("follow") { try await asker.newSession() }
                let intent = Ask.intent(spoken, selected: !selection.isEmpty)
                let tools = intent == .edit ? [] : Tools.offer(spoken, selection: selection, web: web, today: Ask.day(Date()))
                let text = Ask.prompt(spoken, selection: selection, intent: intent, me: "Sam", web: web, tools: !tools.isEmpty)
                let box = Toolbox(web: web)
                final class Log: @unchecked Sendable { var calls: [String] = [] }
                let log = Log()
                let limit = intent == .edit ? min(4096, selection.count / 3 + 256) : 768
                let t = Date()
                let answer = try await asker.ask(text, session: intent == .ask, tools: tools, run: { c in
                    let r = await box.run(c); log.calls.append(Tools.compact(c, r)); return r
                }, maxTokens: limit)
                let ms = Date().timeIntervalSince(t) * 1000; times.append(ms)
                var why: [String] = []
                for e in expect where !e.isEmpty && e != "web" && e != "follow" {
                    if let route = Ask.Intent(rawValue: e) { if route != intent { why.append("routed to \(intent.rawValue), not \(e)") }; continue }
                    let alts = e.dropFirst().split(separator: "|").map { $0.lowercased() }
                    let hit = alts.contains { answer.lowercased().contains($0) }
                    if e.hasPrefix("+"), !hit { why.append("missing \(e.dropFirst())") }
                    if e.hasPrefix("-"), hit { why.append("contains \(e.dropFirst())") }
                }
                if why.isEmpty { passed += 1 }
                print(String(format: "%@ %5.0f ms  %-5@ %@", why.isEmpty ? "PASS" : "FAIL", ms, intent.rawValue, String(halves[0].suffix(90))))
                if !why.isEmpty {
                    print("       " + why.joined(separator: ", "))
                    print("       → " + answer.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(240))
                    for c in log.calls { print("       tool: " + c.prefix(200)) }
                }
            }
            let sorted = times.sorted()
            print(String(format: "\n%d / %d passed · median %.0f ms · slowest %.0f ms", passed, lines.count, sorted[sorted.count / 2], sorted.last ?? 0))
        } catch { print("error: \(error)"); exit(1) }
        exit(0)
    }
    dispatchMain()
}

/// `VoicePad --ask [raw|session] < cases.txt`: each line is `selection ||| spoken request` (or just the request)
/// and runs the whole Ask path: routing, prompt, answer, with timings. `session` keeps one conversation across
/// the lines (compacting as the app does); `raw` sends each line to LFM3 as a bare one-turn chat instead
/// (Tests/lfm3-parity.txt compares those with Python mlx-vlm).
func askTest() {
    let asker = Asker(), args = CommandLine.arguments
    let raw = args.contains("raw"), session = args.contains("session")
    final class First: @unchecked Sendable { var at: Date? }
    Task.detached {
        do {
            var t = Date()
            try await asker.load()
            print(String(format: "loaded in %.1f s", Date().timeIntervalSince(t)))
            var n = 0
            while let line = readLine() {
                if line.isEmpty || line.hasPrefix("#") { continue }
                n += 1
                let parts = line.replacingOccurrences(of: "\\n", with: "\n").components(separatedBy: " ||| ")
                let selection = parts.count > 1 ? parts[0] : "", spoken = parts.last!
                let intent = raw ? Ask.Intent.ask : Ask.intent(spoken, selected: !selection.isEmpty)
                let text = raw ? spoken : Ask.prompt(spoken, selection: selection, intent: intent)
                t = Date()
                let first = First()
                let answer = try await asker.ask(text, session: session, maxTokens: 300) { _ in if first.at == nil { first.at = Date() } }
                let total = Date().timeIntervalSince(t), tokens = await asker.count(answer)
                print(String(format: "%4.0f ms first | %5.0f ms | %3.0f tok/s | %@ | %@", (first.at ?? Date()).timeIntervalSince(t) * 1000,
                             total * 1000, Double(tokens) / total, raw ? "raw" : intent.rawValue, String(line.prefix(140))))
                print(answer.split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }.joined(separator: "\n"))
                if session {
                    let before = await asker.used
                    t = Date()
                    try await asker.compact()
                    let after = await asker.used
                    print(String(format: "    [turn %d · %d / %d tokens · GPU peak %.2f GB%@]", n, after, Ask.budget, Double(Memory.peakMemory) / 1e9,
                                 after < before ? String(format: " · compacted from %d in %.1f s", before, Date().timeIntervalSince(t)) : ""))
                }
            }
        } catch { print("error: \(error)"); exit(1) }
        exit(0)
    }
    dispatchMain()
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = AppModel()
    private var item: NSStatusItem?
    private let panel = FloatingPanel(key: true), pill = FloatingPanel(), cardPanel = FloatingPanel()
    private var outsideClick: Any?
    private var pads: PadsServer?

    func applicationDidFinishLaunching(_ n: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength); self.item = item
        item.button?.target = self; item.button?.action = #selector(togglePanel)
        let host = NSHostingView(rootView: MenuBarView(model: model).glass(22))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        pill.contentView = NSHostingView(rootView: Pill(model: model))
        let card = NSHostingView(rootView: AnswerCard(model: model)); card.sizingOptions = [.intrinsicContentSize]
        cardPanel.contentView = card
        model.onChange = { [weak self] in self?.refresh() }
        model.meeting.onChange = { [weak self] in self?.refresh() }
        model.meeting.onOpen = { [weak self] in self?.openMeetings($0) }
        model.start()
        model.updater.onChange = { [weak model] in guard let model else { return }; model.update = model.updater.state }
        model.updater.installWhenReady = CommandLine.arguments.contains("--update-now")
        if model.autoUpdate { model.updater.start() }
        let model = model
        pads = PadsServer { method, params in try await model.serve(method, params) }
        pads?.start()
        refresh()
        if !model.permission || !model.micAllowed { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.openPanel() } }
    }

    private func refresh() {
        let symbol = switch model.phase {
        case .listening: "waveform.circle.fill"
        case .thinking: "ellipsis.circle.fill"
        default: "waveform"
        }
        item?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "VoicePad")
        item?.button?.appearsDisabled = model.phase == .loading
        let busy = model.phase == .listening || model.phase == .thinking
        pill.ignoresMouseEvents = busy           // clickable only while it offers Copy, Undo or New
        if busy || model.justTyped != nil || model.canUndo || model.card { showPill() } else { pill.orderOut(nil) }
        if model.card { showCard() } else { cardPanel.orderOut(nil) }
        if panel.isVisible, let v = panel.contentView { place(v.fittingSize) }
    }

    /// Bottom centre of the screen the user is working on (the one with the mouse), above the Dock.
    private func showPill() {
        guard let v = pill.contentView else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        let size = v.fittingSize
        pill.setFrame(NSRect(x: area.midX - size.width / 2, y: area.minY + 24, width: size.width, height: size.height), display: true)
        pill.orderFrontRegardless()
    }

    /// Just above the pill, growing upward as the answer streams in.
    private func showCard() {
        guard let v = cardPanel.contentView else { return }
        let size = v.fittingSize, base = pill.frame
        cardPanel.setFrame(NSRect(x: base.midX - size.width / 2, y: base.maxY + 10, width: size.width, height: size.height), display: true)
        cardPanel.orderFrontRegardless()
    }

    private var meetings: (window: NSWindow, model: MeetingsModel)?
    /// The Meetings window: every meeting's notes, transcript and graph.
    private func openMeetings(_ notes: URL?) {
        closePanel()
        let m = meetings ?? {
            let model = MeetingsModel(vault: Vault(root: Meeting.vault))
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 700),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "Meetings"; w.isReleasedWhenClosed = false; w.center(); w.setFrameAutosaveName("Meetings")
            return (w, model)
        }()
        // The view is dropped on close (windowWillClose), so nothing reads the folder while the window is shut.
        if m.window.contentView as? NSHostingView<MeetingsView> == nil {
            m.window.contentView = NSHostingView(rootView: MeetingsView(model: m.model, meeting: model.meeting)); m.window.delegate = self
        }
        meetings = m
        m.model.refresh()
        if let notes { m.model.select(notes.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent) }
        NSApp.activate(ignoringOtherApps: true); m.window.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ n: Notification) { meetings?.window.contentView = NSView() }

    private func openPanel() {
        NSApp.activate(ignoringOtherApps: true)
        if let v = panel.contentView { place(v.fittingSize) }
        panel.makeKeyAndOrderFront(nil)
        if outsideClick == nil {
            outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.closePanel() }
        }
    }
    private func closePanel() {
        panel.orderOut(nil)
        if let m = outsideClick { NSEvent.removeMonitor(m); outsideClick = nil }
    }
    /// Pins the panel's top just under the menu-bar icon, so it only ever grows downward.
    private func place(_ size: CGSize) {
        guard let bar = item?.button?.window, let screen = bar.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let x = min(max(bar.frame.midX - size.width / 2, area.minX + 8), area.maxX - size.width - 8)
        panel.setFrame(NSRect(x: x, y: bar.frame.minY - 6 - size.height, width: size.width, height: size.height), display: true)
    }
    /// ⌥-click shows the debug line (memory, models, session tokens).
    @objc private func togglePanel() {
        if NSEvent.modifierFlags.contains(.option) { model.debug.toggle() }
        model.refreshDebug()
        panel.isVisible ? closePanel() : openPanel()
    }
    func applicationWillTerminate(_ n: Notification) { pads?.stop() }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { openPanel(); return true }
}

/// Borderless, never steals focus from the app being dictated into, visible on every Space.
/// Only the menu panel takes keyboard focus: the pill and the card must leave it with the app they paste into.
final class FloatingPanel: NSPanel {
    private let key: Bool
    init(key: Bool = false) {
        self.key = key
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .popUpMenu; isOpaque = false; backgroundColor = .clear; hasShadow = true
        // Panels hide when their app deactivates by default: this one must stay over whatever app is in front,
        // on every Space and over full-screen apps.
        hidesOnDeactivate = false
        isReleasedWhenClosed = false; collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
    override var canBecomeKey: Bool { key }
}

/// `VoicePad --render-menu out.png [dark]`: draws the menu panel to a PNG, for design work without clicking.
@MainActor func renderMenu(to path: String) {
    let dark = CommandLine.arguments.contains("dark")
    let model = AppModel(); model.last = "Can you send me the quarterly numbers by Friday? I need them for the board meeting."
    if CommandLine.arguments.contains("pill") {   // finished answers: plain, with Replace, with New, with both at 70% full
        let states: [(Bool, Double?)] = [(false, nil), (true, nil), (false, 0.2), (true, 0.7)]
        let rows = VStack(alignment: .leading, spacing: 12) {
            ForEach(states.indices, id: \.self) { i in
                let m = AppModel(); let _ = m.previewAnswer(replace: states[i].0, session: states[i].1)
                Pill(model: m)
            }
        }.padding(20).background(dark ? Color(white: 0.16) : Color(white: 0.96)).environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: rows), size = host.fittingSize   // a real view: ImageRenderer skips controls
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        w.contentView = host; host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!; host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)); exit(0)
    }
    if let i = CommandLine.arguments.firstIndex(of: "meetings"), i + 1 < CommandLine.arguments.count {   // a vault; then a link to open, "all"
        let m = MeetingsModel(vault: Vault(root: URL(fileURLWithPath: CommandLine.arguments[i + 1])))
        for a in CommandLine.arguments.dropFirst(i + 2) where a != "dark" { if a == "all" { m.everything = true } else { m.open(a) } }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: MeetingsView(model: m, meeting: model.meeting)); w.contentView = host
        host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date() + 0.5)
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!; host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)); exit(0)
    }
    let view = MenuBarView(model: model).background(dark ? Color(white: 0.16) : Color(white: 0.96))
        .environment(\.colorScheme, dark ? .dark : .light)
    let r = ImageRenderer(content: view); r.scale = 2
    guard let cg = r.cgImage, let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { exit(1) }
    try? png.write(to: URL(fileURLWithPath: path)); exit(0)
}
