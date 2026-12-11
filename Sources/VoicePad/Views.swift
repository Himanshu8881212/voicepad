import AppKit
import SwiftUI

// MARK: - Glass primitives (Liquid Glass on macOS 26+, material before), as in CodePad

extension View {
    @ViewBuilder func glass(_ radius: CGFloat = 20, tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            glassEffect(tint.map { .regular.tint($0) } ?? .regular, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            background((tint ?? .clear).opacity(0.25), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }
    @ViewBuilder func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }
}

// MARK: - Menu-bar panel

struct MenuBarView: View {
    @ObservedObject var model: AppModel

    static let styles: [(tag: String, name: String, hint: String)] = [
        ("casual", "Casual", "lowercase, your words as said"),
        ("semi-casual", "Relaxed", "Your phrasing, with I and I'm capitalized"),
        ("semi-formal", "Standard", "Written English, contractions kept"),
        ("formal", "Formal", "Contractions expanded: I am, cannot"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if !model.permission { fix("Keyboard access", "Needed to hear the keys and type", model.requestAccessibility) }
            if !model.micAllowed { fix("Microphone", "Needed to hear you", model.requestMic) }
            keys
            if let text = updateText { update(text) }
            if !model.last.isEmpty { last }
            section("Writing style") {
                VStack(alignment: .leading, spacing: 7) {
                    Picker("Style", selection: $model.styling) {
                        ForEach(Self.styles, id: \.tag) { Text($0.name).tag($0.tag) }
                    }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                    Text(Self.styles.first { $0.tag == model.styling }?.hint ?? "")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Text("Spoken lists become bullet points. In Mail and webmail, greeting, body and sign-off get their own lines.")
                        .font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 10)
            }
            section("Ask") {
                row("Web lookups 🌐", model.web ? "Searches Wikipedia and DuckDuckGo when a question needs it" : "Off: questions stay on this Mac") {
                    Toggle("", isOn: $model.web).labelsHidden()
                }
                if model.web {
                    TextField("Your SearXNG server (optional)", text: $model.searx)
                        .textFieldStyle(.roundedBorder).font(.system(size: 11.5)).controlSize(.small).padding(.bottom, 10)
                }
                divider
                row("Keep models ready", "Instant answers · about 1 GB more memory") { Toggle("", isOn: $model.keepReady).labelsHidden() }
            }
            section("General") {
                row("Open at login") { Toggle("", isOn: Binding(get: { model.loginEnabled }, set: { model.setLogin($0) })).labelsHidden() }
                divider
                row("Auto-update", "Checks GitHub for new releases") { Toggle("", isOn: $model.autoUpdate).labelsHidden() }
            }
            if model.debug, !model.debugLine.isEmpty {
                Text(model.debugLine).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack(alignment: .firstTextBaseline) {
                Text("On device · Phonon-2 · S1-mini by Superwhisper · LFM3 by Liquid AI")
                    .font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Quit") { NSApp.terminate(nil) }.glassButton().controlSize(.small).keyboardShortcut("q")
            }
        }
        .toggleStyle(.switch).controlSize(.small)
        .padding(18).frame(width: 330)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "waveform").font(.system(size: 13, weight: .semibold))
                .frame(width: 26, height: 26)
                .background(Circle().fill(.primary.opacity(0.07)))
            VStack(alignment: .leading, spacing: 0) {
                Text("VoicePad").font(.system(size: 14, weight: .semibold))
                Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(dot).frame(width: 6, height: 6)
                Text(status).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Capsule().fill(.primary.opacity(0.05)))
        }
    }

    /// The two things to remember, each set like a keycap, with its key chosen right there.
    private var keys: some View {
        VStack(spacing: 0) {
            keyRow(model.key, "Dictate", loading ?? "Hold to talk · double-tap for hands-free",
                   selection: $model.key, excluding: model.askKey)
            divider.padding(.leading, 56)
            keyRow(model.askKey, "Ask", "Hold to ask or write. Select text first to edit it or ask about it",
                   selection: $model.askKey, excluding: model.key)
        }
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.045)))
    }

    private var loading: String? {
        switch model.phase {
        case .loading: "First launch prepares the voice model, about a minute"
        case .failed(let why): why
        default: nil
        }
    }

    private func keyRow(_ key: TriggerKey, _ title: String, _ detail: String, selection: Binding<TriggerKey>, excluding other: TriggerKey) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(Self.glyph[key] ?? "")
                .font(.system(size: key == .fn ? 13 : 18, weight: .regular, design: .rounded))
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.background.opacity(0.7)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.12), radius: 0.5, y: 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 4)
                    Picker(title, selection: selection) {
                        ForEach(TriggerKey.allCases.filter { $0 != other }) { Text($0.name).tag($0) }
                    }.labelsHidden().fixedSize().buttonStyle(.borderless).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.vertical, 10)
    }

    /// Click anywhere on it to copy.
    private var last: some View {
        Button {
            model.copyLast()
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("LAST").font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.tertiary)
                    Spacer()
                    Label(model.lastCopied ? "Copied" : "Copy", systemImage: model.lastCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10.5, weight: .medium)).foregroundStyle(model.lastCopied ? .green : .secondary)
                        .labelStyle(.titleAndIcon)
                }
                Text(model.last).font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(3).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12).contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.045)))
        }.buttonStyle(.plain).help("Copy the last text VoicePad typed")
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.tertiary)
                .padding(.leading, 2)
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.045)))
        }
    }
    private func row<C: View>(_ title: String, _ detail: String? = nil, @ViewBuilder _ control: () -> C) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13))
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.tertiary) }
            }
            Spacer(minLength: 12); control()
        }.frame(minHeight: 36).padding(.vertical, detail == nil ? 0 : 6)
    }
    private var updateText: String? {
        switch model.update {
        case .idle: nil
        case .downloading(let v): "Downloading VoicePad \(v)…"
        case .ready(let v): "VoicePad \(v) is ready"
        case .failed(let why): "Update: \(why)"
        }
    }
    private func update(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).help(text)
            Spacer(minLength: 4)
            if case .ready = model.update {
                Button("Restart") { model.updater.installAndRestart() }.glassButton(prominent: true).controlSize(.small)
                    .help("Installs the update and reopens VoicePad")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.08)))
    }
    private var divider: some View { Rectangle().fill(.primary.opacity(0.07)).frame(height: 1) }

    private func fix(_ title: String, _ detail: String, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Circle().fill(.orange).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Allow", action: action).glassButton(prominent: true).controlSize(.small)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.orange.opacity(0.08)))
    }

    static let glyph: [TriggerKey: String] = [
        .leftControl: "⌃", .rightControl: "⌃", .leftOption: "⌥", .rightOption: "⌥",
        .leftCommand: "⌘", .rightCommand: "⌘", .rightShift: "⇧", .fn: "fn",
    ]

    private var status: String {
        switch model.phase {
        case .loading: "Preparing"
        case .ready: model.permission && model.micAllowed ? "Ready" : "Needs access"
        case .listening: model.handsFree ? "Hands-free" : "Listening"
        case .thinking: model.mode == .ask ? "Thinking" : "Typing"
        case .failed: "Unavailable"
        }
    }
    private var dot: Color {
        switch model.phase {
        case .ready: model.permission && model.micAllowed ? .green : .orange
        case .listening: model.mode == .ask ? .purple : .red
        case .thinking: .blue
        case .loading: .secondary
        case .failed: .orange
        }
    }
}

