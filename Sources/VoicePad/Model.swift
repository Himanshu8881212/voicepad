import AppKit
import ApplicationServices
import AVFoundation
import ServiceManagement

/// Watches the trigger key everywhere, records, transcribes with Phonon-2, cleans up with S1-mini and
/// types the result at the caret.
final class AppModel: ObservableObject {
    enum Phase: Equatable { case loading, ready, listening, thinking, failed(String) }

    @Published private(set) var phase = Phase.loading
    @Published private(set) var handsFree = false
    @Published private(set) var permission = AXIsProcessTrusted()
    @Published private(set) var micAllowed = Voice.micAllowed
    @Published private(set) var loginEnabled = SMAppService.mainApp.status == .enabled
    @Published var last = ""
    /// Shown as a Copy button in the pill for a few seconds after typing, in case the paste went nowhere
    /// (a dialog took focus, no text field was active).
    @Published private(set) var justTyped: String?
    private(set) var copyUntil = Date.distantPast
    static let copyWindow: TimeInterval = 5
    @Published var key: TriggerKey {
        didSet { UserDefaults.standard.set(key.rawValue, forKey: "key"); trigger = Trigger(); resetKeyState() }
    }
    /// S1-mini's style settings, chosen in the menu.
    @Published var styling: String { didSet { UserDefaults.standard.set(styling, forKey: "styling") } }
    @Published var lists: Bool { didSet { UserDefaults.standard.set(lists, forKey: "lists") } }
    @Published var email: Bool { didSet { UserDefaults.standard.set(email, forKey: "email") } }
    var style: Polish.Style { .init(styling: styling, lists: lists, email: email) }
    var onChange: (() -> Void)?

    let voice = Voice()
    private let cleaner = Cleaner()
    private var voiceReady = false, cleanerDone = false
    private var trigger = Trigger()
    private var keyDown = false
    private var monitors: [Any] = []
    private var timer: Timer?
    private var queue: Task<Void, Never>?        // dictations finish in the order they were spoken
    private var pending = 0

    init() {
        let d = UserDefaults.standard
        key = TriggerKey(rawValue: d.string(forKey: "key") ?? "") ?? .leftControl
        styling = d.string(forKey: "styling") ?? "semi-formal"
        lists = d.object(forKey: "lists") as? Bool ?? true
        email = d.bool(forKey: "email")
    }

    func start() {
        let t0 = Date()
        voice.load { [weak self] error in
            NSLog("VoicePad: Phonon-2 %@ in %.1f s", error.map { "failed: \($0)" } ?? "ready", Date().timeIntervalSince(t0))
            guard let self else { return }
            if let error { self.phase = .failed(error.localizedDescription) } else { self.voiceReady = true; self.refreshPhase() }
        }
        Task.detached(priority: .userInitiated) { [cleaner] in
            let failed: Bool
            do { try await cleaner.load(); failed = false; NSLog("VoicePad: S1-mini ready in %.1f s", Date().timeIntervalSince(t0)) } catch { failed = true; NSLog("VoicePad: S1-mini unavailable, plain text only: \(error)") }
            await MainActor.run { self.cleanerDone = true; self.refreshPhase() }
        }
        installMonitors()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
    }

    var ready: Bool { voiceReady && cleanerDone }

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
        let now = ProcessInfo.processInfo.systemUptime
        switch e.type {
        case .flagsChanged where e.keyCode == key.keyCode:
            let down = e.modifierFlags.rawValue & key.mask != 0
            guard down != keyDown else { return }
            keyDown = down
            act(down ? trigger.press(at: now) : trigger.release(at: now))
        case .keyDown where e.keyCode == 53: act(trigger.escape())
        default: act(trigger.other(at: now, click: e.type != .keyDown))
        }
    }

    private func resetKeyState() { keyDown = false; if voice.recording { voice.cancel() }; settle() }

    private func act(_ a: Trigger.Action) {
        handsFree = trigger.handsFree
        switch a {
        case .none: break
        case .start:
            // Allowed while the models load: the transcription queues behind Phonon-2's loading.
            guard permission else { trigger = Trigger(); return }
            if voice.start() { phase = .listening; let c = cleaner; Task.detached(priority: .utility) { await c.warmUp() } } else { trigger = Trigger(); NSSound.beep(); micAllowed = Voice.micAllowed }
        case .cancel:
            voice.cancel(); settle()
        case .finish:
            let audio = voice.stop()
            phase = .thinking; pending += 1
            let previous = queue, style = style
            queue = Task { @MainActor [weak self] in
                await previous?.value
                guard let self else { return }
                do {
                    let raw = try await self.voice.transcribe(audio)
                    let t = Date()
                    let text = raw.isEmpty ? "" : try await self.cleaner.polish(raw, style: style)
                    NSLog("VoicePad: %d words, clean-up %.0f ms", Polish.tokens(raw).count, Date().timeIntervalSince(t) * 1000)
                    if !text.isEmpty { Insert.text(text); self.last = text; self.offerCopy(text) }
                } catch { NSLog("VoicePad: \(error)"); NSSound.beep() }
                self.pending -= 1; self.settle()
            }
        }
        onChange?()
    }

    /// Back to ready once nothing is recording; stays on "thinking" while a dictation is still in flight.
    private func settle() {
        handsFree = trigger.handsFree
        if case .failed = phase { return }
        if voice.recording { phase = .listening; return }
        if pending > 0 { phase = .thinking; onChange?(); return }
        guard ready else { phase = .loading; return }
        phase = .ready
        onChange?()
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
            guard let self, self.justTyped == text else { return }      // a newer dictation owns the pill now
            self.justTyped = nil; self.onChange?()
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
