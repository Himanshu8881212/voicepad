import AppKit
import AVFoundation
import SwiftUI

@main
struct VoicePadApp {
    static func main() {
        if CommandLine.arguments.contains("--clean") { cleanTest(); return }
        if CommandLine.arguments.contains("--ask") { askTest(); return }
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

/// `VoicePad.app/Contents/MacOS/VoicePad --transcribe clip.wav`: the whole voice → text path without the UI,
/// with timings. Run by test-e2e.command on clips made with `say`.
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
            try await cleaner.load()
            var t = Date()
            let raw = try await voice.transcribe(audio); let stt = Date().timeIntervalSince(t); t = Date()
            let clean = try await cleaner.polish(raw); let llm = Date().timeIntervalSince(t)
            print(String(format: "phonon %.0f ms | s1-mini %.0f ms", stt * 1000, llm * 1000))
            print("raw:   \(raw)"); print("clean: \(clean)")
        } catch { print("error: \(error)"); exit(1) }
        exit(0)
    }
    dispatchMain()      // model loading reports back on the main queue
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

/// `VoicePad --ask < prompts.txt`: each line is a one-turn chat with LFM3 (greedy, thinking off); prints the
/// answer with timings. Tests/lfm3-parity.txt holds the same prompts run through Python mlx-vlm.
func askTest() {
    let asker = Asker()
    Task.detached {
        do {
            var t = Date()
            try await asker.load()
            print(String(format: "loaded in %.1f s", Date().timeIntervalSince(t)))
            while let line = readLine(), !line.isEmpty {
                let q = line.replacingOccurrences(of: "\\n", with: "\n")
                try await asker.reset()
                t = Date()
                final class First: @unchecked Sendable { var at: Date? }
                let first = First()
                let answer = try await asker.reply(to: Chat.bos + Chat.user(q) + Chat.reply, maxTokens: 200) { _ in if first.at == nil { first.at = Date() } }
                let total = Date().timeIntervalSince(t), n = await asker.count(answer)
                print(String(format: "%4.0f ms first | %5.0f ms | %3.0f tok/s | %@", (first.at ?? Date()).timeIntervalSince(t) * 1000,
                             total * 1000, Double(n) / total, line))
                print(answer.split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }.joined(separator: "\n"))
            }
        } catch { print("error: \(error)"); exit(1) }
        exit(0)
    }
    dispatchMain()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var item: NSStatusItem?
    private let panel = FloatingPanel(), pill = FloatingPanel()
    private var outsideClick: Any?

    func applicationDidFinishLaunching(_ n: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength); self.item = item
        item.button?.target = self; item.button?.action = #selector(togglePanel)
        let host = NSHostingView(rootView: MenuBarView(model: model).glass(22))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        pill.contentView = NSHostingView(rootView: Pill(model: model))
        model.onChange = { [weak self] in self?.refresh() }
        model.start()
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
        pill.ignoresMouseEvents = busy           // clickable only while it offers Copy
        if busy || model.justTyped != nil { showPill() } else { pill.orderOut(nil) }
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
    @objc private func togglePanel() { panel.isVisible ? closePanel() : openPanel() }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { openPanel(); return true }
}

/// Borderless, never steals focus from the app being dictated into, visible on every Space.
final class FloatingPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .popUpMenu; isOpaque = false; backgroundColor = .clear; hasShadow = true
        // Panels hide when their app deactivates by default: this one must stay over whatever app is in front,
        // on every Space and over full-screen apps.
        hidesOnDeactivate = false
        isReleasedWhenClosed = false; collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
    override var canBecomeKey: Bool { true }
}

/// `VoicePad --render-menu out.png [dark]`: draws the menu panel to a PNG, for design work without clicking.
@MainActor func renderMenu(to path: String) {
    let dark = CommandLine.arguments.contains("dark")
    let model = AppModel(); model.last = "Can you send me the quarterly numbers by Friday? I need them for the board meeting."
    let view = MenuBarView(model: model).background(dark ? Color(white: 0.16) : Color(white: 0.96))
        .environment(\.colorScheme, dark ? .dark : .light)
    let r = ImageRenderer(content: view); r.scale = 2
    guard let cg = r.cgImage, let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { exit(1) }
    try? png.write(to: URL(fileURLWithPath: path)); exit(0)
}