// MARK: - The pill at the bottom of the screen

struct Pill: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 10) {
            switch model.phase {
            case .listening:
                if model.mode == .ask {
                    Image(systemName: "sparkle").font(.system(size: 11, weight: .bold)).foregroundStyle(.purple)
                } else {
                    Circle().fill(.red).frame(width: 8, height: 8)
                }
                TimelineView(.animation) { _ in Meter(level: model.voice.level) }
            case .thinking:
                ProgressView().controlSize(.small)
                if model.mode == .ask {
                    // Where a web lookup went, so the user knows their question left the Mac and to whom.
                    Text(model.webVia.map { "🌐 \($0)" } ?? "Thinking").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
            default:
                if model.canUndo {
                    timed("Undo", "arrow.uturn.backward", help: "Put back the text that was there before", model.undo)
                } else if model.justTyped != nil {
                    timed("Copy", "doc.on.doc", help: "Copy what was just typed. Later: menu bar icon → Last", model.copyJustTyped)
                }
                if model.card && model.hasSession {
                    Button(action: model.newSession) {
                        HStack(spacing: 6) {
                            Ring(fill: model.sessionFill, fading: false)
                            Text("New").font(.system(size: 12, weight: .semibold))
                        }
                    }.buttonStyle(.plain)
                        .help("Start a new conversation. The ring shows how much of this one the model can still hold")
                }
            }
        }
        .padding(.horizontal, 14).frame(height: 34).glass(17)
        .fixedSize()
    }

    /// A button whose ring runs out with the time it stays.
    private func timed(_ title: String, _ icon: String, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                TimelineView(.animation) { t in
                    Ring(fill: max(0, model.copyUntil.timeIntervalSince(t.date) / AppModel.copyWindow), fading: true)
                }
                Label(title, systemImage: icon).font(.system(size: 12, weight: .semibold))
            }
        }.buttonStyle(.plain).help(help)
    }
}

private struct Ring: View {
    let fill: Double
    let fading: Bool
    var body: some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.25), lineWidth: 2)
            Circle().trim(from: 0, to: min(1, fill)).stroke(fill > 0.8 && !fading ? Color.orange : .primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }.frame(width: 14, height: 14).opacity(fading ? 0.4 + 0.6 * fill : 1)
    }
}

private struct Meter: View {
    let level: Float
    private let shape: [Float] = [0.35, 0.6, 0.85, 1, 0.85, 0.6, 0.35]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(shape.indices, id: \.self) { i in
                Capsule().fill(.primary.opacity(0.85))
                    .frame(width: 3, height: CGFloat(4 + 16 * min(1, level * shape[i] * 1.4)))
            }
        }
        .frame(height: 20).animation(.easeOut(duration: 0.08), value: level)
    }
}

// MARK: - The answer card, above the pill

struct AnswerCard: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "sparkle").font(.system(size: 10, weight: .bold)).foregroundStyle(.purple)
                Text(model.question).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                if let via = model.webVia { Text("🌐 \(via)").font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1) }
                Spacer(minLength: 8)
                Button(action: model.dismissCard) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary).help("Close (Esc)")
            }
            ScrollView {
                Text(markdown(model.answer.isEmpty && model.answering ? "…" : model.answer))
                    .font(.system(size: 13.5)).lineSpacing(2).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 320).fixedSize(horizontal: false, vertical: true)
            if !model.answering {
                HStack(spacing: 8) {
                    action("Copy", "doc.on.doc", model.copyAnswer)
                    action("Insert", "text.cursor") { model.insertAnswer(replacing: false) }
                    if model.replaceable { action("Replace", "arrow.left.arrow.right") { model.insertAnswer(replacing: true) } }
                    Spacer()
                }
            }
        }
        .padding(16).frame(width: 460).glass(20)
    }

    private func action(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Label(title, systemImage: icon).font(.system(size: 12, weight: .medium)) }
            .glassButton().controlSize(.small)
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
