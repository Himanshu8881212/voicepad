// Built and run by build.command with the pure core: swiftc Trigger.swift Polish.swift main.swift (top-level code needs the name main.swift)
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}

// Push-to-talk: a long hold records and finishes on release.
do {
    var t = Trigger()
    check(t.press(at: 0) == .start, "hold starts")
    check(t.recording, "recording while held")
    check(t.release(at: 1.2) == .finish, "hold release finishes")
    check(!t.recording, "idle after")
}
// A lone short tap throws its audio away.
do {
    var t = Trigger()
    _ = t.press(at: 0)
    check(t.release(at: 0.1) == .cancel, "short tap cancels")
    check(!t.recording, "not recording after tap")
}
// Double-tap: hands-free until the next press, which finishes.
do {
    var t = Trigger()
    _ = t.press(at: 0); _ = t.release(at: 0.1)
    check(t.press(at: 0.3) == .start, "second tap starts")
    check(t.release(at: 0.4) == .none, "second release keeps recording")
    check(t.handsFree && t.recording, "hands-free")
    check(t.other(at: 0, click: false) == .none, "typing does not stop hands-free")
    check(t.press(at: 5) == .finish, "next press finishes")
    check(t.release(at: 5.1) == .none, "its release is ignored")
    check(!t.recording, "idle after hands-free")
}
// Two taps too far apart are two ignored taps.
do {
    var t = Trigger()
    _ = t.press(at: 0); _ = t.release(at: 0.1)
    _ = t.press(at: 1.0)
    check(t.release(at: 1.1) == .cancel, "slow second tap is a lone tap")
}
// Second press of a double-tap held long: push-to-talk.
do {
    var t = Trigger()
    _ = t.press(at: 0); _ = t.release(at: 0.1); _ = t.press(at: 0.3)
    check(t.release(at: 2) == .finish, "tap then hold finishes on release")
}
// Shortcuts using the trigger (⌃C, ⌥-click) never dictate.
do {
    var t = Trigger()
    _ = t.press(at: 0)
    check(t.other(at: 0, click: false) == .cancel, "other key while held cancels")
    check(t.release(at: 2) == .none, "release after shortcut does nothing")
    _ = t.press(at: 3); _ = t.release(at: 3.1)
    check(t.other(at: 0, click: false) == .none, "key between taps")
    _ = t.press(at: 3.2)
    check(t.release(at: 3.3) == .cancel, "…breaks the double-tap")
}
// Once a hold is clearly a dictation, clicking into another window doesn't stop it; a key still does.
do {
    var t = Trigger()
    _ = t.press(at: 0)
    check(t.other(at: 0.5, click: true) == .none && t.recording, "click mid-dictation keeps recording")
    check(t.other(at: 0.6, click: false) == .cancel, "a key mid-hold is a shortcut")
    _ = t.press(at: 1)
    check(t.other(at: 1.1, click: true) == .cancel, "an early click is ⌃-click / ⌥-click")
}
// Escape cancels any recording.
do {
    var t = Trigger()
    check(t.escape() == .none, "escape when idle")
    _ = t.press(at: 0); _ = t.release(at: 0.1); _ = t.press(at: 0.2); _ = t.release(at: 0.3)
    check(t.escape() == .cancel, "escape cancels hands-free")
    check(!t.recording, "idle after escape")
}
// Every trigger key has its own key code and flag bit.
check(Set(TriggerKey.allCases.map(\.keyCode)).count == TriggerKey.allCases.count, "unique key codes")
check(Set(TriggerKey.allCases.map(\.mask)).count == TriggerKey.allCases.count, "unique masks")

