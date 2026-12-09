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
    static let styleHint = [
        "casual": "lowercase, no apostrophes, your words as said",
        "semi-casual": "Your phrasing, with I'm and I capitalized",
        "semi-formal": "Standard written English. Contractions kept.",
        "formal": "Written English, contractions expanded (I am, cannot).",
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("VoicePad").font(.system(size: 17, weight: .bold, design: .rounded))
                        Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                            .font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.tertiary)
                    }
                    HStack(spacing: 6) {
                        Circle().fill(dot).frame(width: 7, height: 7)
                        Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }

            if !model.permission { fix("keyboard", "Keyboard access is off", model.requestAccessibility) }
            if !model.micAllowed { fix("mic.slash", "Microphone is off", model.requestMic) }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Trigger key").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Picker("Trigger key", selection: $model.key) {
                        ForEach(TriggerKey.allCases) { Text($0.name).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    hint("hand.point.down.fill", "Hold to talk, release to type")
                    hint("hand.tap.fill", "Double-tap for hands-free, tap to finish")
                    hint("escape", "Esc cancels")
                }
            }.padding(12).glass(14)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Style").font(.system(size: 13, weight: .medium))
                    Spacer()
                    Picker("Style", selection: $model.styling) {
                        Text("Casual").tag("casual"); Text("Relaxed").tag("semi-casual")
                        Text("Standard").tag("semi-formal"); Text("Formal").tag("formal")
                    }.labelsHidden().fixedSize()
                }
                Text(Self.styleHint[model.styling] ?? "").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Bullet lists", isOn: $model.lists).toggleStyle(.switch).font(.system(size: 13, weight: .medium))
                Toggle("Email layout", isOn: $model.email).toggleStyle(.switch).font(.system(size: 13, weight: .medium))
            }

            if !model.last.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Text(model.last).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    Button { model.copyLast() } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless).help("Copy the last dictation")
                }.padding(10).glass(12)
            }

            HStack {
                Toggle("Open at login", isOn: Binding(get: { model.loginEnabled }, set: { model.setLogin($0) }))
                    .toggleStyle(.checkbox).font(.system(size: 12))
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.glassButton().controlSize(.small)
            }
        }
        .padding(18).frame(width: 340)
    }

    private var status: String {
        switch model.phase {
        case .loading: "Preparing voice model… (first launch: ~1 min)"
        case .ready: model.permission && model.micAllowed ? "Ready · \(model.key.name)" : "Needs permission"
        case .listening: model.handsFree ? "Listening, hands-free" : "Listening"
        case .thinking: "Typing…"
        case .failed(let s): s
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
    private func hint(_ icon: String, _ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: icon).frame(width: 16) }
            .font(.system(size: 12)).foregroundStyle(.secondary)
    }
    private func fix(_ icon: String, _ text: String, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(.orange).frame(width: 18)
            Text(text).font(.system(size: 13, weight: .medium))
            Spacer()
            Button("Allow", action: action).glassButton(prominent: true).controlSize(.small)
        }.padding(10).glass(12, tint: .orange)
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
