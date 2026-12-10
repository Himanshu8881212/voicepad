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

    func load() async throws {
        guard model == nil else { return }
        let custom = ProcessInfo.processInfo.environment["VOICEPAD_ASK_MODEL"].map { URL(fileURLWithPath: $0) }
        guard let dir = custom ?? Bundle.main.url(forResource: "LFM3-1.7B-4bit", withExtension: nil) else {
            throw NSError(domain: "VoicePad", code: 4, userInfo: [NSLocalizedDescriptionKey: "Ask model missing from the app"])
        }
        let model = try await LLMModelFactory.shared.loadContainer(from: dir, using: #huggingFaceTokenizerLoader())
        stops = await model.perform { (_: any LanguageModel, tok: any MLXLMCommon.Tokenizer) in
            // </think> too: with thinking off it only ever starts the answer over (Tests/lfm3-parity.txt).
            Set(["<|im_end|>", "<|endoftext|>", "</think>"].compactMap { tok.convertTokenToId($0) } + [tok.eosTokenId].compactMap { $0 })
        }
        self.model = model
        try await reset()
    }

    /// Frees the weights and the session's cache (memory pressure, or idle with "Keep models ready" off).
    func unload() { model = nil; cache = []; used = 0; Memory.clearCache() }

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
    }

    /// Feeds `prompt` (the end of the user's turn, up to `Chat.reply`), generates the answer greedily,
    /// streaming it through `onText`, then closes the turn in the cache so the next one continues the
    /// conversation.
    func reply(to prompt: String, maxTokens: Int = 768, onText: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        guard let model else { throw NSError(domain: "VoicePad", code: 5, userInfo: [NSLocalizedDescriptionKey: "Ask model not loaded"]) }
        let cache = cache, stops = stops
        let (text, n) = try await model.perform { (m: any LanguageModel, tok: any MLXLMCommon.Tokenizer) -> (String, Int) in
            let ids = tok.encode(text: prompt, addSpecialTokens: false)
            var logits = Self.run(m, ids, cache)
            var out: [Int] = [], det = NaiveStreamingDetokenizer(tokenizer: tok)
            while out.count < maxTokens {
                let t = argMax(logits, axis: -1).item(Int.self)
                if stops.contains(t) { break }
                out.append(t); det.append(token: t)
                if let s = det.next() { onText(s) }
                logits = Self.run(m, [t], cache)
            }
            // The cache holds the prompt and every answer token; close the turn as the template does.
            let end = tok.encode(text: Chat.end, addSpecialTokens: false)
            _ = Self.run(m, end, cache)
            return (tok.decode(tokenIds: out), ids.count + out.count + end.count)
        }
        used += n
        Memory.clearCache()
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Feeds `ids` in pieces (a long selection at once would make a huge logits array) and returns the
    /// logits after the last one.
    private static func run(_ m: any LanguageModel, _ ids: [Int], _ cache: [KVCache]) -> MLXArray {
        var last = MLXArray(0)
        for start in stride(from: 0, to: ids.count, by: 256) {
            let out = m(MLXArray(Array(ids[start ..< min(start + 256, ids.count)]))[.newAxis], cache: cache)
            last = out[0, -1]
            eval(last); for c in cache { eval(c.innerState()) }
        }
        return last
    }
}
