import Foundation

/// The text side of Ask: LFM3's chat format, written out by hand (as `Polish.head` is for S1-mini) so a
/// session's KV cache can grow turn by turn instead of re-rendering the whole template each time.
/// Matches LFM3's own chat_template.jinja with thinking off (checked in Tests/lfm3-parity.txt).
enum Chat {
    static let bos = "<|startoftext|>"
    static let end = "<|im_end|>\n"
    static func system(_ s: String) -> String { "<|im_start|>system\n\(s.trimmingCharacters(in: .whitespacesAndNewlines))\(end)" }
    static func user(_ s: String) -> String { "<|im_start|>user\n\(s.trimmingCharacters(in: .whitespacesAndNewlines))\(end)" }
    /// The assistant turn with thinking switched off: the template prefills an empty think block.
    static let reply = "<|im_start|>assistant\n<think></think>"
}

/// Ask's prompts and routing. LFM3-1.7B follows a request best when it comes first and the text after it,
/// with no system prompt: a system prompt (even just the date) made it think aloud and repeat itself, and
/// text-first prompts got preambles ("Here's the formal version:"). Measured on Tests/ask-cases.txt.
enum Ask {
    enum Intent: String { case edit, write, ask }

    /// Where the answer goes: `edit` replaces the selection, `write` is typed at the caret, `ask` is shown on
    /// a card. Decided from the wording, as people phrase these three very differently. LFM3 scored 11–16
    /// of 22 at it (one-word answers, with and without examples); these rules get all 22 in no time.
    static func intent(_ spoken: String, selected: Bool) -> Intent {
        var w = Polish.tokens(spoken.lowercased()).map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
        let polite: Set<String> = ["hey", "ok", "okay", "so", "um", "uh", "please", "can", "could", "would", "will", "you", "just", "now", "and", "also"]
        if w.starts(with: ["can", "you", "tell", "me"]) || w.starts(with: ["could", "you", "tell", "me"]) { return .ask }
        // "can you make this shorter" is an edit, but "can this be shorter" and "is this correct" are questions.
        if w.count > 2, ["can", "could", "would", "will"].contains(w[0]), w[1] == "you" { w.removeFirst(2) }
        while let f = w.first, polite.contains(f), w.count > 1, !["can", "could", "would", "will"].contains(f) { w.removeFirst() }
        guard let first = w.first else { return selected ? .edit : .write }
        let ask: Set<String> = ["what", "what's", "whats", "why", "how", "how's", "who", "who's", "whom", "whose", "when", "where", "which",
                                "is", "are", "was", "were", "do", "does", "did", "can", "could", "should", "would", "will", "has", "have",
                                "explain", "summarize", "summarise", "summary", "define", "describe", "tell", "list", "compare", "count", "calculate", "convert"]
        let write: Set<String> = ["reply", "respond", "answer", "write", "draft", "compose", "email", "message", "text", "send", "say", "thank", "ask", "invite", "remind", "decline", "accept"]
        if first == "tell", w.count > 1, w[1] != "me" { return .write }      // "tell my boss I'm sick" vs "tell me why"
        if first == "translate" { return selected ? .edit : .ask }           // "translate this" vs "translate good morning"
        if write.contains(first) { return .write }
        if ask.contains(first) { return .ask }
        return selected ? .edit : .write
    }

    /// The user's turn (without its chat markers): the request first, then the selection.
    /// `tools`: tools are offered, so the request goes in bare (any note after it made LFM3 reason aloud
    /// instead of calling them; the date is in the `now` tool's description).
    static func prompt(_ spoken: String, selection: String, intent: Intent, me: String = "", web: Bool = false, tools: Bool = false, today: Date = Date()) -> String {
        let r = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = clip(selection.trimmingCharacters(in: .whitespacesAndNewlines))
        let text = switch intent {
        case .edit: "\(r):\n\n\(s)"
        case .write: (s.isEmpty ? r : "\(r):\n\n\(s)") + "\n\n(Write only the message itself\(me.isEmpty ? "" : ", signed \(me) if it needs a sign-off").)"
        case .ask where tools: s.isEmpty ? r : "\(r)\n\n\(s)"
        case .ask: (s.isEmpty ? r : "\(r)\n\n\(s)") + "\n\n(Answer briefly. Today is \(day(today)).\(web || !s.isEmpty ? "" : " If the answer depends on recent or changing facts, say you can't check them and that turning on web lookups 🌐 in VoicePad's menu would let you.")"
        }
        return text
    }

    /// For CodePad: a rough spoken request (and what the terminal shows) → a clear prompt for a coding agent.
    static func agentPrompt(_ rough: String, context: String) -> String {
        "Rewrite this spoken request as a clear, complete prompt for a coding agent. Keep every requirement and name; add none. Reply with only the prompt."
            + "\n\nRequest: \(rough.trimmingCharacters(in: .whitespacesAndNewlines))"
            + (context.isEmpty ? "" : "\n\nWhat the terminal shows:\n\(clip(context, max: 12_000))")
    }

    static func day(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "EEEE, d MMMM yyyy"; f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: d)
    }

    /// The share of LFM3's 262,144-token context a session may use. The cache never grows past it.
    static let contextShare = 0.35
    static let budget = Int(contextShare * 262_144)
    /// Older turns are summarized once the session passes this share of the budget.
    static let compactAt = 0.8
    static let keepTurns = 4
    /// At most this many rounds of tool calls per request.
    static let toolRounds = 3

    /// One exchange as it sits in the session: the user's turn (request, selection, tool results) and the answer.
    struct Turn { var user: String; var answer: String }

    /// A past exchange, rendered as the chat template renders history (thinking off).
    static func history(_ t: Turn) -> String { Chat.user(t.user) + Chat.reply + t.answer + Chat.end }

    /// How a session restarts from its compact form: the summary of older turns, then the recent ones.
    static func rebuild(summary: String, recent: [Turn]) -> String {
        Chat.bos + (summary.isEmpty ? "" : history(Turn(user: "Notes from earlier in this conversation:\n\(summary)", answer: "Noted.")))
            + recent.map(history).joined()
    }

    /// The request that folds older turns into a short note.
    static func summarize(_ turns: [Turn], previous: String) -> String {
        let text = (previous.isEmpty ? "" : "Earlier notes:\n\(previous)\n\n")
            + turns.map { "User: \(clip($0.user, max: 4000))\nAssistant: \(clip($0.answer, max: 4000))" }.joined(separator: "\n\n")
        return "Summarize this conversation as a short list of the facts, numbers, names and decisions in it. Keep every number exact.\n\n\(text)"
    }

    /// Keeps a long selection's start and end, about 12k tokens in all.
    // ponytail: ~4 characters a token (English); count real tokens if other scripts overflow the budget.
    static func clip(_ s: String, max: Int = 48_000) -> String {
        guard s.count > max else { return s }
        return "\(s.prefix(max / 2))\n[… \(s.count - max) characters cut from the middle …]\n\(s.suffix(max / 2))"
    }
}
