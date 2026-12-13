import AppKit
import ApplicationServices
import AVFoundation
import ServiceManagement

/// Watches the two keys everywhere. Dictate: records, transcribes with Phonon-2, cleans up with S1-mini and
/// types the result at the caret. Ask: the same recording goes to LFM3 with whatever was selected, and the
/// answer replaces the selection, is typed at the caret, or is shown on a card.
final class AppModel: ObservableObject {
    enum Phase: Equatable { case loading, ready, listening, thinking, failed(String) }
    enum Mode { case dictate, ask }

    @Published private(set) var phase = Phase.loading
    /// What the current (or last) recording is for.
    @Published private(set) var mode = Mode.dictate
    @Published private(set) var handsFree = false
    @Published private(set) var permission = AXIsProcessTrusted()
    @Published private(set) var micAllowed = Voice.micAllowed
    @Published private(set) var loginEnabled = SMAppService.mainApp.status == .enabled
    @Published var last = ""
    /// Shown as a Copy button in the pill for a few seconds after typing, in case the paste went nowhere
    /// (a dialog took focus, no text field was active).
    @Published private(set) var justTyped: String?
    /// After an edit replaced the selection: Undo, for the same few seconds.
    @Published private(set) var canUndo = false
    private(set) var copyUntil = Date.distantPast
    static let copyWindow: TimeInterval = 5

    // The answer card.
    @Published var card = false
    @Published private(set) var question = ""
    @Published var answer = ""
    @Published private(set) var answering = false
    /// The answer can replace what was selected when the question was asked.
    @Published private(set) var replaceable = false
    /// How full the Ask session's context is, 0…1 (the ring around New).
    @Published var sessionFill = 0.0
    @Published var hasSession = false
    /// A finished answer stays for as long as it takes to read, then goes like the Copy button (the ring
    /// in the pill shows the time left). Hovering over the card or the pill holds it.
    private(set) var cardUntil = Date.distantPast, cardWindow: TimeInterval = 1
    var cardHover = false
    @Published private(set) var answerCopied = false

    @Published var key: TriggerKey {
        didSet {
            if key == askKey { askKey = oldValue }
            UserDefaults.standard.set(key.rawValue, forKey: "key"); trigger = Trigger(); resetKeyState()
        }
    }
    @Published var askKey: TriggerKey {
        didSet {
            if askKey == key { key = oldValue }
            UserDefaults.standard.set(askKey.rawValue, forKey: "askKey"); askTrigger = Trigger(); resetKeyState()
        }
    }
    /// S1-mini's styling, chosen in the menu. Lists are always on; email layout follows the app in front.
    @Published var styling: String { didSet { UserDefaults.standard.set(styling, forKey: "styling") } }
    /// Keep LFM3 in memory (on by default). Off: it loads when the Ask key goes down and leaves after 2 idle minutes.
    @Published var keepReady: Bool {
        didSet {
            UserDefaults.standard.set(keepReady, forKey: "keepReady")
            if keepReady { idleUnload?.cancel(); loadAsker() } else { scheduleUnload() }
        }
    }
    /// Web lookups (off by default): web search, page reading and currency rates. Nothing leaves the Mac otherwise.
    @Published var web: Bool { didSet { UserDefaults.standard.set(web, forKey: "web") } }
    /// Optional: the user's own SearXNG server, asked first.
    @Published var searx: String { didSet { UserDefaults.standard.set(searx, forKey: "searx") } }
    /// Where the current request's web lookups went, for the pill.
    @Published private(set) var webVia: String?
    /// ⌥-click on the menu-bar icon: memory and model details.
    @Published var debug = false
    @Published private(set) var debugLine = ""
    /// Updates from GitHub Releases, as in CodePad (on by default; the menu turns it off).
    @Published var update = Updater.State.idle
    @Published var autoUpdate = true {
        didSet { UserDefaults.standard.set(autoUpdate, forKey: "autoUpdate"); if autoUpdate { updater.start() } else { updater.stop() } }
    }
    let updater = Updater()
    var onChange: (() -> Void)?

