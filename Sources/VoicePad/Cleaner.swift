import Foundation
import MLX
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

/// Clean-up with Superwhisper's S1-mini (0.6B, 4-bit) on the GPU through MLX. Its fixed prompt is run
/// through the model once at load; each chunk starts from a copy of that KV cache, so it costs only its
/// own tokens (~0.1 s on an M3).
actor Cleaner {
    private var model: ModelContainer?
    private var prefix: [KVCache] = []
    private var prefixStyle = Polish.Style()
    private var stops: Set<Int> = []

    func load() async throws {
        guard model == nil else { return }
        // VOICEPAD_MODEL=<model dir> swaps the model, for comparing builds with --clean.
        let custom = ProcessInfo.processInfo.environment["VOICEPAD_MODEL"].map { URL(fileURLWithPath: $0) }
        guard let dir = custom ?? Bundle.main.url(forResource: "S1-mini-4bit", withExtension: nil) else {
            throw NSError(domain: "VoicePad", code: 3, userInfo: [NSLocalizedDescriptionKey: "Clean-up model missing from the app"])
        }
        Memory.cacheLimit = 64 << 20     // the GPU buffer pool; the weights themselves stay resident
        let model = try await LLMModelFactory.shared.loadContainer(from: dir, using: #huggingFaceTokenizerLoader())
        stops = await model.perform { (_: any LanguageModel, tok: any MLXLMCommon.Tokenizer) in
            Set(["<|im_end|>", "<|endoftext|>"].compactMap { tok.convertTokenToId($0) } + [tok.eosTokenId].compactMap { $0 })
        }
        self.model = model
        try await prefill(prefixStyle)
        _ = try await clean("warm up the kernels")
    }

    /// Frees the model under memory pressure; until it is loaded again, dictation is typed as Phonon heard it.
    func unload() { model = nil; prefix = []; Memory.clearCache() }

    /// Runs the fixed prompt for `style` through the model once; dictations start from a copy of the result.
    private func prefill(_ style: Polish.Style) async throws {
        guard let model else { return }
        prefix = try await model.perform { (m: any LanguageModel, tok: any MLXLMCommon.Tokenizer) in
            let cache = try m.newCache(parameters: nil)
            let out = m(MLXArray(tok.encode(text: Polish.head(style), addSpecialTokens: false))[.newAxis], cache: cache)
            eval(out); for c in cache { eval(c.innerState()) }
            return cache
        }
        prefixStyle = style
    }

    /// The GPU clocks down when idle; a tiny run while the user is still talking wakes it.
    func warmUp() async { _ = try? await clean("hi") }

    /// The whole dictation, in chunks of whole sentences.
    func polish(_ raw: String, style: Polish.Style = .init()) async throws -> String {
        guard Polish.isEnglish(raw) else { return Polish.basic(raw) }
        if style != prefixStyle { try await prefill(style) }        // the menu changed: ~50 ms, once
        // A time budget, so a long dictation can never hang: past it, the rest is typed as Phonon heard it.
        let deadline = Date().addingTimeInterval(2.5)
        var parts: [String] = []
        for chunk in Polish.chunks(raw, words: style.email ? 400 : 60) {     // an email is laid out as a whole
            parts.append(Date() < deadline ? try await clean(chunk) : Polish.basic(chunk))
        }
        return Polish.join(parts)
    }

    func clean(_ raw: String) async throws -> String {
        guard let model else { return Polish.basic(raw) }
        let prefix = prefix, stops = stops
        let text = try await model.perform { (m: any LanguageModel, tok: any MLXLMCommon.Tokenizer) in
            let ids = tok.encode(text: Polish.tail(raw), addSpecialTokens: false)
            let budget = Int(Double(tok.encode(text: raw, addSpecialTokens: false).count) * 1.3) + 32   // the model card's ceiling
            let it = try TokenIterator(input: LMInput(tokens: MLXArray(ids)), model: m, cache: prefix.map { $0.copy() },
                                       parameters: .init(maxTokens: budget, temperature: 0))
            var out: [Int] = []
            for t in it { if stops.contains(t) { break }; out.append(t) }
            return tok.decode(tokenIds: out)
        }
        return Polish.accept(raw: raw, cleaned: text)
    }
}
