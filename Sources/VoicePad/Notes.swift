import Foundation

/// Meeting notes as plain markdown that links up into a knowledge graph (Obsidian reads it as one; so does any
/// editor). LFM3 writes tagged lines; this file turns them into files. Pure: tested in Tests/main.swift.
///
/// Meetings/                              the vault
///   Ontology.md                          the fixed relation types
///   People/Rahul.md, Topics/Pricing.md   one page per entity, a section per meeting it came up in
///   2026-12-13 1530 Pricing review/
///     transcripts/live.md, transcript.md
///     notes/summary.md, decisions.md, actions.md, graph.md
enum Notes {
    /// The ontology: every link is one of these, so the graph stays readable after a hundred meetings.
    static let relations = ["decided", "owns", "mentions", "blocks", "follows-up"]

    struct Link: Equatable { var from, relation, to: String }
    struct Extract: Equatable {
        var title = "", summary = ""
        var points: [String] = [], decisions: [String] = []
        var actions: [(who: String, what: String)] = []
        var people: [String] = [], topics: [String] = [], links: [Link] = []
        static func == (a: Extract, b: Extract) -> Bool {
            a.title == b.title && a.summary == b.summary && a.points == b.points && a.decisions == b.decisions
                && a.actions.map { "\($0.who)|\($0.what)" } == b.actions.map { "\($0.who)|\($0.what)" }
                && a.people == b.people && a.topics == b.topics && a.links == b.links
        }
    }

    /// The transcript first, then plain markdown sections to fill: LFM3 (1.7B) writes notes in its own habit
    /// (headings and bullets) cleanly, while a tag format or a worked example made it reason aloud or copy the example.
    static func prompt(_ transcript: String) -> String {
        """
        \(Ask.clip(transcript, max: 120_000))

        Write notes for this meeting with exactly these headings:
        # Title
        (2 to 6 words)
        # Summary
        (2 to 3 sentences)
        # Key points
        # Decisions
        # Actions
        (each as: - name: task)
        # People
        (names that were said)
        # Topics
        (projects, products and subjects, 1 to 3 words each)
        # Links
        (each as: - subject | relation | object, relation one of \(relations.joined(separator: ", ")))
        """
    }

