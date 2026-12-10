import CoreServices
import Foundation

/// `define`: meanings and spelling from the dictionaries built into macOS (Dictionary Services, public API).
/// Synonyms would need the thesaurus, which is reachable only through private API, so they are left out.
enum Define {
    static func run(_ word: String) -> String {
        let w = word.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !w.isEmpty else { return "No word given." }
        let range = CFRange(location: 0, length: (w as NSString).length)
        guard let def = DCSCopyTextDefinition(nil, w as CFString, range)?.takeRetainedValue() as String? else {
            return "\"\(w)\" is not in the Mac's dictionary (check the spelling)."
        }
        return def.count > 1500 ? String(def.prefix(1500)) + "…" : def
    }
}
