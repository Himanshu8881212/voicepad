import Foundation
import MLX
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

/// Grammar and punctuation clean-up with Liquid's LFM2.5-1.2B base model (4-bit) on the GPU through MLX.
/// The example prompt is run through the model once at load; each dictation starts from a copy of that
/// KV cache, so it costs only its own tokens (~0.1–0.2 s on an M3).
actor Cleaner {
    private var model: ModelContainer?
    private var prefix: [KVCache] = []

    func load() async throws {
        // VOICEPAD_LFM=<model dir> swaps the model, for comparing candidates with --clean.
        let custom = ProcessInfo.processInfo.environment["VOICEPAD_LFM"].map { URL(fileURLWithPath: $0) }
        guard let dir = custom ?? Bundle.main.url(forResource: "LFM2.5-1.2B-Base-4bit", withExtension: nil) else {
            throw NSError(domain: "VoicePad", code: 3, userInfo: [NSLocalizedDescriptionKey: "Language model missing from the app"])
        }
        Memory.cacheLimit = 64 << 20     // the GPU buffer pool; the weights themselves stay resident
        let model = try await LLMModelFactory.shared.loadContainer(from: dir, using: #huggingFaceTokenizerLoader())
        prefix = try await model.perform { (m: any LanguageModel, tok: any MLXLMCommon.Tokenizer) in
            let cache = try m.newCache(parameters: nil)
            let out = m(MLXArray(tok.encode(text: Polish.examples, addSpecialTokens: true))[.newAxis], cache: cache)
            eval(out); for c in cache { eval(c.innerState()) }
            return cache
        }
        self.model = model
        _ = try await clean("warm up the kernels")
    }

    /// The GPU clocks down when idle; one token while the user is still talking wakes it.
    func warmUp() async { _ = try? await clean("Hi") }

    /// The whole dictation: only the pieces that need it go through the model.
    func polish(_ raw: String) async throws -> String {
        // A time budget, so a long dictation can never hang: past it, the rest is typed as Phonon heard it.
        let deadline = Date().addingTimeInterval(2.5)
        var parts: [(String, Polish.Kind)] = []
        for p in Polish.pieces(raw) {
            let piece = Polish.dropFillers(p.text)
            let text = Polish.needsModel(piece) && Date() < deadline ? try await clean(piece) : Polish.basic(piece)
            parts.append((text, p.kind))
        }
        return Polish.join(parts)
    }

    func clean(_ raw: String) async throws -> String {
        guard let model else { return Polish.basic(raw) }
        let prefix = prefix
        let line = try await model.perform { (m: any LanguageModel, tok: any MLXLMCommon.Tokenizer) in
            let ids = tok.encode(text: Polish.prompt(raw), addSpecialTokens: false)
            let it = try TokenIterator(input: LMInput(tokens: MLXArray(ids)), model: m, cache: prefix.map { $0.copy() },
                                       parameters: .init(maxTokens: ids.count + 16, temperature: 0))   // never much longer than what was said
            var out: [Int] = [], text = ""
            for t in it {                       // stop as soon as the answer is complete (a blank line follows it)
                if t == tok.eosTokenId { break }
                out.append(t); text = tok.decode(tokenIds: out)
                if let done = Polish.finished(text) { return done }
            }
            return text
        }
        return Polish.accept(raw: raw, cleaned: line)
    }
}
