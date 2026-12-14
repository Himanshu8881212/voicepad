import Foundation
import MLX
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

/// Ask's model: Liquid AI's LFM3-1.7B (4-bit, MLX) on the GPU, with one KV cache that grows turn by turn,
/// so a follow-up costs only its own tokens. Text goes in with `feed` and comes out with `reply`.
/// Only 6 of LFM3's 24 layers keep a full-length cache (6 slide over 256 tokens, 12 are short
/// convolutions), about 12 KB a token.
actor Asker {
    private var model: ModelContainer?
    private var cache: [KVCache] = []
    private var stops: Set<Int> = []
    /// Tokens in the cache.
    private(set) var used = 0
    var loaded: Bool { model != nil }

    // The session: turns since the last summary, the summary of older ones, and when it was last used.
    private(set) var turns: [Ask.Turn] = []
    private(set) var summary = ""
    private(set) var lastUsed = Date.distantPast
    /// How full the session is, 0…1 of `Ask.budget`.
    var fill: Double { Double(used) / Double(Ask.budget) }
    static let sessionTimeout: TimeInterval = 15 * 60

    func load() async throws {
        guard model == nil else { return }
        let custom = ProcessInfo.processInfo.environment["VOICEPAD_ASK_MODEL"].map { URL(fileURLWithPath: $0) }
        guard let dir = custom ?? Bundle.main.url(forResource: "LFM3-1.7B-4bit", withExtension: nil) else {
            throw NSError(domain: "VoicePad", code: 4, userInfo: [NSLocalizedDescriptionKey: "Ask model missing from the app"])
        }
        Memory.cacheLimit = 64 << 20     // the GPU buffer pool, as for S1-mini
        let model = try await LLMModelFactory.shared.loadContainer(from: dir, using: #huggingFaceTokenizerLoader())
        stops = await model.perform { (_: any LanguageModel, tok: any MLXLMCommon.Tokenizer) in
            // </think> too: with thinking off it only ever starts the answer over (Tests/lfm3-parity.txt).
            Set(["<|im_end|>", "<|endoftext|>", "</think>"].compactMap { tok.convertTokenToId($0) } + [tok.eosTokenId].compactMap { $0 })
        }
        self.model = model
        try await reset()
    }

    /// Frees the weights and the session's cache (memory pressure, or idle with "Keep models ready" off).
    /// The session's compact form stays, so the next Ask picks up where it left off.
    func unload() { model = nil; cache = []; used = 0; Memory.clearCache() }

    /// "New": forgets the session.
    func newSession() async throws { turns = []; summary = ""; try await reset() }

    /// One request. `session`: part of the conversation (Ask), or a one-off in a scratch cache (Edit, Write).
    /// `tools`: definitions to offer; `run` carries out each call (at most `Ask.toolRounds` rounds).
    func ask(_ user: String, session: Bool, tools: [String] = [], run: @escaping @Sendable (Tools.Call) async -> String = { _ in "" },
             maxTokens: Int, onText: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        if session, Date().timeIntervalSince(lastUsed) > Self.sessionTimeout, !turns.isEmpty || !summary.isEmpty { try await newSession() }
        if tools.isEmpty {
            guard session else {
                let keep = (cache, used); defer { (cache, used) = keep }
                try await reset()
                return try await reply(to: Chat.bos + Chat.user(user) + Chat.reply, maxTokens: maxTokens, onText: onText)
            }
            try await resume()
            if used + (await count(user)) + maxTokens > Ask.budget { try await compact(force: true) }
            let answer = try await reply(to: Chat.user(user) + Chat.reply, maxTokens: maxTokens, onText: onText)
            turns.append(.init(user: user, answer: answer))
            lastUsed = Date()
            return answer
        }
        // With tools: a scratch run that sees the tool list, the session so far, and the request.
        let keep = (cache, used)
        try await reset()
        let history = session ? String(Ask.rebuild(summary: summary, recent: Array(turns.suffix(Ask.keepTurns))).dropFirst(Chat.bos.count)) : ""
        var prompt = Chat.bos + Tools.system(tools, extra: tools.contains(Tools.search) ? Tools.webRule : "") + history + Chat.user(user) + Chat.reply
        var notes: [String] = [], answer = ""
        for round in 0 ... Ask.toolRounds {
            let gate = Gate()
            answer = try await reply(to: prompt, maxTokens: maxTokens) { gate.pass($0, onText) }
            let calls = Tools.calls(in: answer)
            if calls.isEmpty { break }
            if round == Ask.toolRounds { answer = Tools.strip(answer); break }       // out of rounds: no more calls
            var results: [String] = []
            for c in calls { let r = await run(c); results.append(r); notes.append(Tools.compact(c, r)) }
            prompt = Tools.response(results) + Chat.reply
        }
        answer = Tools.strip(answer)
        if answer.isEmpty, let last = notes.last { answer = "I couldn't finish that answer. What I found: \(last)" }
        (cache, used) = keep
        guard session else { return answer }
        let turn = Ask.Turn(user: user + (notes.isEmpty ? "" : "\n\n(Tools: " + notes.joined(separator: "; ") + ")"), answer: answer)
        if used > 0 { try await feed(Ask.history(turn)) }      // keep the session's cache in step
        turns.append(turn)
        lastUsed = Date()
        return answer
    }

    /// A new session, or one whose model was unloaded: start from the compact form.
    private func resume() async throws {
        guard used == 0 else { return }
        try await reset()
        try await feed(Ask.rebuild(summary: summary, recent: Array(turns.suffix(Ask.keepTurns))))
    }

    /// Streams an answer, but holds back a tool call (it is markup, not an answer).
    private final class Gate: @unchecked Sendable {
        private var buffer = "", open = false, closed = false
        func pass(_ piece: String, _ out: (String) -> Void) {
            if open { out(piece); return }
            guard !closed else { return }
            buffer += piece
            let t = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty || "<tool_call>".hasPrefix(t) { return }
            if t.hasPrefix("<tool_call>") { closed = true; return }
            open = true; out(buffer)
        }
    }

    /// Past `Ask.compactAt` of the budget (or always, with `force`): older turns become a summary and the cache
    /// is rebuilt from summary + the last few turns. Run in the background after an answer.
    func compact(force: Bool = false) async throws {
        guard force || fill > Ask.compactAt, turns.count > Ask.keepTurns || force else { return }
        let older = Array(turns.dropLast(Ask.keepTurns))
        if !older.isEmpty {
            summary = try await ask(Ask.summarize(older, previous: summary), session: false, maxTokens: 400)
            turns.removeFirst(older.count)
        }
        try await reset()
        try await feed(Ask.rebuild(summary: summary, recent: turns))
    }

    /// A new, empty conversation.
    func reset() async throws {
        cache = try await model?.perform { (m: any LanguageModel, _: any MLXLMCommon.Tokenizer) in try m.newCache(parameters: nil) } ?? []
        used = 0
        Memory.clearCache()
    }

    func count(_ text: String) async -> Int {
        await model?.perform { (_: any LanguageModel, tok: any MLXLMCommon.Tokenizer) in tok.encode(text: text, addSpecialTokens: false).count } ?? 0
    }

    /// Runs `text` through the model into the cache, without generating.
    func feed(_ text: String) async throws {
        guard let model, !text.isEmpty else { return }
        let cache = cache
        let n = try await model.perform { (m: any LanguageModel, tok: any MLXLMCommon.Tokenizer) -> Int in
            let ids = tok.encode(text: text, addSpecialTokens: false)
            _ = Self.run(m, ids, cache)
            return ids.count
        }
        used += n
        quantize()
    }

    /// The session's attention cache in 8 bits: half the memory of fp16 for the same context.
    private func quantize() {
        maybeQuantizeKVCache(cache: &cache, kvBits: 8)
        Memory.clearCache()
    }

    /// Feeds `prompt` (the end of the user's turn, up to `Chat.reply`), generates the answer greedily,
    /// streaming it through `onText`, then closes the turn in the cache so the next one continues the
    /// conversation.
    func reply(to prompt: String, maxTokens: Int = 768, onText: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        guard let model else { throw Self.unloaded }
        let cache = cache, stops = stops
        let (text, n) = try await model.perform { (m: any LanguageModel, tok: any MLXLMCommon.Tokenizer) in
            Self.generate(m, tok, prompt, cache, stops, maxTokens, onText)
        }
        used += n
        quantize()
        return text
    }
    private static var unloaded: NSError { NSError(domain: "VoicePad", code: 5, userInfo: [NSLocalizedDescriptionKey: "Ask model not loaded"]) }

    /// Several questions about one text, each a turn of one conversation, so the text is read once (meeting notes).
    /// The conversation has its own cache: the user can Ask meanwhile without the two mixing. Each answer is
    /// begun for LFM3 (on a long transcript it otherwise thinks aloud), and a list stops where it ends, before the comments.
    func interview(_ text: String, _ questions: [(ask: String, start: String)], maxTokens: Int) async throws -> [String] {
        guard let model else { throw Self.unloaded }
        let stops = stops
        var cache = try await model.perform { (m: any LanguageModel, _: any MLXLMCommon.Tokenizer) in try m.newCache(parameters: nil) }
        var answers: [String] = []
        for (i, q) in questions.enumerated() {
            let list = q.start == "- ", c = cache
            let prompt = (i == 0 ? Chat.bos + Chat.user("\(text)\n\n\(q.ask)") : Chat.user(q.ask)) + Chat.reply + q.start
            let answer = try await model.perform { (m: any LanguageModel, tok: any MLXLMCommon.Tokenizer) in
                Self.generate(m, tok, prompt, c, stops, maxTokens, { _ in }, enough: { list && Notes.listEnded($0) }).0
            }
            answers.append(list ? Notes.bullets(q.start + answer).map { "- " + $0 }.joined(separator: "\n") : q.start + answer)
            maybeQuantizeKVCache(cache: &cache, kvBits: 8)
        }
        return answers
    }

    private static func generate(_ m: any LanguageModel, _ tok: any MLXLMCommon.Tokenizer, _ prompt: String, _ cache: [KVCache],
                                 _ stops: Set<Int>, _ maxTokens: Int, _ onText: (String) -> Void, enough: ((String) -> Bool)? = nil) -> (String, Int) {
        let ids = tok.encode(text: prompt, addSpecialTokens: false)
        var logits = run(m, ids, cache)
        var out: [Int] = [], det = NaiveStreamingDetokenizer(tokenizer: tok), text = ""
        while out.count < maxTokens {
            let t = argMax(logits, axis: -1).item(Int.self)
            if stops.contains(t) { break }
            out.append(t); det.append(token: t)
            if let s = det.next() { onText(s); if let enough { text += s; if enough(text) { break } } }
            logits = run(m, [t], cache)
        }
        // The cache holds the prompt and every answer token; close the turn as the template does.
        let end = tok.encode(text: Chat.end, addSpecialTokens: false)
        _ = run(m, end, cache)
        return (tok.decode(tokenIds: out).trimmingCharacters(in: .whitespacesAndNewlines), ids.count + out.count + end.count)
    }

    /// Feeds `ids` in pieces (a long selection at once would make huge logits and attention arrays) and returns the
    /// logits after the last one.
    private static func run(_ m: any LanguageModel, _ ids: [Int], _ cache: [KVCache]) -> MLXArray {
        var last = MLXArray(0)
        // Small pieces: each one's attention scores span the whole context, so they stay small too.
        for start in stride(from: 0, to: ids.count, by: 128) {
            let out = m(MLXArray(Array(ids[start ..< min(start + 128, ids.count)]))[.newAxis], cache: cache)
            last = out[0, -1]
            eval(last); for c in cache { eval(c.innerState()) }
        }
        return last
    }
}