    let voice = Voice()
    let cleaner = Cleaner()
    let asker = Asker()
    lazy var meeting = Meeting(voice: voice, asker: asker)
    private var voiceReady = false, cleanerDone = false
    private var s1Loaded = false, lfmLoaded = false
    private var trigger = Trigger(), askTrigger = Trigger()
    private var keyDown = false, askDown = false
    private var monitors: [Any] = []
    private var timer: Timer?
    private var queue: Task<Void, Never>?        // requests finish in the order they were spoken
    private var pending = 0
    private var front = Selection()               // app and window when dictation started
    private var capture: Task<Selection, Never>?  // what was selected when the Ask key went down
    private var idleUnload: DispatchWorkItem?
    private var pressure: DispatchSourceMemoryPressure?

    init() {
        let d = UserDefaults.standard
        key = TriggerKey(rawValue: d.string(forKey: "key") ?? "") ?? .leftControl
        askKey = TriggerKey(rawValue: d.string(forKey: "askKey") ?? "") ?? .rightOption
        styling = d.string(forKey: "styling") ?? "semi-formal"
        keepReady = true      // no switch: always on (the user wants every feature on, no settings)
        web = true
        searx = d.string(forKey: "searx") ?? ""
        if askKey == key { askKey = key == .rightOption ? .rightCommand : .rightOption }
    }

    func start() {
        if !loginEnabled { setLogin(true) }   // always opens at login; no switch
        let t0 = Date()
        voice.load { [weak self] error in
            NSLog("VoicePad: Phonon-2 %@ in %.1f s", error.map { "failed: \($0)" } ?? "ready", Date().timeIntervalSince(t0))
            guard let self else { return }
            if let error { self.phase = .failed(error.localizedDescription) } else { self.voiceReady = true; self.refreshPhase() }
        }
        Task.detached(priority: .userInitiated) { [cleaner] in
            var ok = false
            do { try await cleaner.load(); ok = true; NSLog("VoicePad: S1-mini ready in %.1f s", Date().timeIntervalSince(t0)) } catch { NSLog("VoicePad: S1-mini unavailable, plain text only: \(error)") }
            await MainActor.run {
                self.cleanerDone = true; self.s1Loaded = ok; self.refreshPhase()
                if self.keepReady { self.loadAsker() }        // after S1-mini, so dictation is ready first
            }
        }
        installMonitors()
        watchMemory()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
    }

    var ready: Bool { voiceReady && cleanerDone }
    var style: Polish.Style { .init(styling: styling, lists: true, email: Polish.isEmail(bundle: front.bundle, window: front.window)) }

    private func refreshPhase() {
        if case .failed = phase { return }
        if phase == .loading, ready { phase = .ready }
        onChange?()
    }

    // MARK: Keys

