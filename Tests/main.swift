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
    check(t.other() == .none, "typing does not stop hands-free")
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
    check(t.other() == .cancel, "other key while held cancels")
    check(t.release(at: 2) == .none, "release after shortcut does nothing")
    _ = t.press(at: 3); _ = t.release(at: 3.1)
    check(t.other() == .none, "key between taps")
    _ = t.press(at: 3.2)
    check(t.release(at: 3.3) == .cancel, "…breaks the double-tap")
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
check(Polish.accept(raw: "What is the capital of France?", cleaned: "What is the capital of France?\n\nRaw: x") == "What is the capital of France?",
      "stops at the blank line")
check(Polish.accept(raw: "One, milk. Two, eggs.", cleaned: "- Milk\n- Eggs") == "- Milk\n- Eggs", "bullets are not extra words")
check(Polish.accept(raw: "hello", cleaned: "Hello, so I can rename the user ID field to account ID in the API.") == "Hello.",
      "rejects invented text")
check(Polish.accept(raw: "send the report to priya and rahul by friday morning please", cleaned: "Send it.") ==
      "Send the report to priya and rahul by friday morning please.", "rejects dropped text")
check(Polish.accept(raw: "The deadline is Monday. Scratch that. The deadline is Wednesday.", cleaned: "The deadline is Wednesday.") ==
      "The deadline is Wednesday.", "a correction may drop words")
check(Polish.accept(raw: "ok", cleaned: "") == "Ok.", "empty answer falls back")
check(Polish.finished("Hi.\n- a") == nil && Polish.finished("Hi.\n\nRaw") == "Hi.", "answer ends at a blank line")
check(Polish.basic("is it done?") == "Is it done?", "keeps punctuation")
check(Polish.basic("  ") == "", "blank stays blank")
check(Polish.prompt("hi") == "Raw: hi\nClean:", "prompt shape")
check(Polish.examples.hasSuffix("\n\n"), "examples end where the next Raw: starts")
// Clean dictations skip the model; anything it must fix goes to it.
check(!Polish.needsModel("Can you send me the report by Friday?"), "clean text skips the model")
check(Polish.needsModel("Like, can you send it?"), "filler")
check(Polish.needsModel("Send it to John, sorry, Mike."), "correction")
check(!Polish.needsModel("One, apples. Two, pears."), "lists are laid out by rule, not the model")
check(Polish.needsModel("the the build is broken"), "repeat")

// Long dictations split into pieces; corrections stay with what they correct; spoken lists become bullets.
do {
    let p = Polish.pieces("We need to fix onboarding. First, the form is long. Second, uh, email is slow. Sorry, the queue is slow. Third, skip the tutorial. It ships in two weeks. No, actually three weeks. One thing more.")
    check(p == [.init(text: "We need to fix onboarding.", kind: .intro),
                .init(text: "the form is long.", kind: .item),
                .init(text: "uh, email is slow. Sorry, the queue is slow.", kind: .item),
                .init(text: "skip the tutorial.", kind: .item),
                .init(text: "It ships in two weeks. No, actually three weeks.", kind: .prose),
                .init(text: "One thing more.", kind: .prose)], "pieces: \(p)")
    check(Polish.join([("We need to fix onboarding.", .intro), ("the form is long.", .item), ("Email is slow.", .item), ("Ship it.", .prose)])
          == "We need to fix onboarding:\n- The form is long\n- Email is slow\nShip it.", "bullets: \(Polish.join([("We need to fix onboarding.", .intro), ("the form is long.", .item), ("Email is slow.", .item), ("Ship it.", .prose)]))")
    check(Polish.join([("One.", .prose), ("Two.", .prose)]) == "One. Two.", "prose joins with a space")
    check(Polish.pieces("One thing I noticed. It works.").allSatisfy { $0.kind == .prose }, "a lone ordinal is not a list")
    check(Polish.sentences("Pi is 3.14 today. Ok!") == ["Pi is 3.14 today.", "Ok!"], "decimals stay in a sentence")
    check(Polish.dropOrdinal("Second, ah, the queue.") == "ah, the queue.", "drops the ordinal")
}

// Filler sounds go by rule, the words around them stay.
check(Polish.dropFillers("Um, can we, uh, meet on Friday?") == "can we meet on Friday?", "comma pause: \(Polish.dropFillers("Um, can we, uh, meet on Friday?"))")
check(Polish.dropFillers("Um, so the thing is, uh, we need it.") == "so the thing is we need it.", "fillers: \(Polish.dropFillers("Um, so the thing is, uh, we need it."))")
check(Polish.dropFillers("The umbrella, hmm.") == "The umbrella.", "words containing um stay: \(Polish.dropFillers("The umbrella, hmm."))")
check(Polish.dropFillers("Ahh okay") == "okay", "ahh")
// A correction that throws away the context it corrects is refused.
check(Polish.accept(raw: "Also I talked to the design team and they think we can ship in two weeks. No, actually three weeks.",
                    cleaned: "Also we can ship in three weeks.").hasPrefix("Also I talked"), "keeps the context")

// "Scratch that" takes back the previous sentence.
check(Polish.pieces("The deadline is Monday. Scratch that. The deadline is Wednesday.").map(\.text) == ["The deadline is Wednesday."], "scratch that")
check(Polish.pieces("Budget is five. Actually, scratch that, it's fifty.").map(\.text) == ["Budget is five. Actually, scratch that, it's fifty."], "mid-sentence goes to the model")
check(Polish.pieces("Hi there. Scratch that, hello.").map(\.text) == ["Hello."], "rest stays: \(Polish.pieces("Hi there. Scratch that, hello.").map(\.text))")

// Lists inside one sentence.
do {
    let a = Polish.inlineList("I need three things first, milk, second, eggs, third, bread.")
    check(a?.0 == "I need three things" && a?.1 == ["milk", "eggs", "bread"], "inline commas: \(String(describing: a))")
    let b = Polish.inlineList("The plan is first set up the database, second write the API and third build the front end.")
    check(b?.0 == "The plan is" && b?.1 == ["set up the database", "write the API", "build the front end"], "inline: \(String(describing: b))")
    check(Polish.inlineList("One of the two options is first class.") == nil, "not a list")
    check(Polish.inlineList("At first it was slow, then second thoughts.") == nil, "two ordinals without commas")
    check(Polish.join(Polish.pieces("I need three things first, milk, second, eggs, third, bread.").map { ($0.text, $0.kind) })
          == "I need three things:\n- Milk\n- Eggs\n- Bread", "inline list layout")
}

if failures > 0 { print("\(failures) test(s) failed"); exit(1) }
print("  core tests passed")

// An inline list and a multi-sentence list in one dictation both become bullets.
do {
    let p = Polish.pieces("Groceries are first, milk, second, eggs, third, bread. Then the plan. First, call Sam. Second, book the room.")
    check(p.filter { $0.kind == .item }.map(\.text) == ["milk", "eggs", "bread", "call Sam.", "book the room."], "two lists: \(p)")
}

// "What I mean is" keeps only what follows; number words alone don't need the model.
check(Polish.pieces("I want to, um, sorry, what I mean is we need more time.").map(\.text) == ["We need more time."], "what I mean is")
check(Polish.pieces("We need two weeks. What I mean is, three weeks.").map(\.text) == ["Three weeks."], "what I mean is, across sentences")
check(!Polish.needsModel("So I was thinking we should meet tomorrow at three."), "a number is not a correction")
