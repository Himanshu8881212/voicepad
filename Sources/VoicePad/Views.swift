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
        ("casual", "Casual", "lowercase, no apostrophes, your words as said"),
        ("semi-casual", "Relaxed", "Your phrasing, with I and I'm capitalized"),
        ("semi-formal", "Standard", "Written English, contractions kept"),
        ("formal", "Formal", "Contractions expanded: I am, cannot"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if !model.permission { fix("Keyboard access", "Needed to hear the key and type", model.requestAccessibility) }
            if !model.micAllowed { fix("Microphone", "Needed to hear you", model.requestMic) }
            shortcut
            if !model.last.isEmpty { last }
            section("Writing") {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Style", selection: $model.styling) {
                        ForEach(Self.styles, id: \.tag) { Text($0.name).tag($0.tag) }
                    }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                    Text(Self.styles.first { $0.tag == model.styling }?.hint ?? "")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                }.padding(.vertical, 8)
                divider
                row("Bullet lists", "Three or more spoken items become a list") { Toggle("", isOn: $model.lists).labelsHidden() }
                divider
                row("Email layout", "Greeting, body and sign-off on their own lines") { Toggle("", isOn: $model.email).labelsHidden() }
            }
            section("General") {
                row("Trigger key") {
                    Picker("Trigger key", selection: $model.key) {
                        ForEach(TriggerKey.allCases) { Text($0.name).tag($0) }
                    }.labelsHidden().fixedSize().buttonStyle(.borderless)
                }
                divider
                row("Open at login") { Toggle("", isOn: Binding(get: { model.loginEnabled }, set: { model.setLogin($0) })).labelsHidden() }
            }
            HStack {
                Text("Phonon-2 · S1-mini by Superwhisper · on device").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.borderless).font(.system(size: 12)).foregroundStyle(.secondary)
                    .keyboardShortcut("q")
            }
        }
        .toggleStyle(.switch).controlSize(.small)
        .padding(18).frame(width: 312)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("VoicePad").font(.system(size: 15, weight: .semibold))
            Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(dot).frame(width: 6, height: 6)
                Text(status).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }

    /// The one thing to remember, set like a keycap.
    private var shortcut: some View {
        HStack(spacing: 14) {
            Text(Self.glyph[model.key] ?? "")
                .font(.system(size: model.key == .fn ? 15 : 20, weight: .regular, design: .rounded))
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.background.opacity(0.6)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.12), radius: 0.5, y: 1)
            VStack(alignment: .leading, spacing: 3) {
                Text("Hold \(model.key.name) to talk").font(.system(size: 13, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    /// Click anywhere on it to copy.
    private var last: some View {
        Button {
            model.copyLast()
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("LAST DICTATION").font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.tertiary)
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
        }.buttonStyle(.plain).help("Copy the last dictation")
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

    private var subtitle: String {
        switch model.phase {
        case .loading: "First launch prepares the voice model, about a minute"
        case .failed(let why): why
        default: "Double-tap for hands-free · Esc cancels"
        }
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
        case .thinking: "Typing"
        case .failed: "Unavailable"
        }
    }
    private var dot: Color {
        switch model.phase {
        case .ready: model.permission && model.micAllowed ? .green : .orange
        case .listening: .red
        case .thinking: .blue
        case .loading: .secondary
        case .failed: .orange
        }
    }
}

// MARK: - The pill at the bottom of the screen while listening and typing

struct Pill: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 8) {
            switch model.phase {
            case .listening:
                Circle().fill(.red).frame(width: 8, height: 8)
                TimelineView(.animation) { _ in Meter(level: model.voice.level) }
            case .thinking:
                ProgressView().controlSize(.small)
            default:
                if model.justTyped != nil {
                    Button { model.copyJustTyped() } label: {
                        HStack(spacing: 7) {
                            // Shrinks to nothing as the button's time runs out; afterwards, copy from the menu bar.
                            TimelineView(.animation) { t in
                                let left = max(0, model.copyUntil.timeIntervalSince(t.date) / AppModel.copyWindow)
                                ZStack {
                                    Circle().stroke(.secondary.opacity(0.25), lineWidth: 2)
                                    Circle().trim(from: 0, to: left).stroke(.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                        .rotationEffect(.degrees(-90))
                                }.frame(width: 14, height: 14).opacity(0.4 + 0.6 * left)
                            }
                            Label("Copy", systemImage: "doc.on.doc").font(.system(size: 12, weight: .semibold))
                        }
                    }.buttonStyle(.plain).help("Copy what was just typed. Later: menu bar icon → last dictation")
                }
            }
        }
        .padding(.horizontal, 14).frame(height: 34).glass(17)
        .fixedSize()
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
