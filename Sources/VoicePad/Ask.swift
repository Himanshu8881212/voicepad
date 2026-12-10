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
