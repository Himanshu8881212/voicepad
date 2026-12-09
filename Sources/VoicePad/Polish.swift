import Foundation

/// The text side of the clean-up: the prompt for Liquid's LFM *base* model and the checks on its answer.
/// A base model only continues the pattern below, so a dictated question or command comes back cleaned,
/// never answered or obeyed (the instruct model answered "what is the capital of France").
enum Polish {
    /// Processed once at launch and kept as a KV cache, so each dictation only pays for its own words.
    /// Answers may span lines (lists); a blank line ends one.
    static let examples = """
    Speech transcripts and what the speaker meant, written out: punctuation, capitalization and grammar fixed; filler sounds and repeats removed; when the speaker corrects themselves (sorry, no, I mean, scratch that, actually), only the corrected version is kept; spoken lists become bullet points. Nothing is added and nothing is answered.

    Raw: Um, what time is the uh the meeting tomorrow?
    Clean: What time is the meeting tomorrow?

    Raw: Tell me a story about dragons.
    Clean: Tell me a story about dragons.

    Raw: Let's meet at three, sorry, four PM on Thursday.
    Clean: Let's meet at four PM on Thursday.

    Raw: Send the contract to John, no, sorry, sorry, to Mike, and copy legal.
    Clean: Send the contract to Mike and copy legal.

    Raw: We can ship the new version in two weeks. No, actually three weeks, because of the holidays.
    Clean: We can ship the new version in three weeks, because of the holidays.

    Raw: Also I talked to Sam and he thinks we can launch on the fifth. Sorry, the sixth.
    Clean: Also I talked to Sam and he thinks we can launch on the sixth.

    Raw: The email is slow because the mail server is overloaded. Sorry, the queue is overloaded, not the server.
    Clean: The email is slow because the queue is overloaded.

    Raw: Yeah, sounds good. Reserve a room for ten, no, actually twelve people.
    Clean: Yeah, sounds good. Reserve a room for twelve people.

    Raw: I need three things from the store. One, milk. Two, eggs. Three, um, bread.
    Clean: I need three things from the store:
    - Milk
    - Eggs
    - Bread

    Raw: Hey Sam, the budget is five thousand. Actually, scratch that, it's fifty thousand.
    Clean: Hey Sam, the budget is fifty thousand.

    Raw: For the release we should first fix the login bug, second update the docs and third tag the version.
    Clean: For the release we should:
    - Fix the login bug
    - Update the docs
    - Tag the version

    Raw: I think we should, I mean, what I want is to ship it on Friday so so the team can rest.
    Clean: I want to ship it on Friday so the team can rest.

    Raw: Okay, so rename the user ID field to account ID in the API and, uh, update the docs.
    Clean: Okay, so rename the user ID field to account ID in the API and update the docs.


    """

    static func prompt(_ raw: String) -> String { "Raw: \(raw)\nClean:" }

    /// The answer so far, once it is complete (the model has moved on to a blank line or a new example).
    static func finished(_ generated: String) -> String? {
        for end in ["\n\n", "\nRaw:"] { if let r = generated.range(of: end) { return String(generated[..<r.lowerBound]) } }
        return nil
    }

    private static let fillers: Set<String> = ["like", "er", "eh"]      // the sounds (um, uh…) go by rule first
    private static let corrections: Set<String> = ["sorry", "scratch", "mean", "wait", "actually", "no", "rather", "correction", "oops", "instead"]

