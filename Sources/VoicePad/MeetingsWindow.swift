import AppKit
import SwiftUI

/// What the Meetings window shows. The files are read again every 2 s while it is open, so a meeting in
/// progress grows on screen and its notes appear when they are written.
final class MeetingsModel: ObservableObject {
    enum Page: Hashable { case notes, transcript, raw, file(String) }

    let vault: Vault
    @Published private(set) var meetings: [Vault.Item] = []
    @Published private(set) var selected: String?
    @Published private(set) var page = Page.notes
    @Published private(set) var text: String?
    @Published private(set) var graph = Vault.Graph()
    @Published private(set) var places: [String: CGPoint] = [:]
    /// The node under the pointer. (Here, not @State: that macro's plugin ships only with Xcode.)
    @Published var hover: String?
    @Published var everything = false { didSet { drawGraph() } }
    @Published private(set) var history: [(String?, Page)] = []

    init(vault: Vault) { self.vault = vault; refresh() }

    var current: Vault.Item? { meetings.first { $0.folder == selected } }
    /// The node of the document on screen.
    var node: String? { if case .file(let f) = page { f } else { selected.map { "\($0)/notes/summary" } } }

    func refresh() {
        let now = vault.meetings()
        if now != meetings {
            // Finishing a meeting adds its title to the folder's name: follow it.
            if let s = selected, !now.contains(where: { $0.folder == s }) {
                selected = now.first { $0.folder.hasPrefix(s.prefix(15)) }?.folder
                if page == .raw, now.first(where: { $0.folder == selected })?.hasNotes == true { page = .notes }
            }
            meetings = now
            if selected == nil, let first = now.first { selected = first.folder; page = first.hasNotes ? .notes : .raw }
            drawGraph()
        }
        load()
    }

    func select(_ folder: String) {
        let has = meetings.first { $0.folder == folder }?.hasNotes ?? false
        go(folder, has ? .notes : .raw)
    }
    func show(_ p: Page) { go(selected, p) }
    func back() { guard let (s, p) = history.popLast() else { return }; set(s, p) }

    /// A link or a node: a meeting opens as that meeting, a person or topic as its page.
    func open(_ link: String) {
        guard let id = vault.resolve(link) else { return }
        if let m = meetings.first(where: { id.hasPrefix($0.folder + "/") }) {
            go(m.folder, id.hasSuffix("/transcripts/transcript") ? .transcript : id.hasSuffix("/transcripts/live") ? .raw : .notes)
        } else { go(selected, .file(id)) }
    }

    private func go(_ folder: String?, _ p: Page) {
        guard folder != selected || p != page else { return }
        history.append((selected, page)); set(folder, p)
    }
    private func set(_ folder: String?, _ p: Page) {
        let moved = folder != selected
        selected = folder; page = p; load()
        if moved { drawGraph() }
    }
    private func load() {
        let t: String? = switch page {
        case .notes: selected.flatMap(vault.notes)
        case .transcript: selected.flatMap { vault.read("\($0)/transcripts/transcript.md")?.replacingOccurrences(of: "[[\($0)/notes/summary|Notes]]", with: "") }
        case .raw: selected.flatMap { vault.read("\($0)/transcripts/live.md") }
        case .file(let f): vault.read("\(f).md")
        }
        if t != text { text = t }
    }
    private func drawGraph() {
        let g = everything || selected != nil ? vault.graph(everything ? nil : selected) : .init()
        if g != graph { graph = g; hover = nil; places = Vault.layout(g) }
    }
}

// MARK: - Window

