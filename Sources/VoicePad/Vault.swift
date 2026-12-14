import Foundation

/// Reads the meetings folder (Notes.swift writes it): the list of meetings, their documents, what a [[link]]
/// opens, and the knowledge graph. The files are the only source. Pure: tested in Tests/main.swift.
struct Vault {
    let root: URL

    struct Item: Identifiable, Equatable {
        /// Its path in the vault: "2026-12-13 1530 Title", or "Client X/2026-12-13 1530 Title" inside a folder of the user's.
        let folder: String, title: String, date: Date?, hasNotes: Bool
        var id: String { folder }
        var name: String { String(folder.split(separator: "/").last ?? "") }
        var group: String? { folder.contains("/") ? String(folder.split(separator: "/")[0]) : nil }
    }
    enum Kind: String { case meeting, person, topic }
    /// `id` is what a [[link]] to the node says: a path in the vault, without `.md`.
    struct Node: Identifiable, Equatable { let id: String, label: String, kind: Kind }
    struct Edge: Hashable { let from: String, to: String, relation: String }
    struct Graph: Equatable { var nodes: [Node] = [], edges: [Edge] = [] }

    private static let stamp: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmm"; return f
    }()

    /// Newest first. A meeting's folder is "2026-12-13 1530 Title"; the title comes with the notes.
    func meetings() -> [Item] {
        func list(_ dir: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: dir).path)) ?? [] }
        func item(_ path: String, _ n: String) -> Item? {
            guard let date = Self.date(n) else { return nil }
            let title = n.dropFirst(15).trimmingCharacters(in: .whitespaces)
            let notes = FileManager.default.fileExists(atPath: root.appending(path: "\(path)/notes/summary.md").path)
            return Item(folder: path, title: title.isEmpty ? "Meeting" : title, date: date, hasNotes: notes)
        }
        return list("").flatMap { n -> [Item] in
            if let m = item(n, n) { return [m] }
            return Self.group(n) == n ? list(n).compactMap { item("\(n)/\($0)", $0) } : []
        }.sorted { $0.name > $1.name }
    }
    private static func date(_ name: String) -> Date? { name.count >= 15 ? stamp.date(from: String(name.prefix(15))) : nil }

    /// A folder name the vault can hold: not its own folders, and not something that reads as a meeting.
    static func group(_ s: String) -> String? {
        let n = Notes.name(s)
        return n.isEmpty || n.hasPrefix(".") || ["people", "topics"].contains(n.lowercased()) || date(n) != nil ? nil : n
    }

    /// Puts a meeting in one of the user's folders (nil: in none), and points every link at its new place.
    @discardableResult func move(_ m: Item, to group: String?) throws -> String {
        let fm = FileManager.default, new = (group.map { "\($0)/" } ?? "") + m.name
        guard new != m.folder else { return new }
        if let group {
            guard Self.group(group) == group else { throw CocoaError(.fileWriteInvalidFileName) }
            try fm.createDirectory(at: root.appending(path: group), withIntermediateDirectories: true)
        }
        try fm.moveItem(at: root.appending(path: m.folder), to: root.appending(path: new))
        for case let f as URL in fm.enumerator(at: root, includingPropertiesForKeys: nil) ?? .init() where f.pathExtension == "md" {
            guard let s = try? String(contentsOf: f, encoding: .utf8), s.contains("[[\(m.folder)/") else { continue }
            try s.replacingOccurrences(of: "[[\(m.folder)/", with: "[[\(new)/").write(to: f, atomically: true, encoding: .utf8)
        }
        dropIfEmpty(m.group)
        return new
    }
    /// The last meeting out takes the empty folder with it.
    private func dropIfEmpty(_ group: String?) {
        guard let dir = group.map({ root.appending(path: $0) }), let left = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
              left.allSatisfy({ $0 == ".DS_Store" }) else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    /// Puts a meeting in the Trash and takes it out of the people's and topics' pages. A page that only existed
    /// for this meeting goes too; one with anything else on it stays.
    func delete(_ m: Item, trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        try trash(root.appending(path: m.folder))
        for kind in ["People", "Topics"] {
            for n in (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: kind).path)) ?? [] where n.hasSuffix(".md") {
                guard let old = read("\(kind)/\(n)") else { continue }
                let new = Notes.without(m.folder, old), f = root.appending(path: "\(kind)/\(n)")
                if new == old { continue }
                if Notes.bare(new) { try trash(f) } else { try new.write(to: f, atomically: true, encoding: .utf8) }
            }
        }
        dropIfEmpty(m.group)
    }

    func read(_ path: String) -> String? { try? String(contentsOf: root.appending(path: path), encoding: .utf8) }

    /// A meeting's summary, decisions and actions as one page, without the files' links to each other.
    func notes(_ folder: String) -> String? {
        guard let summary = read("\(folder)/notes/summary.md") else { return nil }
        func body(_ s: String) -> [Substring] {
            s.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("# ") && !$0.hasPrefix("[[\(folder)/") }
        }
        var page = body(summary).joined(separator: "\n")
        for (file, title) in [("decisions", "Decisions"), ("actions", "Actions")] {
            if let s = read("\(folder)/notes/\(file).md") { page += "\n## \(title)\n\n" + body(s).joined(separator: "\n") }
        }
        return page
    }

    /// The document a link opens, as a path in the vault without `.md`: a full path, or a person's or topic's name.
    func resolve(_ link: String) -> String? {
        guard !link.hasPrefix("/"), !link.split(separator: "/").contains("..") else { return nil }       // stays in the vault
        return [link, "People/\(link)", "Topics/\(link)"].first { FileManager.default.fileExists(atPath: root.appending(path: "\($0).md").path) }
    }

    /// One meeting's graph, or everything: each meeting joined to the people and topics it links to, and the
    /// named relations between those.
    func graph(_ folder: String? = nil) -> Graph {
        var g = Graph(), seen = Set<String>(), edges = Set<Edge>()
        func node(_ id: String, _ label: String, _ kind: Kind) { if seen.insert(id).inserted { g.nodes.append(Node(id: id, label: label, kind: kind)) } }
        func entity(_ link: String) -> String? {
            guard let id = resolve(link), id.hasPrefix("People/") || id.hasPrefix("Topics/") else { return nil }
            node(id, String(id.split(separator: "/", maxSplits: 1)[1]), id.hasPrefix("People/") ? .person : .topic)
            return id
        }
        func edge(_ e: Edge) { if edges.insert(e).inserted { g.edges.append(e) } }
        for m in meetings() where m.hasNotes && (folder == nil || folder == m.folder) {
            let id = "\(m.folder)/notes/summary"
            node(id, m.title, .meeting)
            for l in Self.links(read("\(id).md") ?? "") { if let e = entity(l) { edge(Edge(from: id, to: e, relation: "")) } }
            for line in (read("\(m.folder)/notes/graph.md") ?? "").split(separator: "\n") where line.hasPrefix("- ") {
                let p = line.dropFirst(2).components(separatedBy: " → ")
                guard p.count == 3, let a = Self.links(p[0]).first.flatMap(entity), let b = Self.links(p[2]).first.flatMap(entity),
                      p[2].hasPrefix("[["), a != b else { continue }       // "owns → some task" stays in the notes
                edge(Edge(from: a, to: b, relation: p[1]))
            }
        }
        return g
    }

    /// The targets of the [[wikilinks]] in a text.
    static func links(_ s: String) -> [String] {
        s.components(separatedBy: "[[").dropFirst().compactMap { part in
            part.range(of: "]]").map { String(part[..<$0.lowerBound].split(separator: "|", maxSplits: 1).first ?? "") }
        }.filter { !$0.isEmpty }
    }

    /// [[target|label]] → a markdown link the window opens itself.
    static func markdown(_ s: String) -> String {
        var out = "", rest = s[...]
        while let a = rest.range(of: "[["), let b = rest.range(of: "]]", range: a.upperBound..<rest.endIndex) {
            let parts = rest[a.upperBound..<b.lowerBound].split(separator: "|", maxSplits: 1).map(String.init)
            out += rest[..<a.lowerBound]
            if let target = parts.first, let enc = target.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
                out += "[\(parts.last!)](\(scheme):\(enc))"
            }
            rest = rest[b.upperBound...]
        }
        return out + rest
    }
    static let scheme = "voicepad-note"

    /// Where each node goes, in 0…1 × 0…1: nodes push apart, edges pull together. Same graph, same picture.
    // ponytail: every pair, every step; a few hundred nodes is fine, use a quadtree past that.
    static func layout(_ g: Graph) -> [String: CGPoint] {
        let n = g.nodes.count
        guard n > 1 else { return Dictionary(uniqueKeysWithValues: g.nodes.map { ($0.id, CGPoint(x: 0.5, y: 0.5)) }) }
        var p = (0..<n).map { i -> CGPoint in                 // a sunflower spiral: no two nodes start in one place
            let r = (Double(i + 1) / Double(n)).squareRoot(), a = Double(i) * 2.39996
            return CGPoint(x: r * cos(a), y: r * sin(a))
        }
        let index = Dictionary(uniqueKeysWithValues: g.nodes.enumerated().map { ($1.id, $0) })
        let pairs = g.edges.compactMap { e in index[e.from].flatMap { a in index[e.to].map { (a, $0) } } }
        let k = 1.6 / Double(n).squareRoot(), steps = n > 300 ? 60 : 300
        for step in 0..<steps {
            var d = [(dx: Double, dy: Double)](repeating: (0, 0), count: n)
            for i in 0..<n { for j in (i + 1)..<max(n, i + 1) {
                let dx = p[i].x - p[j].x, dy = p[i].y - p[j].y, q = max(dx * dx + dy * dy, 1e-4), f = k * k / q
                d[i].dx += dx * f; d[i].dy += dy * f; d[j].dx -= dx * f; d[j].dy -= dy * f
            } }
            for (a, b) in pairs {
                let dx = p[a].x - p[b].x, dy = p[a].y - p[b].y, f = (dx * dx + dy * dy).squareRoot() / k
                d[a].dx -= dx * f; d[a].dy -= dy * f; d[b].dx += dx * f; d[b].dy += dy * f
            }
            let heat = 0.12 * (1 - Double(step) / Double(steps)) + 0.002
            for i in 0..<n {
                d[i].dx -= p[i].x * 0.3; d[i].dy -= p[i].y * 0.3          // loose parts stay in view
                let l = max((d[i].dx * d[i].dx + d[i].dy * d[i].dy).squareRoot(), 1e-9), s = min(l, heat) / l
                p[i].x += d[i].dx * s; p[i].y += d[i].dy * s
            }
        }
        let x = p.map(\.x), y = p.map(\.y), w = max(x.max()! - x.min()!, 1e-6), h = max(y.max()! - y.min()!, 1e-6)
        return Dictionary(uniqueKeysWithValues: g.nodes.indices.map { (g.nodes[$0].id, CGPoint(x: (p[$0].x - x.min()!) / w, y: (p[$0].y - y.min()!) / h)) })
    }
}