    /// Global monitors see other apps' keys (needs Accessibility); the local one sees ours.
    private func installMonitors() {
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0) }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0); return $0 }) { monitors.append(l) }
    }

    private func handle(_ e: NSEvent) {
        if e.cgEvent?.getIntegerValueField(.eventSourceUserData) == Insert.mark { return }     // our own ⌘C/⌘V/⌘Z
        let now = ProcessInfo.processInfo.systemUptime
        switch e.type {
        case .flagsChanged where e.keyCode == key.keyCode:
            let down = e.modifierFlags.rawValue & key.mask != 0
            guard down != keyDown else { return }
            keyDown = down
            guard !askTrigger.recording else { return }           // one recording at a time
            act(down ? trigger.press(at: now) : trigger.release(at: now), .dictate)
        case .flagsChanged where e.keyCode == askKey.keyCode:
            let down = e.modifierFlags.rawValue & askKey.mask != 0
            guard down != askDown else { return }
            askDown = down
            guard !trigger.recording else { return }
            act(down ? askTrigger.press(at: now) : askTrigger.release(at: now), .ask)
        case .keyDown where e.keyCode == 53:
            act(trigger.escape(), .dictate); act(askTrigger.escape(), .ask)
            if card, !answering { dismissCard() }
        default:
            let click = e.type != .keyDown
            act(trigger.other(at: now, click: click), .dictate); act(askTrigger.other(at: now, click: click), .ask)
        }
    }

    private func resetKeyState() { keyDown = false; askDown = false; if voice.recording { voice.cancel() }; settle() }

    private func act(_ a: Trigger.Action, _ m: Mode) {
        handsFree = trigger.handsFree || askTrigger.handsFree
        switch a {
        case .none: return
        case .start:
            // Allowed while the models load: the transcription queues behind Phonon-2's loading.
            guard permission else { trigger = Trigger(); askTrigger = Trigger(); return }
            mode = m
            card = false; justTyped = nil; canUndo = false
            front = Selection.frontmost()
            if m == .ask {
                // Read the selection now, before the user speaks; load LFM3 meanwhile if it isn't in memory.
                capture = Task { @MainActor in await Selection.capture() }
                idleUnload?.cancel(); loadAsker()
            }
            if voice.start() {
                phase = .listening
                let c = cleaner; Task.detached(priority: .utility) { await c.warmUp() }
            } else { trigger = Trigger(); askTrigger = Trigger(); NSSound.beep(); micAllowed = Voice.micAllowed }
        case .cancel:
            voice.cancel(); settle()
        case .finish:
            let audio = voice.stop()
            phase = .thinking; pending += 1
            let previous = queue, style = style, selection = m == .ask ? capture : nil
            queue = Task { @MainActor [weak self] in
                await previous?.value
                guard let self else { return }
                do {
                    let raw = try await self.voice.transcribe(audio)
                    if m == .ask, !raw.isEmpty {
                        try await self.ask(raw, selection: await selection?.value ?? Selection())
                    } else {
                        let t = Date()
                        let text = raw.isEmpty ? "" : try await self.cleaner.polish(raw, style: style)
                        NSLog("VoicePad: %d words, clean-up %.0f ms", Polish.tokens(raw).count, Date().timeIntervalSince(t) * 1000)
                        if !text.isEmpty { Insert.text(text); self.last = text; self.offerCopy(text) }
                    }
                } catch { NSLog("VoicePad: \(error)"); NSSound.beep(); self.answering = false }
                self.pending -= 1; self.settle()
            }
        }
        onChange?()
    }

    /// Back to ready once nothing is recording; stays on "thinking" while a request is still in flight.
    private func settle() {
        handsFree = trigger.handsFree || askTrigger.handsFree
        if case .failed = phase { return }
        if voice.recording { phase = .listening; return }
        if pending > 0 { phase = .thinking; onChange?(); return }
        guard ready else { phase = .loading; return }
        phase = .ready
        onChange?()
    }

    // MARK: Ask

    private var hot: Bool { ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue }

    @MainActor private func ask(_ spoken: String, selection: Selection) async throws {   // UI and typing: main thread after every await
        let intent = Ask.intent(spoken, selected: !selection.text.isEmpty)
        let me = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        if !(await asker.loaded) { try await asker.load(); lfmLoaded = true }
        // Edits are as long as what they rewrite; answers are short, and shorter still when the Mac runs hot.
        let limit = intent == .edit ? min(4096, selection.text.count / 3 + 256) : hot ? 300 : 768
        let onCard = intent == .ask || (intent == .write && !selection.text.isEmpty)
        if onCard {
            question = spoken; answer = ""; answering = true; replaceable = !selection.text.isEmpty; card = true; onChange?()
        }
        webVia = nil
        let tools = intent == .edit ? [] : Tools.offer(spoken, selection: selection.text, web: web, today: Ask.day(Date()))
        let text = Ask.prompt(spoken, selection: selection.text, intent: intent, me: me, web: web, tools: !tools.isEmpty)
        let box = Toolbox(web: web, searx: URL(string: searx.trimmingCharacters(in: .whitespaces)).flatMap { $0.scheme?.hasPrefix("http") == true ? $0 : nil },
                          pages: hot ? 1 : 3, onWeb: { via in DispatchQueue.main.async { self.webVia = via; self.onChange?() } })
        let t = Date()
        let result = try await asker.ask(text, session: intent == .ask, tools: tools, run: { await box.run($0) }, maxTokens: limit) { piece in
            guard onCard else { return }
            DispatchQueue.main.async { self.answer += piece; self.onChange?() }
        }
        NSLog("VoicePad: Ask (%@) %.0f ms", intent.rawValue, Date().timeIntervalSince(t) * 1000)
        if onCard {
            answer = result; answering = false; holdCard()
        } else if !result.isEmpty {
            Insert.text(result, space: intent != .edit)
            last = result
            if intent == .edit { offerUndo() } else { offerCopy(result) }
        }
        if intent == .ask { await afterAsk() }
        if !keepReady { scheduleUnload() }
    }

    /// Compacts the session in the background once an answer is in, never while the user waits.
    @MainActor private func afterAsk() async {
        hasSession = true
        sessionFill = await asker.fill
        onChange?()                          // New joins the pill: it must be resized for it
        guard !hot else { return }          // compaction waits until the Mac cools down
        let asker = asker
        Task.detached(priority: .utility) {
            try? await asker.compact()
            let fill = await asker.fill
            await MainActor.run { self.sessionFill = fill; self.onChange?() }
        }
    }

    func newSession() {
        hasSession = false; sessionFill = 0; card = false; onChange?()
        let asker = asker; Task { try? await asker.newSession() }
    }
    func dismissCard() { card = false; onChange?() }
    func copyAnswer() {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(answer, forType: .string)
        answerCopied = true; onChange?()
    }

    /// `--render-menu out.png pill`: a finished answer, to draw the pill.
    func previewAnswer(replace: Bool, session: Double?) {
        card = true; answering = false; replaceable = replace; hasSession = session != nil; sessionFill = session ?? 0
        cardWindow = 10; cardUntil = Date() + 6
    }

    /// About 200 words a minute, at least 8 s.
    static func readTime(_ text: String) -> TimeInterval { max(8, Double(text.split(whereSeparator: \.isWhitespace).count) / 3.3) }
    private func holdCard() {
        answerCopied = false
        cardWindow = Self.readTime(answer); cardUntil = Date() + cardWindow
        onChange?()                          // the pill swaps "thinking" for the answer's actions: resize it
        tickCard()
    }
    private func tickCard() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.card, !self.answering else { return }
            if self.cardHover { self.cardUntil = max(self.cardUntil, Date() + 2) }
            if Date() >= self.cardUntil { self.dismissCard() } else { self.tickCard() }
        }
    }
    func insertAnswer(replacing: Bool) { card = false; onChange?(); Insert.text(answer, space: !replacing); last = answer }
    func undo() { Insert.press("z"); canUndo = false; onChange?() }

    // MARK: Pads (CodePad)

    /// Requests from other Pads apps over the local socket (docs/pads-protocol.md). They use the user's
    /// style and web setting, and never touch the user's own Ask session.
    func serve(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        func fail(_ s: String) -> NSError { NSError(domain: "VoicePad", code: 10, userInfo: [NSLocalizedDescriptionKey: s]) }
        switch method {
        case "transcribe":
            guard let b64 = params["audio"] as? String, let data = Data(base64Encoded: b64) else { throw fail("audio: base64 of 16 kHz mono float32 little-endian samples") }
            let audio = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            let raw = try await voice.transcribe(audio)
            let style = await MainActor.run { Polish.Style(styling: styling, lists: true, email: false) }
            let text = raw.isEmpty ? "" : try await cleaner.polish(raw, style: style)
            return ["text": text, "raw": raw]
        case "polish_prompt":
            guard let text = params["text"] as? String else { throw fail("text missing") }
            if !(await asker.loaded) { try await asker.load() }
            let prompt = try await asker.ask(Ask.agentPrompt(text, context: params["context"] as? String ?? ""), session: false, maxTokens: 1024)
            return ["prompt": prompt]
        case "ask":
            guard let q = params["question"] as? String else { throw fail("question missing") }
            let context = params["context"] as? String ?? ""
            let web = await MainActor.run { self.web }, searx = await MainActor.run { self.searx }
            if !(await asker.loaded) { try await asker.load() }
            let tools = Tools.offer(q, selection: context, web: web, today: Ask.day(Date()))
            let box = Toolbox(web: web, searx: URL(string: searx), pages: 3)
            let answer = try await asker.ask(Ask.prompt(q, selection: context, intent: .ask, web: web, tools: !tools.isEmpty), session: false, tools: tools,
                                             run: { await box.run($0) }, maxTokens: 768)
            return ["answer": answer]
        default:
            throw fail("unknown method \(method): transcribe, polish_prompt or ask")
        }
    }

    // MARK: Memory

    private func loadAsker() {
        let asker = asker
        Task.detached(priority: .userInitiated) {
            let t = Date()
            do { try await asker.load(); await MainActor.run { self.lfmLoaded = true }; NSLog("VoicePad: LFM3 ready in %.1f s", Date().timeIntervalSince(t)) }
            catch { NSLog("VoicePad: LFM3 unavailable: \(error)") }
        }
    }

    private func scheduleUnload() {
        idleUnload?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.unloadAsker() }
        idleUnload = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: w)
    }
    private func unloadAsker() { lfmLoaded = false; let a = asker; Task { await a.unload() } }

    /// Under memory pressure VoicePad gives memory back: LFM3 first (it reloads on the next Ask), then S1-mini
    /// (dictation types Phonon's text as heard until pressure clears).
    private func watchMemory() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            let e = src.data
            NSLog("VoicePad: memory pressure %@", e.contains(.critical) ? "critical" : e.contains(.warning) ? "warning" : "normal")
            if e.contains(.warning) || e.contains(.critical) { self.unloadAsker() }
            if e.contains(.critical) { self.s1Loaded = false; let c = self.cleaner; Task { await c.unload() } }
            if e.contains(.normal), !self.s1Loaded, self.cleanerDone {
                let c = self.cleaner
                Task.detached(priority: .utility) { try? await c.load(); await MainActor.run { self.s1Loaded = true } }
            }
        }
        src.resume(); pressure = src
    }

    /// The debug line: memory as Activity Monitor counts it, which models are in memory, the session's tokens.
    func refreshDebug() {
        guard debug else { return }
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        let gb = ok == KERN_SUCCESS ? Double(info.phys_footprint) / 1_073_741_824 : 0
        let models = [voiceReady ? "Phonon-2" : nil, s1Loaded ? "S1-mini" : nil, lfmLoaded ? "LFM3" : nil].compactMap { $0 }.joined(separator: " · ")
        let asker = asker
        Task { @MainActor in
            let used = await asker.used
            self.debugLine = String(format: "%.2f GB · %@ · %d / %d tokens", gb, models.isEmpty ? "no models" : models, used, Ask.budget)
            self.onChange?()
        }
    }

    // MARK: Permissions

    private func poll() {
        let trusted = AXIsProcessTrusted()
        if trusted != permission { permission = trusted; if trusted { installMonitors() }; onChange?() }
        if Voice.micAllowed != micAllowed { micAllowed = Voice.micAllowed; onChange?() }
    }

    /// First press: macOS's own dialog. It shows only once, so later presses open the settings pane instead.
    private var askedForAccessibility = false
    func requestAccessibility() {
        if askedForAccessibility, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url); return
        }
        askedForAccessibility = true
        permission = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    func requestMic() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { Voice.requestMic { [weak self] ok in self?.micAllowed = ok } }
        else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
    }
    func setLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { NSLog("VoicePad: Open at Login: \(error)") }
        loginEnabled = SMAppService.mainApp.status == .enabled
        if on && SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
    private func offerCopy(_ text: String) {
        copyUntil = Date() + Self.copyWindow
        justTyped = text; onChange?()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.copyWindow) { [weak self] in
            guard let self, self.justTyped == text else { return }      // a newer request owns the pill now
            self.justTyped = nil; self.onChange?()
        }
    }
    private func offerUndo() {
        copyUntil = Date() + Self.copyWindow
        canUndo = true; onChange?()
        let until = copyUntil
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.copyWindow) { [weak self] in
            guard let self, self.copyUntil == until else { return }
            self.canUndo = false; self.onChange?()
        }
    }
    func copyJustTyped() {
        guard let t = justTyped else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string)
        justTyped = nil; onChange?()
    }
    /// True for a moment after copying from the menu, for the "Copied" confirmation.
    @Published private(set) var lastCopied = false
    func copyLast() {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(last, forType: .string)
        lastCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.lastCopied = false }
    }
}