// The model's answer is used only when it is a plausible clean-up.
check(Polish.accept(raw: "Um, hello there.", cleaned: " Hello there.") == "Hello there.", "accepts a clean-up")
check(Polish.accept(raw: "One, milk. Two, eggs. Three, bread.", cleaned: "1. Milk\n2. Eggs\n3. Bread") == "- Milk\n- Eggs\n- Bread", "numbered items become bullets")
check(Polish.accept(raw: "hello", cleaned: "Hello, so I can rename the user ID field to account ID in the API.") == "Hello.", "rejects invented text")
check(Polish.accept(raw: "send the report to priya and rahul by friday morning please", cleaned: "Send it.") ==
      "Send the report to priya and rahul by friday morning please.", "rejects dropped text")
check(Polish.accept(raw: "The deadline is Monday. Scratch that. The deadline is Wednesday.", cleaned: "The deadline is Wednesday.") ==
      "The deadline is Wednesday.", "a correction may drop words")
check(Polish.accept(raw: "Um.", cleaned: "") == "", "filler alone types nothing")
check(Polish.accept(raw: "please send the whole report", cleaned: "") == "Please send the whole report.", "empty answer to real words falls back")
check(Polish.basic("is it done?") == "Is it done?", "keeps punctuation")
check(Polish.basic("  ") == "", "blank stays blank")

// S1-mini's input: the exact trained prompt, then the transcript lowercased and unpunctuated.
check(Polish.head(.init()).hasPrefix("<|im_start|>system\nYou are a text normalizer") &&
      Polish.head(.init()).hasSuffix("<|im_start|>user\n[Styling: semi-formal] [Structure: lists] [Context: general]\n"), "prompt head")
check(Polish.Style(styling: "formal", lists: false, email: true).control == "[Styling: formal] [Structure: prose] [Context: email]", "control line")
check(Polish.Style(styling: "shouty").control.hasPrefix("[Styling: semi-formal]"), "only trained values are sent")
check(Polish.tail("Hi, there. Sorry, Bob.") == "Hi, there Sorry, Bob<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n", "tail: \(Polish.tail("Hi, there. Sorry, Bob."))")
check(Polish.asr("Pi is 3.14, OK?") == "Pi is 3.14, OK", "decimals and commas survive")

// Long dictations go in sentence chunks; lists stay on their own lines when joined.
do {
    let long = Array(repeating: "This sentence has exactly six words.", count: 20).joined(separator: " ")
    let c = Polish.chunks(long)
    check(c.count == 2 && c.allSatisfy { Polish.tokens($0).count <= 60 }, "chunks: \(c.map { Polish.tokens($0).count })")
    check(Polish.chunks("Short one. Two.") == ["Short one. Two."], "short stays whole")
    check(Polish.sentences("Pi is 3.14 today. Ok!") == ["Pi is 3.14 today.", "Ok!"], "decimals stay in a sentence")
    check(Polish.join(["One.", "Two."]) == "One. Two.", "prose joins with a space")
    check(Polish.join(["Buy:\n- Milk\n- Eggs", "Then go."]) == "Buy:\n- Milk\n- Eggs\n\nThen go.", "a list keeps its lines")
}

// Other languages are typed as heard (S1-mini v1 is English only).
check(Polish.isEnglish("Can you send me the report by Friday?"), "english")
check(!Polish.isEnglish("Kannst du mir bitte den Bericht bis Freitag schicken?"), "german")
check(!Polish.isEnglish("Peux-tu m'envoyer le rapport avant vendredi s'il te plaît?"), "french")
check(Polish.isEnglish("Okay thanks"), "short text gets the benefit of the doubt")

// LFM3's chat format, thinking off: byte-identical to its chat_template.jinja (Tests/lfm3-parity.txt).
check(Chat.bos + Chat.user(" Hi \n") + Chat.reply == "<|startoftext|><|im_start|>user\nHi<|im_end|>\n<|im_start|>assistant\n<think></think>", "chat turn")
check(Chat.system("Be brief.") == "<|im_start|>system\nBe brief.<|im_end|>\n", "system turn")

if failures > 0 { print("\(failures) test(s) failed"); exit(1) }
print("  core tests passed")