struct MeetingsView: View {
    @ObservedObject var model: MeetingsModel
    @ObservedObject var meeting: Meeting
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 220)
            Divider()
            document.frame(minWidth: 340, maxWidth: .infinity)
            Divider()
            GraphPane(model: model).frame(minWidth: 320, maxWidth: .infinity)
        }
        .frame(minWidth: 940, minHeight: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(tick) { _ in model.refresh() }
        .onChange(of: meeting.state) { _, _ in model.refresh() }
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == Vault.scheme {
                model.open(String(url.absoluteString.dropFirst(Vault.scheme.count + 1)).removingPercentEncoding ?? ""); return .handled
            }
            return url.scheme == "https" || url.scheme == "http" ? .systemAction : .discarded
        })
    }

    // MARK: Meetings

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("MEETINGS").font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.tertiary)
                .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 2) { ForEach(model.meetings) { row($0) } }.padding(.horizontal, 8)
            }
            Divider()
            MeetingControl(meeting: meeting).padding(12)
        }
        .background(.primary.opacity(0.025))
    }

    private func row(_ m: Vault.Item) -> some View {
        let on = m.folder == model.selected
        return Button { model.select(m.folder) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(m.title).font(.system(size: 13, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                Text(Self.when(m.date)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Color.accentColor.opacity(0.16) : .clear))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    static func when(_ d: Date?) -> String { d?.formatted(date: .abbreviated, time: .shortened) ?? "" }

    // MARK: Document

    private var document: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.meetings.isEmpty { empty } else {
                header.padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 12)
                Divider()
                ScrollView {
                    Group {
                        if let t = model.text { Markdown(text: t) } else {
                            Text(missing).font(.system(size: 13)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(22)
                }.id("\(model.selected ?? "")\(model.page)")        // a new document starts at its top
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if !model.history.isEmpty {
                    Button { model.back() } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless).help("Back").accessibilityLabel("Back")
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 17, weight: .semibold)).lineLimit(2)
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless).help("Show in Finder").accessibilityLabel("Show in Finder")
            }
            if !isFile {
                Picker("Document", selection: Binding(get: { model.page }, set: { model.show($0) })) {
                    Text("Notes").tag(MeetingsModel.Page.notes)
                    Text("Transcript").tag(MeetingsModel.Page.transcript)
                    Text("Raw").tag(MeetingsModel.Page.raw)
                }.pickerStyle(.segmented).labelsHidden()
            }
        }
    }
    private var isFile: Bool { if case .file = model.page { true } else { false } }
    private var title: String {
        if case .file(let f) = model.page { f.split(separator: "/").last.map(String.init) ?? f } else { model.current?.title ?? "" }
    }
    private var subtitle: String {
        if case .file(let f) = model.page { f.hasPrefix("People/") ? "Person" : f.hasPrefix("Topics/") ? "Topic" : "Note" } else { Self.when(model.current?.date) }
    }
    private var file: URL {
        if case .file(let f) = model.page { model.vault.root.appending(path: "\(f).md") } else { model.vault.root.appending(path: model.selected ?? "") }
    }
    private var missing: String {
        switch model.page {
        case .notes: "The notes are written when the meeting ends."
        case .transcript: "The transcript with speakers is written when the meeting ends. Raw shows it as it was heard live."
        case .raw: "Nothing was heard live in this meeting."
        case .file: "This note is no longer in the folder."
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Text("No meetings yet").font(.system(size: 15, weight: .semibold))
            Text("Press Start when a meeting begins and Stop when it ends. Its transcript, notes and graph appear here.")
                .font(.system(size: 12.5)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 260)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Start and Stop, at the foot of the sidebar.
private struct MeetingControl: View {
    @ObservedObject var meeting: Meeting
    var body: some View {
        switch meeting.state {
        case .recording(let since):
            HStack {
                Circle().fill(.red).frame(width: 7, height: 7)
                TimelineView(.periodic(from: .now, by: 1)) { Text(Meeting.clock($0.date.timeIntervalSince(since))).font(.system(size: 12).monospacedDigit()) }
                Spacer()
                Button("Stop") { meeting.stop() }.glassButton(prominent: true).tint(.red)
            }
        case .processing(let step):
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("\(step)…").font(.system(size: 12)).foregroundStyle(.secondary) }
        default:
            VStack(alignment: .leading, spacing: 8) {
                if case .failed(let why) = meeting.state { Text(why).font(.system(size: 11)).foregroundStyle(.secondary) }
                Button { meeting.start() } label: { Text("Start meeting").frame(maxWidth: .infinity) }.glassButton(prominent: true)
            }
        }
    }
}

/// The markdown Notes.swift writes: headings, bullets, checkboxes and paragraphs, with clickable [[links]].
struct Markdown: View {
    let text: String
    var body: some View {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("# ") }
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                if line.hasPrefix("## ") {
                    Text(inline(String(line.dropFirst(3)))).font(.system(size: 14, weight: .semibold)).padding(.top, 10)
                } else if line.hasPrefix("- [ ] ") {
                    item(Image(systemName: "square").font(.system(size: 11)), line.dropFirst(6))
                } else if line.hasPrefix("- ") {
                    item(Text("•"), line.dropFirst(2))
                } else {
                    Text(inline(line)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.system(size: 13)).lineSpacing(3).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func item<M: View>(_ mark: M, _ s: Substring) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            mark.foregroundStyle(.secondary)
            Text(inline(String(s))).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: Vault.markdown(s), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

// MARK: - Graph

/// The knowledge graph. Clicking a node opens its document; pointing at one shows what it's joined to, and how.
struct GraphPane: View {
    @ObservedObject var model: MeetingsModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Knowledge graph").font(.system(size: 13, weight: .semibold))
                Spacer()
                Picker("Graph of", selection: $model.everything) { Text("This meeting").tag(false); Text("All meetings").tag(true) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
            }.padding(.horizontal, 16).padding(.vertical, 14)
            if model.graph.nodes.isEmpty {
                Text("The graph appears with the notes.").font(.system(size: 12.5)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geo in graph(geo.size) }
                HStack(spacing: 14) {
                    ForEach([Vault.Kind.meeting, .person, .topic], id: \.self) { k in
                        HStack(spacing: 5) { Circle().fill(Self.color(k)).frame(width: 7, height: 7); Text(Self.name(k)) }
                    }
                }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.bottom, 14)
            }
        }
    }

    private func graph(_ size: CGSize) -> some View {
        func at(_ id: String) -> CGPoint {
            let p = model.places[id] ?? CGPoint(x: 0.5, y: 0.5)
            return CGPoint(x: 62 + p.x * max(0, size.width - 124), y: 30 + p.y * max(0, size.height - 76))
        }
        let focus = model.hover
        let near = Set(model.graph.edges.filter { $0.from == focus || $0.to == focus }.flatMap { [$0.from, $0.to] })
        return ZStack {
            Canvas { c, _ in
                for e in model.graph.edges {
                    let a = at(e.from), b = at(e.to), on = focus != nil && (e.from == focus || e.to == focus)
                    c.stroke(Path { $0.move(to: a); $0.addLine(to: b) },
                             with: .color(.primary.opacity(on ? 0.55 : focus != nil ? 0.06 : e.relation.isEmpty ? 0.13 : 0.3)), lineWidth: on ? 1.5 : 1)
                }
                for e in model.graph.edges where !e.relation.isEmpty && (e.from == focus || e.to == focus || (focus == nil && model.graph.edges.count <= 24)) {
                    let a = at(e.from), b = at(e.to)
                    let t = c.resolve(Text(e.relation).font(.system(size: 10)).foregroundStyle(.secondary)), s = t.measure(in: size)
                    let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                    c.fill(Path(roundedRect: CGRect(x: m.x - s.width / 2 - 3, y: m.y - s.height / 2, width: s.width + 6, height: s.height), cornerRadius: 4),
                           with: .color(Color(nsColor: .windowBackgroundColor)))
                    c.draw(t, at: m)
                }
            }.accessibilityHidden(true)
            ForEach(model.graph.nodes) { n in
                let here = n.id == model.node
                Button { model.open(n.id) } label: {
                    VStack(spacing: 3) {
                        Circle().fill(Self.color(n.kind)).frame(width: n.kind == .meeting ? 18 : 12, height: n.kind == .meeting ? 18 : 12)
                            .overlay(Circle().strokeBorder(.primary, lineWidth: here ? 2 : 0).padding(-4))
                            .frame(height: 18)
                        Text(n.label).font(.system(size: 11, weight: here ? .semibold : .regular)).lineLimit(2).multilineTextAlignment(.center)
                            .padding(.horizontal, 3).background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .windowBackgroundColor)))
                            .frame(maxWidth: 112)
                    }.frame(height: 54, alignment: .top).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { if $0 { model.hover = n.id } else if model.hover == n.id { model.hover = nil } }
                .opacity(focus == nil || focus == n.id || near.contains(n.id) ? 1 : 0.25)
                .help("Open \(n.label)").accessibilityLabel("\(n.label), \(Self.name(n.kind))")
                .position(x: at(n.id).x, y: at(n.id).y + 18)          // the circle, not the label, sits on the point
            }
        }
    }

    static func color(_ k: Vault.Kind) -> Color { switch k { case .meeting: .accentColor; case .person: .orange; case .topic: .teal } }
    static func name(_ k: Vault.Kind) -> String { switch k { case .meeting: "Meeting"; case .person: "Person"; case .topic: "Topic" } }
}
