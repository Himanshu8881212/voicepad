import AppKit
import SwiftUI

/// What the Meetings window shows. The files are read again every 2 s while it is open, so a meeting in
/// progress grows on screen and its notes appear when they are written.
final class MeetingsModel: ObservableObject {
    enum Page: Hashable { case notes, transcript, file(String) }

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
            let writing = current?.hasNotes == false
            // Finishing a meeting adds its title to the folder's name: follow it.
            if let s = selected, !now.contains(where: { $0.folder == s }) {
                let stamp = (s.split(separator: "/").last ?? "").prefix(15)
                selected = now.first { $0.name.hasPrefix(stamp) }?.folder
            }
            meetings = now
            if writing, page == .transcript, current?.hasNotes == true { page = .notes }
            if selected == nil, let first = now.first { selected = first.folder; page = first.hasNotes ? .notes : .transcript }
            drawGraph()
        }
        load()
    }

    func select(_ folder: String) {
        guard let m = meetings.first(where: { $0.folder == folder || $0.name == folder }) else { return }
        go(m.folder, m.hasNotes ? .notes : .transcript)
    }

    // MARK: Folders

    @Published var closed: Set<String> = []
    var groups: [String] { Set(meetings.compactMap(\.group)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    func move(_ ms: [Vault.Item], to group: String?) {
        // "client x" is the "Client X" that is there already.
        let group = group.map { g in groups.first { $0.caseInsensitiveCompare(g) == .orderedSame } ?? g }
        for m in ms {
            do {
                let new = try vault.move(m, to: group)
                history = history.map { ($0.0 == m.folder ? new : $0.0, $0.1) }
                if selected == m.folder { selected = new }
            } catch { NSLog("VoicePad: meetings: \(error)"); NSAlert(error: error).runModal(); break }
        }
        if let group { closed.remove(group) }
        refresh()
    }
    func newFolder(for ms: [Vault.Item], rename old: String? = nil) {
        let a = NSAlert(), field = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
        a.messageText = old == nil ? "New folder" : "Rename folder"
        a.informativeText = "For example a client or a project."
        field.stringValue = old ?? ""; a.accessoryView = field; a.window.initialFirstResponder = field
        a.addButton(withTitle: old == nil ? "Create" : "Rename"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn, let g = Vault.group(field.stringValue), g != old else { return }
        move(ms, to: g)
    }
    /// Asks first, then puts the meetings in the Trash.
    func delete(_ ms: [Vault.Item]) {
        guard let first = ms.first else { return }
        let a = NSAlert()
        a.messageText = ms.count == 1 ? "Delete “\(first.title)”?" : "Delete \(ms.count) meetings?"
        a.informativeText = "The transcript and notes go to the Trash, and \(ms.count == 1 ? "it is" : "they are") taken out of the graph."
        a.addButton(withTitle: "Delete").hasDestructiveAction = true; a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        for m in ms {
            do { try vault.delete(m) } catch { NSLog("VoicePad: meetings: \(error)"); NSAlert(error: error).runModal(); break }
        }
        let left = Set(vault.meetings().map(\.folder))
        history.removeAll { $0.0.map { !left.contains($0) } ?? false }
        if let s = selected, !left.contains(s) { selected = nil; page = .notes }
        refresh()
    }
    func show(_ p: Page) { go(selected, p) }
    func back() { guard let (s, p) = history.popLast() else { return }; set(s, p) }

    /// A link or a node: a meeting opens as that meeting, a person or topic as its page.
    func open(_ link: String) {
        guard let id = vault.resolve(link) else { return }
        if let m = meetings.first(where: { id.hasPrefix($0.folder + "/") }) {
            go(m.folder, id.contains("/transcripts/") ? .transcript : .notes)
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
        case .transcript: selected.flatMap {
            // Up to 0.3.0 the live text had a file of its own.
            (vault.read("\($0)/transcripts/transcript.md") ?? vault.read("\($0)/transcripts/live.md"))?.replacingOccurrences(of: "[[\($0)/notes/summary|Notes]]", with: "")
        }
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
            sidebar.frame(width: 220).pane()
            document.frame(minWidth: 340, maxWidth: .infinity)
            GraphPane(model: model).frame(minWidth: 320, maxWidth: .infinity).pane()
        }
        .padding(8)
        .frame(minWidth: 940, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
        .glass(Self.corner, tint: Color(nsColor: .windowBackgroundColor).opacity(0.55))        // enough to read by, over anything
        .ignoresSafeArea()
        .onReceive(tick) { _ in model.refresh() }
        .onChange(of: meeting.state) { _, _ in model.refresh() }
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == Vault.scheme {
                model.open(String(url.absoluteString.dropFirst(Vault.scheme.count + 1)).removingPercentEncoding ?? ""); return .handled
            }
            return url.scheme == "https" || url.scheme == "http" ? .systemAction : .discarded
        })
    }

    /// The whole window is one sheet of glass, like the menu: no title bar and nothing opaque behind it.
    static func window() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 700),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.toolbar = NSToolbar(); w.toolbarStyle = .unified             // empty: it seats the window buttons inside the sidebar
        w.title = "Meetings"; w.titleVisibility = .hidden; w.titlebarAppearsTransparent = true
        w.isOpaque = false; w.backgroundColor = .clear; w.isReleasedWhenClosed = false
        return w
    }
    private static let corner: CGFloat = 16

    // MARK: Meetings

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("MEETINGS").font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.tertiary)
                .padding(.horizontal, 18).padding(.top, 42).padding(.bottom, 8)     // below the window buttons
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.groups, id: \.self) { group($0) }
                    ForEach(model.meetings.filter { $0.group == nil }) { row($0) }
                }.padding(.horizontal, 8)
            }
            MeetingControl(meeting: meeting).padding(12)
        }
    }

    @ViewBuilder private func group(_ g: String) -> some View {
        let inside = model.meetings.filter { $0.group == g }, open = !model.closed.contains(g)
        Button { if open { model.closed.insert(g) } else { model.closed.remove(g) } } label: {
            HStack(spacing: 7) {
                Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(.secondary)
                Text(g).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text("\(inside.count)").font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0))
            }.padding(.horizontal, 10).padding(.vertical, 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("\(g), \(inside.count) meetings").accessibilityValue(open ? "open" : "closed")
        .contextMenu {
            Button("Rename folder…") { model.newFolder(for: inside, rename: g) }
            Button("Take meetings out of folder") { model.move(inside, to: nil) }
            Divider()
            Button("Delete folder and its meetings…", role: .destructive) { delete(inside) }.disabled(inside.contains { meeting.writes($0.name) })
        }
        .dropDestination(for: String.self) { ids, _ in
            let ms = model.meetings.filter { $0.hasNotes && ids.contains($0.folder) }
            model.move(ms, to: g); return !ms.isEmpty
        }
        if open { ForEach(inside) { row($0).padding(.leading, 14) } }
    }

    /// Where a meeting can go. One still being written stays where it is.
    @ViewBuilder private func folders(_ m: Vault.Item) -> some View {
        if m.hasNotes {
            ForEach(model.groups.filter { $0 != m.group }, id: \.self) { g in Button("Move to \(g)") { model.move([m], to: g) } }
            Button("Move to new folder…") { model.newFolder(for: [m]) }
            if let g = m.group { Button("Take out of \(g)") { model.move([m], to: nil) } }
            Divider()
        }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.vault.root.appending(path: m.folder)]) }
    }
    private func delete(_ ms: [Vault.Item]) {
        model.delete(ms)
        if case .done(let notes) = meeting.state, !FileManager.default.fileExists(atPath: notes.path) { meeting.dismiss() }
    }

    private func row(_ m: Vault.Item) -> some View {
        let on = m.folder == model.selected
        return Button { model.select(m.folder) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(m.title).font(.system(size: 13, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                Text(Self.when(m.date)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(on ? 0.1 : 0)))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : []).contextMenu {
            folders(m)
            Button("Delete…", role: .destructive) { delete([m]) }.disabled(meeting.writes(m.name))
        }.draggable(m.folder)
    }
    static func when(_ d: Date?) -> String { d?.formatted(date: .abbreviated, time: .shortened) ?? "" }

    // MARK: Document

    private var document: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.meetings.isEmpty { empty } else {
                header.padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 4)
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
                    Button { model.back() } label: { Image(systemName: "chevron.left").frame(width: 14, height: 16) }.glassButton(shape: .circle).help("Back").accessibilityLabel("Back")
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 17, weight: .semibold)).lineLimit(2)
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if !isFile, let m = model.current {
                    Menu { folders(m) } label: { Image(systemName: "folder").frame(width: 14, height: 16) }
                        .menuIndicator(.hidden).glassButton(shape: .circle).fixedSize().help("Move to a folder").accessibilityLabel("Folder")
                    Button { delete([m]) } label: { Image(systemName: "trash").frame(width: 14, height: 16) }
                        .glassButton(shape: .circle).disabled(meeting.writes(m.name)).help("Delete this meeting").accessibilityLabel("Delete meeting")
                }
            }
            if !isFile {
                GlassTabs(items: [(.notes, "Notes"), (.transcript, "Transcript")], on: model.page) { model.show($0) }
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
    private var missing: String {
        switch model.page {
        case .notes: "The notes are written when the meeting ends."
        case .transcript: "Nothing has been heard yet."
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
                GlassTabs(items: [(false, "This meeting"), (true, "All meetings")], on: model.everything) { model.everything = $0 }
            }.padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 10)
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
                             with: .color(.primary.opacity(on ? 0.6 : focus != nil ? 0.08 : e.relation.isEmpty ? 0.18 : 0.35)), lineWidth: on ? 1.5 : 1)
                }
                // Lines stop at words: there is no opaque background to hide them behind.
                var gap = c, names: [CGRect] = []; gap.blendMode = .destinationOut
                for n in model.graph.nodes {
                    let s = c.resolve(Text(n.label).font(.system(size: 11))).measure(in: CGSize(width: 106, height: 30)), p = at(n.id)
                    names.append(CGRect(x: p.x - s.width / 2 - 3, y: p.y + 12, width: s.width + 6, height: s.height))
                    gap.fill(Path(roundedRect: names.last!, cornerRadius: 4), with: .color(.black))
                }
                for e in model.graph.edges where !e.relation.isEmpty && (e.from == focus || e.to == focus || (focus == nil && model.graph.edges.count <= 24)) {
                    let a = at(e.from), b = at(e.to)
                    let t = c.resolve(Text(e.relation).font(.system(size: 10)).foregroundStyle(.secondary)), s = t.measure(in: size)
                    let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                    let box = CGRect(x: m.x - s.width / 2 - 3, y: m.y - s.height / 2, width: s.width + 6, height: s.height)
                    if names.contains(where: box.intersects) { continue }                    // no room: the name wins
                    gap.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(.black))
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
                            .padding(.horizontal, 3).frame(maxWidth: 112)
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