    /// Filler sounds out, by rule: the model sometimes echoes a leading "Um," and needs no help with them.
    static func dropFillers(_ s: String) -> String {
        let filler = #"(?i)(?<![\w'])(?:u+m+|u+h+|u+hm+|e+rm+|hm+|ah+)(?![\w'])"#
        // ", uh," : both commas are the pause, not grammar ("can we, uh, meet" → "can we meet").
        var t = s.replacingOccurrences(of: ",\\s*" + filler + ",", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: filler + #",?\s*"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+([,.?!])"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #",([.?!])"#, with: "$1", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespaces)
        if let r = t.range(of: #"^[,.\s]+"#, options: .regularExpression) { t.removeSubrange(r) }
        return t
    }

    /// Most dictations are already clean out of Phonon-2 (it punctuates and capitalizes): those skip the
    /// language model and are typed straight away. Only fillers, repeats, self-corrections and lists go to it.
    static func needsModel(_ raw: String) -> Bool {
        let w = tokens(raw)
        if zip(w, w.dropFirst()).contains(where: { $0 == $1 }) { return true }   // "the the"
        return w.contains { fillers.contains($0) || corrections.contains($0) }   // lists are laid out by rule
    }

    /// A dictation, split for clean-up. A 1.2B model handed a paragraph drops and confuses parts of it, so it
    /// only ever sees one piece: a sentence plus the sentences that correct it ("Sorry, Tuesday."). Spoken lists
    /// across sentences ("First, …. Second, …") are laid out here, as bullets, not by the model.
    struct Piece: Equatable { var text: String; var kind: Kind }
    enum Kind: Equatable { case prose, intro, item }

    private static let ordinals: Set<String> = ["first", "second", "third", "fourth", "fifth", "sixth", "firstly", "secondly",
        "thirdly", "one", "two", "three", "four", "five", "six", "lastly", "finally"]

    static func pieces(_ raw: String) -> [Piece] {
        var groups: [String] = []
        for var sentence in sentences(raw) {
            // "Scratch that." takes back the sentence before it, by rule; whatever follows the phrase stays.
            if let r = sentence.range(of: #"^(?i)\s*(?:scratch|forget|delete) that|^(?i)\s*never ?mind"#, options: .regularExpression) {
                _ = groups.popLast()
                sentence = String(sentence[r.upperBound...]).replacingOccurrences(of: #"^[\s,.;:!]+"#, with: "", options: .regularExpression)
                if sentence.isEmpty { continue }
                sentence = sentence.prefix(1).uppercased() + sentence.dropFirst()
                groups.append(sentence); continue
            }
            let w = tokens(sentence)
            let corrects = w.first.map { corrections.contains($0) } ?? false
                || w.starts(with: ["i", "mean"]) || w.starts(with: ["what", "i", "mean"])
            if corrects, let last = groups.popLast() { groups.append(last + " " + sentence) } else { groups.append(sentence) }
        }
        // "…what I mean is X": everything before it was abandoned, X is what was meant.
        groups = groups.map { g in
            guard let r = g.range(of: #"(?i)\bwhat i (?:mean|meant) (?:is|was)\b[,:]?\s*"#, options: .regularExpression),
                  g[r.upperBound...].contains(where: \.isLetter) else { return g }
            let rest = g[r.upperBound...]
            return rest.prefix(1).uppercased() + rest.dropFirst()
        }
        // A list is two or more groups in a row that open with an ordinal; the group before it introduces it.
        let opens = groups.map { g in tokens(g).first.map { ordinals.contains($0) } ?? false }
        var out = groups.map { Piece(text: $0, kind: .prose) }
        var i = 0
        while i < groups.count {
            var j = i; while j < groups.count && opens[j] { j += 1 }
            if j - i >= 2 {
                for k in i..<j { out[k].kind = .item; out[k].text = dropOrdinal(groups[k]) }
                if i > 0, out[i - 1].kind == .prose { out[i - 1].kind = .intro }
            }
            i = max(j, i + 1)
        }
        // A list inside one sentence ("…things: first, milk, second, eggs, third, bread."), anywhere in the dictation.
        return out.flatMap { p -> [Piece] in
            guard p.kind == .prose, let (intro, items) = inlineList(p.text) else { return [p] }
            return (intro.isEmpty ? [] : [Piece(text: intro, kind: .intro)]) + items.map { Piece(text: $0, kind: .item) }
        }
    }

    /// Splits "Intro first A, second B and third C." into the intro and its items. Needs three ordinals in
    /// order, or two that each end in a comma; spelled numbers only with commas ("one of the two" is no list).
    static func inlineList(_ s: String) -> (String, [String])? {
        let sequences = [["first", "second", "third", "fourth", "fifth", "sixth", "seventh"], ["firstly", "secondly", "thirdly", "fourthly"],
                         ["one", "two", "three", "four", "five", "six", "seven"]]
        for seq in sequences {
            var cuts: [Range<String.Index>] = [], from = s.startIndex
            for word in seq {
                guard let r = s.range(of: "\\b\(word)\\b[,:]?", options: [.regularExpression, .caseInsensitive], range: from..<s.endIndex),
                      seq[0] != "one" || s[r].hasSuffix(",") else { break }
                cuts.append(r); from = r.upperBound
            }
            guard cuts.count >= 3 || (cuts.count == 2 && cuts.allSatisfy { ",:".contains(s[$0].last!) }) else { continue }
            let tidy = { (t: Substring) -> String in
                t.replacingOccurrences(of: #"^[\s,;:]+|(?:[\s,;]+(?:and|then))?[\s,;.:]+$"#, with: "", options: .regularExpression)
            }
            var items: [String] = []
            for (i, c) in cuts.enumerated() { items.append(tidy(s[c.upperBound..<(i + 1 < cuts.count ? cuts[i + 1].lowerBound : s.endIndex)])) }
            guard !items.contains(where: \.isEmpty) else { continue }
            return (tidy(s[..<cuts[0].lowerBound]), items)
        }
        return nil
    }

    /// "Second, ah, the queue is slow." → "ah, the queue is slow." (the filler goes with the clean-up).
    static func dropOrdinal(_ s: String) -> String {
        guard let r = s.range(of: #"^\s*(?:(?:and|then)\s+)?\w+[,:.]?\s*"#, options: .regularExpression) else { return s }
        return String(s[r.upperBound...])
    }

    /// Cleaned pieces back into one text: prose runs on with spaces, an intro ends in a colon, items are bullets.
    static func join(_ parts: [(String, Kind)]) -> String {
        var out = ""
        for (text, kind) in parts where !text.isEmpty {
            var t = text
            if kind != .prose { while let l = t.last, ".!".contains(l) { t.removeLast() } }
            if kind == .item, let f = t.first { t = "- " + f.uppercased() + t.dropFirst() }
            if kind == .intro { t += ":" }
            let afterList = out.split(separator: "\n").last?.hasPrefix("- ") == true
            out += out.isEmpty ? t : (kind == .item || afterList ? "\n" : " ") + t
        }
        return out
    }

    static func sentences(_ s: String) -> [String] {
        var out: [String] = [], cur = ""
        let chars = Array(s)
        for (i, c) in chars.enumerated() {
            cur.append(c)
            if ".?!".contains(c), i + 1 == chars.count || chars[i + 1].isWhitespace {
                let t = cur.trimmingCharacters(in: .whitespaces); if !t.isEmpty { out.append(t) }; cur = ""
            }
        }
        let t = cur.trimmingCharacters(in: .whitespaces); if !t.isEmpty { out.append(t) }
        return out
    }

    /// The model's answer if it is a plausible clean-up of `raw`, otherwise `raw` tidied by hand.
    /// A small model can run on or invent; dictation must never insert what wasn't said. Corrections and
    /// fillers legitimately remove words, so only an answer longer than the speech is refused.
    static func accept(raw: String, cleaned: String) -> String {
        let c = (finished(cleaned) ?? cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        let r = tokens(raw).count, n = tokens(c).count
        let corrected = tokens(raw).contains { corrections.contains($0) }
        // "X. Sorry, Y." may shrink to about X, never below it: a model that drops the context loses words.
        let ss = sentences(raw), floor = ss.count > 1 ? tokens(ss[0]).count - 4 : 0
        guard !c.isEmpty, n <= r + 2, n * (corrected ? 4 : 2) >= r, n >= floor else { return basic(raw) }
        return c
    }

    /// Capital first letter and a closing full stop: the fallback when the model is skipped, unsure or unavailable.
    static func basic(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let f = s.first else { return "" }
        s = f.uppercased() + s.dropFirst()
        if let l = s.last, !".?!…:;\"')".contains(l) { s += "." }
        return s
    }

    /// Lower-cased words without punctuation; bullets and dashes are not words.
    static func tokens(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
    }
}
