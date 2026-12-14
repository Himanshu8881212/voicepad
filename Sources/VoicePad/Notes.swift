import Foundation

/// Meeting notes as plain markdown that links up into a knowledge graph (Obsidian reads it as one; so does any
/// editor). LFM3 writes tagged lines; this file turns them into files. Pure: tested in Tests/main.swift.
///
/// Meetings/                              the vault
///   Ontology.md                          the fixed relation types
///   People/Rahul.md, Topics/Pricing.md   one page per entity, a section per meeting it came up in
///   2026-12-13 1530 Pricing review/
///     transcripts/transcript.md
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

    /// What LFM3 (1.7B) is asked about the transcript, a plain question at a time. All of it in one prompt, however
    /// laid out, made it reason aloud or repeat the instructions as soon as a meeting was messy.
    static let questions: [(section: String, ask: String, start: String)] = [
        ("Summary", "Summarize this meeting in two or three sentences.", "The meeting "),
        ("Title", "Give this meeting a title of 2 to 6 words. Reply with only the title.", ""),
        ("Key points", "List the key points as short bullets.", "- "),
        ("Actions", "Which tasks will someone do after this meeting? One bullet each, as: - Name: task. If there are none, reply None.", "- "),
        ("Decisions", "What was decided in this meeting? List the decisions as bullets. If there were none, reply None.", "- "),
        ("People", "Which people are mentioned by name? List only the names as bullets. If there were none, reply None.", "- "),
        ("Topics", "Which projects, products or subjects did they discuss? List up to 6 as bullets of 1 to 3 words.", "- "),
    ]
    static func context(_ transcript: String) -> String { "Transcript of a meeting:\n\n\(Ask.clip(transcript, max: 120_000))" }

    /// The bullets at the start of an answer: not what follows the list, and nothing when it opens by saying there are none.
    static func bullets(_ answer: String) -> [String] {
        var out: [String] = []
        for l in answer.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) where !l.isEmpty {
            guard let f = l.first, "-*•".contains(f), !l.hasPrefix("**") else { break }
            let item = String(l.dropFirst()).trimmingCharacters(in: .whitespaces)
            let words = item.lowercased().split { !$0.isLetter }
            let nothing = ["other", "additional", "further", "more", "explicit", "specific", "clear", "formal", "decisions", "decision", "tasks", "people", "names"]
            if words.first == "none" || (words.first == "no" && words.count > 1 && nothing.contains(String(words[1]))) || out.contains(item) { break }
            if !item.isEmpty, !item.contains("[") { out.append(item) }      // "[Name]: …" is the format, not an answer
        }
        return Array(out.prefix(8))
    }
    /// While an answer streams (its first bullet is already there): true once it is past its list.
    static func listEnded(_ text: String) -> Bool {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > 1 else { return false }
        if lines.count > 10 { return true }
        let now = lines.last!.trimmingCharacters(in: .whitespaces)
        return now.first.map { !"-*•".contains($0) || now.hasPrefix("**") } ?? false
    }

    /// The answers → notes, checked against the transcript: people must have been named in it, a task with an owner
    /// is an action and not a decision, and names that come up in one fact are joined in the graph.
    static func assemble(_ answers: [String], transcript: String) -> Extract {
        var e = parse(zip(questions, answers).map { q, a in
            // An answer's own headings would end its section.
            "# \(q.section)\n" + a.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }.joined(separator: "\n")
        }.joined(separator: "\n"))
        e.people.removeAll { !transcript.contains($0) || $0.first?.isLowercase == true }
        e.topics = Array(e.topics.filter { t in
            t.split(separator: " ").count <= 5 && !t.contains(",")
                && t.split(separator: " ").contains { $0.count > 2 && transcript.localizedCaseInsensitiveContains($0.prefix(5)) }
        }.prefix(6))
        e.decisions.removeAll { owner($0) != nil || $0.lowercased().hasPrefix("there ") }
        // Next to tasks with an owner, the ones without are remarks ("The update is blocked until…").
        if e.actions.contains(where: { !$0.who.isEmpty }) { e.actions.removeAll { $0.who.isEmpty } }
        e.actions = e.actions.enumerated().filter { i, a in !e.actions[..<i].contains { $0 == a } }.map(\.element)
        e.links.removeAll { l in !e.people.contains(l.from) }
        return e
    }

    /// "Meera will inspect the parts" → Meera, inspect the parts.
    static func owner(_ s: String) -> (who: String, what: String)? {
        for verb in [" will ", " is to ", " to "] {
            if let r = s.range(of: verb), s[..<r.lowerBound].split(separator: " ").count <= 2, s.first?.isUppercase == true,
               verb != " to " || speaker(String(s[..<r.lowerBound])) {
                return (String(s[..<r.lowerBound]), String(s[r.upperBound...]))
            }
        }
        return nil
    }

    /// Two names in one point, decision or action that the model left apart are joined as "mentions".
    static func joinMentions(_ e: inout Extract) {
        let names = e.people + e.topics
        for fact in e.points + e.decisions + e.actions.map({ "\($0.who) \($0.what)" }) {
            let here = names.filter { fact.localizedCaseInsensitiveContains($0) }
            for (i, a) in here.enumerated() { for b in here.dropFirst(i + 1)
                where !e.links.contains(where: { ($0.from == a && $0.to == b) || ($0.from == b && $0.to == a) }) {
                e.links.append(Link(from: a, relation: "mentions", to: b))
            } }
        }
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
            if let r = item.range(of: #"^([-*•\s]|\d+[.)]\s)+"#, options: .regularExpression) { item.removeSubrange(r) } // bullets and numbering
            item = plain(item)
            let bare = item.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            guard !item.isEmpty, bare != "none", !bare.hasPrefix("none "), section == "summary" || item.count < 240 else { continue }
            switch section {
            case "title": if e.title.isEmpty { e.title = item }
            case "summary": e.summary += (e.summary.isEmpty ? "" : " ") + item
            case "points": add(&e.points, item)
            case "decisions": add(&e.decisions, item)
            case "actions":
                if let c = item.firstIndex(of: ":"), item.distance(from: item.startIndex, to: c) < 40 {
                    e.actions.append((String(item[..<c]).trimmingCharacters(in: .whitespaces),
                                      String(item[item.index(after: c)...]).trimmingCharacters(in: .whitespaces)))
                } else { e.actions.append(owner(item) ?? ("", item)) }
            case "people": if !speaker(name(item)) { add(&e.people, name(item)) }
            case "topics": add(&e.topics, name(item))
            case "links": links.append(item)
            default: continue
            }
        }
        e.title = plain(e.title).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'."))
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
    static func linkPrompt(_ e: Extract) -> (notes: String, ask: String)? {
        let names = e.people + e.topics
        guard names.count > 1 else { return nil }
        let notes = ([e.summary] + e.points + e.decisions + e.actions.map { "\($0.who): \($0.what)" }).joined(separator: "\n")
        return (notes, """
            Names: \(names.joined(separator: "; "))

            How are these names related in the notes above? One line each, as: name | relation | name
            Relation is one of: \(relations.joined(separator: ", ")). Use only the names listed.
            """)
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
        var page = existing ?? "# \(entity)\n\n\(kind)\(intro)\n"
        let head = "## [[\(folder)/notes/summary|\(title.isEmpty ? folder : title)]]"
        page = without(folder, page)                                    // reprocessed: drop the old section
        let same = { (s: String) in name(s).caseInsensitiveCompare(entity) == .orderedSame }
        var facts = e.links.filter { same($0.from) || same($0.to) }.map { "- \(ref($0.from, e)) → \($0.relation) → \(ref($0.to, e))" }
        facts += e.actions.filter { same($0.who) || $0.what.localizedCaseInsensitiveContains(entity) }.map { "- Action: \(linked($0.what, e))" }
        facts += e.decisions.filter { $0.localizedCaseInsensitiveContains(entity) }.map { "- Decided: \(linked($0, e))" }
        if facts.isEmpty { facts = ["- Came up."] }
        return page.trimmingCharacters(in: .newlines) + "\n\n\(head)\n\n\(facts.joined(separator: "\n"))\n"
    }

    private static let intro = ". Came up in these meetings, newest last."

    /// An entity's page without a meeting's section.
    static func without(_ folder: String, _ page: String) -> String {
        guard let r = page.range(of: "\n## [[\(folder)/notes/summary") else { return page }
        let end = page.range(of: "\n## ", range: r.upperBound..<page.endIndex)?.lowerBound ?? page.endIndex
        return page.replacingCharacters(in: r.lowerBound..<end, with: "")
    }
    /// True when nothing is left on an entity's page but what VoicePad starts it with.
    static func bare(_ page: String) -> Bool {
        let lines = page.split(separator: "\n").filter { !$0.allSatisfy(\.isWhitespace) }
        return lines.count <= 2 && lines.first?.hasPrefix("# ") != false && lines.dropFirst().allSatisfy { $0.hasSuffix(", newest last.") }      // 0.3.0 worded it differently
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
