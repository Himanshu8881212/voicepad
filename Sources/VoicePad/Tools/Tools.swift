import Foundation

/// The tools LFM3 may call, in its own format: definitions go in the system turn as `<tools>` JSON lines,
/// calls come back as `<tool_call><function=…><parameter=…>`, results go in as a `tool` turn. A request is
/// offered only the tools its wording calls for: offered a calculator, LFM3 will use it for anything.
enum Tools {
    struct Call: Equatable { var name: String; var args: [String: String] }

    static let calc = #"{"name": "calc", "description": "Exact arithmetic and unit or currency conversion. Use it for every calculation instead of working it out yourself.", "parameters": {"type": "object", "properties": {"expression": {"type": "string", "description": "e.g. 17.5% of 2340, 2 lakh / 3, (4 + 5) * 3, 5 km in miles, 100 F to C, 50 USD in EUR"}}, "required": ["expression"]}}"#
    static func now(_ today: String) -> String {
        #"{"name": "now", "description": "The current date and time, and date arithmetic. Today is "# + today + #".", "parameters": {"type": "object", "properties": {"op": {"type": "string", "enum": ["now", "weekday", "add", "days_between"]}, "date": {"type": "string", "description": "yyyy-MM-dd, today or tomorrow"}, "other": {"type": "string", "description": "the second date for days_between, yyyy-MM-dd"}, "days": {"type": "integer", "description": "days to add (negative to subtract)"}}, "required": ["op"]}}"#
    }
    static let define = #"{"name": "define", "description": "Meanings and spelling of an English word from the Mac's dictionary.", "parameters": {"type": "object", "properties": {"word": {"type": "string"}}, "required": ["word"]}}"#
    static let translate = #"{"name": "translate", "description": "Translate text on this Mac with Apple's translation.", "parameters": {"type": "object", "properties": {"text": {"type": "string"}, "to": {"type": "string", "description": "target language, e.g. French or fr"}}, "required": ["text", "to"]}}"#
    static let search = #"{"name": "web_search", "description": "Search the web. Returns titles, URLs and snippets.", "parameters": {"type": "object", "properties": {"query": {"type": "string"}}, "required": ["query"]}}"#
    static let fetch = #"{"name": "fetch_page", "description": "Read the text of web pages found by web_search.", "parameters": {"type": "object", "properties": {"urls": {"type": "string", "description": "up to 3 URLs, separated by spaces"}}, "required": ["urls"]}}"#

    private static let languages = ["english", "french", "german", "spanish", "italian", "portuguese", "dutch", "japanese", "chinese",
                                    "mandarin", "korean", "arabic", "russian", "hindi", "turkish", "polish", "ukrainian", "vietnamese",
                                    "thai", "indonesian", "swedish", "danish", "norwegian", "finnish", "greek", "czech", "hebrew"]

    /// The tool definitions a request should see, from its wording; `web` only when web lookups are on.
    static func offer(_ spoken: String, selection: String, web: Bool, today: String) -> [String] {
        let w = Set(Polish.tokens(spoken.lowercased()).map { $0.trimmingCharacters(in: .punctuationCharacters) })
        let s = spoken.lowercased()
        var out: [String] = []
        let maths = ["percent", "plus", "minus", "times", "divided", "multiply", "multiplied", "sum", "total", "average", "convert",
                     "much", "many", "cost", "price", "split", "tip", "interest", "lakh", "crore", "km", "miles", "kg", "pounds", "celsius",
                     "fahrenheit", "dollars", "euros", "rupees", "usd", "eur", "inr", "gbp", "calculate", "add", "subtract", "square"]
        if s.contains(where: \.isNumber) || !w.isDisjoint(with: maths) || s.contains("%") { out.append(calc) }
        let dates = ["today", "date", "day", "days", "week", "weeks", "month", "months", "year", "time", "tomorrow", "yesterday",
                     "until", "ago", "weekday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "christmas"]
        if !w.isDisjoint(with: dates) { out.append(now(today)) }
        // A dictionary is for words: not for "what does this mean" about a selected sentence.
        if !w.isDisjoint(with: ["define", "definition", "meaning", "mean", "means", "spell", "spelling", "spelled", "word"]),
           Polish.tokens(selection).count <= 1 { out.append(define) }
        if w.contains("translate") || !w.isDisjoint(with: languages) { out.append(translate) }
        // The web: for questions about the world, not about the selected text, and not for sums calc can do
        // (currency included: calc fetches the day's rates itself).
        let lookup = !w.isDisjoint(with: ["search", "look", "latest", "news", "current", "online", "web"])
        if web, (selection.isEmpty && !out.contains(calc)) || lookup {
            out += [search, fetch]
        }
        return out
    }

    /// With the web on, answers must come from what was fetched, with their sources.
    static let webRule = "When you use web_search, read the best results with fetch_page and answer only from the text you got. End with the URLs you used. If they don't contain the answer, say so instead of guessing."

    /// The system turn that lists the tools, as LFM3's template writes it.
    static func system(_ tools: [String], extra: String = "") -> String {
        "<|im_start|>system\n\(extra.isEmpty ? "" : extra + "\n\n")<tools>\n\(tools.joined(separator: "\n"))\n</tools><|im_end|>\n"
    }

    static func response(_ results: [String]) -> String {
        "<|im_start|>tool\n" + results.map { "<tool_response>\n\($0)\n</tool_response>" }.joined(separator: "\n") + Chat.end
    }

    /// The calls in an answer, in order.
    static func calls(in text: String) -> [Call] {
        let block = try! Regex(#"<tool_call>\s*<function=([\w.-]+)>(.*?)</function>\s*</tool_call>"#).dotMatchesNewlines()
        let param = try! Regex(#"<parameter=([\w.-]+)>\n?(.*?)\n?</parameter>"#).dotMatchesNewlines()
        return text.matches(of: block).compactMap { m in
            guard let name = m[1].substring, let body = m[2].substring else { return nil }
            var args: [String: String] = [:]
            for p in body.matches(of: param) { if let k = p[1].substring, let v = p[2].substring { args[String(k)] = String(v) } }
            return Call(name: String(name), args: args)
        }
    }

    /// The answer without tool-call markup (a model sometimes writes a sentence before its call).
    static func strip(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?s)<tool_call>.*?</tool_call>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One line for the session's history: what was called and the gist of what came back, never whole pages.
    static func compact(_ call: Call, _ result: String) -> String {
        let args = call.args.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
        let gist = result.count > 300 ? String(result.prefix(300)) + "…" : result
        return "\(call.name)(\(args)) → \(gist.replacingOccurrences(of: "\n", with: " "))"
    }
}
