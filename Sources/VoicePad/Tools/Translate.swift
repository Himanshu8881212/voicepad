import Foundation
import NaturalLanguage
import Translation

/// `translate`: Apple's on-device translation. `TranslationSession(installedSource:target:)` (macOS 26) works
/// outside SwiftUI and never downloads anything: a missing language pack is reported, not fetched.
enum Translate {
    static func run(_ text: String, to target: String) async -> String {
        guard let to = language(target) else { return "Unknown language \"\(target)\"." }
        let rec = NLLanguageRecognizer(); rec.processString(text)
        guard let detected = rec.dominantLanguage else { return "Couldn't tell which language the text is in." }
        let from = Locale.Language(identifier: detected.rawValue)
        let name = { (l: Locale.Language) in Locale(identifier: "en").localizedString(forLanguageCode: l.languageCode?.identifier ?? "") ?? "that language" }
        switch await LanguageAvailability().status(from: from, to: to) {
        case .installed:
            do { return try await TranslationSession(installedSource: from, target: to).translate(text).targetText }
            catch { return "Translation failed: \(error.localizedDescription)" }
        case .supported:
            return "Apple's \(name(from)) → \(name(to)) language pack isn't on this Mac, so translate it yourself, and add one short line saying the pack can be downloaded in System Settings → General → Language & Region → Translation Languages for better translations."
        default:
            return "Apple's translation doesn't support \(name(from)) to \(name(to))."
        }
    }

    /// "French", "fr" or "français" → fr.
    static func language(_ s: String) -> Locale.Language? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let en = Locale(identifier: "en")
        for code in Locale.LanguageCode.isoLanguageCodes {
            let id = code.identifier
            if id == t || en.localizedString(forLanguageCode: id)?.lowercased() == t
                || Locale(identifier: id).localizedString(forLanguageCode: id)?.lowercased() == t { return Locale.Language(identifier: id) }
        }
        if t == "mandarin" || t == "chinese" { return Locale.Language(identifier: "zh-Hans") }
        return nil
    }
}