    /// Reads LFM3's markdown: a section per heading, a bullet per item. Asides in parentheses go, speaker labels are
    /// never people, links join only names found in the notes, and every action's owner owns it.
    static func parse(_ reply: String) -> Extract {
        var e = Extract(), section = "", links: [String] = []
        func add(_ list: inout [String], _ s: String) {
            if !s.isEmpty, !list.contains(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) { list.append(s) }
        }
        for raw in reply.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                let h = line.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased()
                let known = [("title", "title"), ("summary", "summary"), ("point", "points"), ("decision", "decisions"),
                             ("action", "actions"), ("people", "people"), ("topic", "topics"), ("link", "links")]
                if let k = known.first(where: { h.contains($0.0) }) { section = k.1 }
                else if e.title.isEmpty, !h.contains("meeting notes"), !h.isEmpty { e.title = String(line.drop { $0 == "#" || $0 == " " }) }
                continue
            }
            if line.hasPrefix("---") || line.hasPrefix("*Note") || line.hasPrefix("(") { continue }
            var item = line
            while let f = item.first, "-*•0123456789. ".contains(f) { item.removeFirst() }      // bullets and numbering
            item = plain(item)
            guard !item.isEmpty else { continue }
            switch section {
            case "title": if e.title.isEmpty { e.title = item }
            case "summary": e.summary += (e.summary.isEmpty ? "" : " ") + item
            case "points": add(&e.points, item)
            case "decisions": add(&e.decisions, item)
            case "actions":
                if let c = item.firstIndex(of: ":"), item.distance(from: item.startIndex, to: c) < 40 {
                    e.actions.append((String(item[..<c]).trimmingCharacters(in: .whitespaces),
                                      String(item[item.index(after: c)...]).trimmingCharacters(in: .whitespaces)))
                } else { e.actions.append(("", item)) }
            case "people": if !speaker(item) { add(&e.people, name(item)) }
            case "topics": add(&e.topics, name(item))
            case "links": links.append(item)
            default: continue
            }
        }
        e.title = plain(e.title)
        e.people.removeAll { p in e.topics.contains { $0.caseInsensitiveCompare(p) == .orderedSame } } // one page per name
        parseLinks(links.joined(separator: "\n"), into: &e)
        for a in e.actions where e.people.contains(where: { $0.caseInsensitiveCompare(a.who) == .orderedSame }) {
            let link = Link(from: a.who, relation: "owns", to: a.what)
            if !e.links.contains(link) { e.links.append(link) }
        }
        return e
    }

    /// Without markdown emphasis or asides in parentheses.
    static func plain(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        while let open = t.range(of: " ("), let close = t.range(of: ")", range: open.upperBound..<t.endIndex) {
            t.removeSubrange(open.lowerBound..<close.upperBound)
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// A second, short pass for the graph: the notes (not the transcript) and the names found in them. Asked in the
    /// same breath as the notes, LFM3 left links out or echoed the format.
    static func linkPrompt(_ e: Extract) -> String? {
        let names = e.people + e.topics
        guard names.count > 1 else { return nil }
        let notes = ([e.summary] + e.points + e.decisions + e.actions.map { "\($0.who): \($0.what)" }).joined(separator: "\n")
        return """
            \(notes)

            Names: \(names.joined(separator: "; "))

            How are these names related in the notes above? One line each, as: name | relation | name
            Relation is one of: \(relations.joined(separator: ", ")). Use only the names listed.
            """
    }

    /// Links between known names only, so the graph never grows nodes from a stray phrase.
    static func parseLinks(_ reply: String, into e: inout Extract) {
        let names = e.people + e.topics
        func known(_ s: String) -> String? {
            let n = name(plain(s)).trimmingCharacters(in: CharacterSet(charactersIn: "-*• "))
            return names.first { $0.caseInsensitiveCompare(n) == .orderedSame }
        }
        for line in reply.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 3, let a = known(parts[0]), let b = known(parts[2]), a != b else { continue }
            let r = parts[1].lowercased().replacingOccurrences(of: " ", with: "-")
            let link = Link(from: a, relation: relations.contains(r) ? r : "mentions", to: b)
            if !e.links.contains(link) { e.links.append(link) }
        }
    }

    /// Speaker labels are not people: they have no page.
    static func speaker(_ s: String) -> Bool {
        let l = s.lowercased()
        return ["me", "them", "i", "you"].contains(l) || l.hasPrefix("speaker ") || l.hasPrefix("remote ")
    }

    /// A name that is safe as a file name and a wikilink.
    static func name(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|#^[]")
        return String(s.components(separatedBy: bad).joined().trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
    }

    /// `[[Rahul]]` for a known entity, plain text otherwise.
    static func ref(_ s: String, _ e: Extract) -> String {
        (e.people + e.topics).first { $0.caseInsensitiveCompare(name(s)) == .orderedSame }.map { "[[\($0)]]" } ?? s
    }
    static func linked(_ text: String, _ e: Extract) -> String {
        var t = text
        for n in (e.people + e.topics).sorted(by: { $0.count > $1.count }) where n.count > 2 {
            if let r = t.range(of: n, options: [.caseInsensitive]), !t[..<r.lowerBound].hasSuffix("[[") {
                t.replaceSubrange(r, with: "[[\(n)]]")
            }
        }
        return t
    }

    /// The meeting's own notes, by file name.
    static func meetingFiles(_ e: Extract, folder: String, when: String, speakers: [String]) -> [String: String] {
        let title = e.title.isEmpty ? "Meeting" : e.title
        func list(_ items: [String]) -> String { items.isEmpty ? "_None._\n" : items.map { "- \(linked($0, e))\n" }.joined() }
        var summary = "# \(title)\n\n\(when) · \(speakers.joined(separator: ", "))\n\n"
        summary += "## Summary\n\n\(e.summary.isEmpty ? "_None._" : linked(e.summary, e))\n\n## Key points\n\n\(list(e.points))\n"
        if !e.people.isEmpty { summary += "## People\n\n\(e.people.map { "[[\($0)]]" }.joined(separator: " · "))\n\n" }
        if !e.topics.isEmpty { summary += "## Topics\n\n\(e.topics.map { "[[\($0)]]" }.joined(separator: " · "))\n\n" }
        summary += "[[\(folder)/notes/decisions|Decisions]] · [[\(folder)/notes/actions|Actions]] · [[\(folder)/notes/graph|Graph]] · [[\(folder)/transcripts/transcript|Transcript]]\n"
        let back = "[[\(folder)/notes/summary|\(title)]]\n\n"
        let actions = e.actions.isEmpty ? "_None._\n"
            : e.actions.map { "- [ ] \($0.who.isEmpty ? "" : "**\(ref($0.who, e))**: ")\(linked($0.what, e))\n" }.joined()
        let graph = e.links.isEmpty ? "_None._\n" : e.links.map { "- \(ref($0.from, e)) → \($0.relation) → \(ref($0.to, e))\n" }.joined()
        return ["summary.md": summary,
                "decisions.md": "# Decisions\n\n\(back)\(list(e.decisions))",
                "actions.md": "# Actions\n\n\(back)\(actions)",
                "graph.md": "# Graph\n\n\(back)Relations: \(relations.joined(separator: ", ")). See [[Ontology]].\n\n\(graph)"]
    }

    /// An entity's page with this meeting's section added (or replaced, when the meeting is processed again).
    static func entityPage(_ existing: String?, entity: String, kind: String, folder: String, title: String, _ e: Extract) -> String {
        var page = existing ?? "# \(entity)\n\n\(kind). Every meeting it came up in, newest last.\n"
        let head = "## [[\(folder)/notes/summary|\(title.isEmpty ? folder : title)]]"
        if let r = page.range(of: "\n\(head)\n") {                       // reprocessed: drop the old section
            let end = page.range(of: "\n## ", range: r.upperBound..<page.endIndex)?.lowerBound ?? page.endIndex
            page.removeSubrange(r.lowerBound..<end)
        }
        let same = { (s: String) in name(s).caseInsensitiveCompare(entity) == .orderedSame }
        var facts = e.links.filter { same($0.from) || same($0.to) }.map { "- \(ref($0.from, e)) → \($0.relation) → \(ref($0.to, e))" }
        facts += e.actions.filter { same($0.who) || $0.what.localizedCaseInsensitiveContains(entity) }.map { "- Action: \(linked($0.what, e))" }
        facts += e.decisions.filter { $0.localizedCaseInsensitiveContains(entity) }.map { "- Decided: \(linked($0, e))" }
        if facts.isEmpty { facts = ["- Came up."] }
        return page.trimmingCharacters(in: .newlines) + "\n\n\(head)\n\n\(facts.joined(separator: "\n"))\n"
    }

    static let ontology = """
        # Ontology

        Every link in these notes is one of five relations, so the graph stays small enough to read.

        - **decided**: someone decided something
        - **owns**: someone is responsible for something
        - **mentions**: something came up in connection with something else
        - **blocks**: something is in the way of something else
        - **follows-up**: something continues or depends on something earlier

        People live in People/, everything else that was discussed in Topics/. Each meeting has its own folder
        with transcripts/ and notes/.

        """
}
