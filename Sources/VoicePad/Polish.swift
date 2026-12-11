import Foundation

/// The text side of the clean-up: S1-mini's input format and the checks on its answer.
/// S1-mini (Superwhisper) is trained for one job, turning a raw ASR transcript into clean written text, so
/// a dictated question or command comes back cleaned, never answered. It is steered only by the exact
/// system prompt and control line it was trained on: changing either garbles its output.
enum Polish {
    /// The user's choice on S1-mini's three trained axes (Styling, Structure, Context); only these values exist.
    struct Style: Equatable {
        static let stylings = ["casual", "semi-casual", "semi-formal", "formal"]
        var styling = "semi-formal"
        var lists = true
        var email = false
        var control: String {
            "[Styling: \(Self.stylings.contains(styling) ? styling : "semi-formal")] [Structure: \(lists ? "lists" : "prose")] [Context: \(email ? "email" : "general")]"
        }
    }

    /// Email layout (greeting, body and sign-off on their own lines) is on while writing in a mail app or a
    /// webmail tab, and off everywhere else.
    static func isEmail(bundle: String, window: String) -> Bool {
        let apps = ["com.apple.mail", "com.microsoft.outlook", "com.readdle.smartemail", "com.readdle.spark", "it.bloop.airmail",
                    "com.mimestream.mimestream", "com.superhuman.electron", "org.mozilla.thunderbird", "io.canarymail"]
        let w = window.lowercased()
        return apps.contains { bundle.lowercased().hasPrefix($0) } || ["gmail", "outlook", "proton mail", "fastmail", "yahoo mail"].contains { w.contains($0) }
    }

    /// Everything before the transcript. Fixed per style, so it runs through the model once and is kept as a KV cache.
    static func head(_ style: Style) -> String {
        """
        <|im_start|>system
        You are a text normalizer for speech-to-text transcripts. The input begins with a control line specifying the styling, structure, and context settings; clean the transcript to match those settings and output only the cleaned text.<|im_end|>
        <|im_start|>user
        \(style.control)

        """
    }

    /// The transcript and the assistant turn, with the empty think block S1-mini was trained with.
    static func tail(_ raw: String) -> String {
        "\(asr(raw))<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
    }

    /// Phonon's full stops would seal a sentence off from the correction that follows it ("…is slow. Sorry,
    /// the queue…"), so they go. Its commas stay, because they mark where spoken list items end ("call the
    /// bank, email Sarah and finish the deck"), and so do its capitals (names). Measured on the test cases.
    static func asr(_ s: String) -> String {
        s.replacingOccurrences(of: #"[.?!;:]+(?=\s|$)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Long dictations go in chunks of whole sentences, as S1-mini's model card advises: in one long pass it
    /// starts keeping both sides of a correction.
    static func chunks(_ raw: String, words: Int = 60) -> [String] {
        var out: [String] = [], cur = ""
        for s in sentences(raw) {
            if !cur.isEmpty, tokens(cur).count + tokens(s).count > words { out.append(cur); cur = "" }
            cur += cur.isEmpty ? s : " " + s
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Cleaned chunks back into one text; a list keeps a blank line around it.
    static func join(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.reduce("") { out, p in
            out.isEmpty ? p : out + (out.hasSuffix("\n") || out.contains("\n- ") || p.contains("\n") ? "\n\n" : " ") + p
        }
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

    /// S1-mini v1 is English only, while Phonon-2 also hears other European languages: those are typed as heard.
    /// ponytail: a stop-word count, not a language detector; NLLanguageRecognizer if this misfires.
    static func isEnglish(_ s: String) -> Bool {
        let w = tokens(s)
        guard w.count >= 4 else { return true }
        return w.filter { english.contains($0) }.count * 6 >= w.count
    }
    private static let english: Set<String> = ["the", "a", "an", "and", "or", "but", "to", "of", "in", "on", "at", "for", "with",
        "is", "are", "was", "be", "it", "this", "that", "i", "you", "we", "he", "she", "they", "my", "your", "our", "can",
        "will", "do", "not", "no", "so", "if", "what", "have", "has", "me", "us", "it's", "i'm", "let's", "please", "just", "from"]

    /// The model's answer if it is a plausible clean-up of `raw`, otherwise `raw` tidied by hand. Numbered
    /// items become bullets. Dictation must never type what wasn't said, and fillers and corrections only
    /// remove words, so an answer much longer or much shorter than the speech is refused.
    static func accept(raw: String, cleaned: String) -> String {
        let c = cleaned.replacingOccurrences(of: #"(?m)^\s*\d+\.\s+"#, with: "- ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let r = tokens(raw).count, n = tokens(c).count
        if c.isEmpty { return r <= 3 ? "" : basic(raw) }          // "um" alone rightly cleans to nothing
        guard n <= r + 2, n * 4 >= r else { return basic(raw) }
        return c
    }

    /// Capital first letter and a closing full stop: the fallback when the model is off, unsure or unavailable.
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
