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

check(Polish.isEmail(bundle: "com.apple.mail", window: ""), "Mail lays out emails")
check(Polish.isEmail(bundle: "com.google.Chrome", window: "Inbox (3) - me@example.com - Gmail"), "Gmail tab")
check(!Polish.isEmail(bundle: "com.tinyspeck.slackmacgap", window: "general"), "Slack does not")

// Ask routing: where the answer goes, from the wording alone.
for (said, selected, want) in [
    ("make this more formal", true, "edit"), ("translate this to English", true, "edit"), ("fix the spelling", true, "edit"),
    ("make it shorter", true, "edit"), ("turn this into a bullet list", true, "edit"), ("make it sound friendlier", true, "edit"),
    ("rewrite this for a five year old", true, "edit"), ("summarize this", true, "ask"), ("what's the revenue growth", true, "ask"),
    ("what does this mean", true, "ask"), ("is this grammatically correct", true, "ask"), ("how many items are in this list", true, "ask"),
    ("reply saying yes but I'll be late", true, "write"), ("write a response declining politely", true, "write"),
    ("draft an answer to this email agreeing to the plan", true, "write"), ("reply to my landlord saying the heating is broken", false, "write"),
    ("write a thank you note to the team", false, "write"), ("what's the difference between affect and effect", false, "ask"),
    ("how do I say thank you in Japanese", false, "ask"), ("write a tweet announcing our launch", false, "write"),
    ("what's 15 percent of 80", false, "ask"), ("tell my boss I'm sick today", false, "write"),
    ("Can you make this shorter?", true, "edit"), ("Could you explain this?", true, "ask"), ("can you tell me what this means", true, "ask"),
    ("Okay, so, um, make it more polite.", true, "edit"), ("translate good morning into French", false, "ask"), ("translate this to German", true, "edit"), ("Please summarize.", true, "ask"), ("Can this be shorter?", true, "ask"),
] { check(Ask.intent(said, selected: selected).rawValue == want, "intent: \(said) → \(want), got \(Ask.intent(said, selected: selected))") }
let d = Date(timeIntervalSince1970: 1_797_000_000)
check(Ask.prompt("Fix the spelling ", selection: "Teh cat", intent: .edit) == "Fix the spelling:\n\nTeh cat", "edit prompt")
check(Ask.history(.init(user: "Hi", answer: "Hello")) == "<|im_start|>user\nHi<|im_end|>\n<|im_start|>assistant\n<think></think>Hello<|im_end|>\n", "history turn as the template renders it")
check(Ask.rebuild(summary: "", recent: []) == Chat.bos, "empty session")
check(Ask.rebuild(summary: "- budget 4k", recent: []).contains("Notes from earlier in this conversation:\n- budget 4k"), "summary leads a rebuilt session")
check(Ask.budget == 91_750, "35% of the context")
check(Ask.prompt("what's this", selection: "", intent: .ask, today: d).contains("(Answer briefly. Today is \(Ask.day(d))."), "ask prompt carries the date")
check(Ask.prompt("what's this", selection: "", intent: .ask).contains("🌐"), "web off: point to web lookups instead of guessing")
check(!Ask.prompt("what's this", selection: "", intent: .ask, web: true).contains("🌐"), "web on: no such note")
check(Ask.prompt("what's 2 + 2", selection: "", intent: .ask, tools: true) == "what's 2 + 2", "with tools the request goes in bare")
check(Ask.clip(String(repeating: "a", count: 100), max: 40).contains("60 characters cut"), "long selection keeps start and end")

// calc: exact arithmetic; malformed input is an error, never a crash.
func calc(_ s: String, _ rates: Calc.Rates? = nil) -> String { (try? Calc.run(s, rates: rates).text) ?? "error" }
check(calc("2 + 3 * 4") == "14", "precedence")
check(calc("(2 + 3) * 4") == "20", "parentheses")
check(calc("-3^2") == "-9" || calc("-3^2") == "9", "unary minus parses")
check(calc("2^10") == "1,024", "power")
check(calc("15% of 80") == "12", "x% of y")
check(calc("1,250,000 / 4") == "312,500", "thousands separators")
check(calc("3.5k * 2") == "7,000", "k suffix")
check(calc("2 lakh + 1 crore") == "10,200,000", "lakh and crore")
check(calc("1.5bn / 3") == "500,000,000", "bn suffix")
check(calc("0.1 + 0.2") == "0.3", "decimals print cleanly")
check(calc("10 / 4") == "2.5", "division")
for bad in ["5 / ", "2 ++ 3 )", "", "abc", "(1 + 2", "1 / 0"] { check(calc(bad) == "error", "malformed: \(bad)") }
check(calc("2 ++ 3") == "5", "unary plus")
check(calc("5 km in miles").hasPrefix("5 km = 3.10"), "length")
check(calc("100 f to c").contains("37.77"), "temperature")
check(calc("2 GB in MB").contains("= 2,000 mb"), "data size")
check(calc("3 hours in minutes").contains("= 180 minutes"), "time")
check(calc("5 kg in lb").contains("= 11.02"), "mass")
check(calc("5 kg in miles") == "error", "incompatible units")
check(calc("100 usd in eur") == "error", "currency needs rates")
let ecb = Calc.parseECB("<Cube time='2026-12-09'><Cube currency='USD' rate='1.0500'/><Cube currency='INR' rate='90.00'/></Cube>")
check(ecb?.date == "2026-12-09" && ecb?.perEuro["USD"] == 1.05, "ECB XML")
check(calc("105 usd in inr", ecb).hasPrefix("105 USD = 9,000 INR"), "currency through the euro: \(calc("105 usd in inr", ecb))")

// now: date arithmetic through Calendar.
var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
let t0 = try! Now.parse("2026-12-10", now: Date(), cal)
check((try? Now.run(op: "weekday", date: "2026-12-10", calendar: cal)) == "Thursday 10 December 2026", "weekday")
check((try? Now.run(op: "add", date: "2026-12-10", days: 30, calendar: cal)) == "Saturday 9 January 2027", "add days")
check((try? Now.run(op: "days_between", date: "2026-12-10", other: "2026-12-25", calendar: cal))?.hasPrefix("15 days") == true, "days between")
check((try? Now.run(op: "weekday", date: "tomorrow", now: t0, calendar: cal)) == "Friday 11 December 2026", "tomorrow")
check((try? Now.run(op: "weekday", date: "next blue moon", calendar: cal)) == nil, "unreadable date is an error")
check(Now.describe(t0, zone: cal.timeZone).contains("Europe/Berlin, UTC+01:00"), "time zone")

// Tools: LFM3's call format, and which tools a request is offered.
let callText = "Let me work that out.<tool_call>\n<function=calc>\n<parameter=expression>\n17.5% of 2340\n</parameter>\n</function>\n</tool_call>"
check(Tools.calls(in: callText) == [Tools.Call(name: "calc", args: ["expression": "17.5% of 2340"])], "parses a call")
check(Tools.calls(in: "<tool_call>\n<function=now>\n<parameter=op>\nadd\n</parameter>\n<parameter=days>\n30\n</parameter>\n</function>\n</tool_call>").first?.args == ["op": "add", "days": "30"], "two parameters")
check(Tools.calls(in: "Canberra.").isEmpty, "no call")
check(Tools.strip(callText) == "Let me work that out.", "call markup removed")
check(Tools.response(["12"]) == "<|im_start|>tool\n<tool_response>\n12\n</tool_response><|im_end|>\n", "tool turn as the template writes it")
check(Tools.system([Tools.calc]).hasPrefix("<|im_start|>system\n<tools>\n{\"name\": \"calc\""), "tools in the system turn")
func offered(_ q: String, web: Bool = false, sel: String = "") -> [String] {
    Tools.offer(q, selection: sel, web: web, today: "Thursday, 10 December 2026").compactMap { $0.firstMatch(of: try! Regex(#""name": "(\w+)""#))?[1].substring.map(String.init) }
}
check(offered("what's 17.5% of 2,340") == ["calc"], "maths gets calc")
check(offered("how many days until Christmas") == ["calc", "now"], "dates get now")
check(offered("what is the capital of Peru").isEmpty, "a plain question gets no tools: \(offered("what is the capital of Peru"))")
check(offered("what is the capital of Peru", web: true) == ["web_search", "fetch_page"], "with the web on, the web")
check(offered("what does this mean", web: true, sel: "x").contains("define"), "meaning gets define")
check(!offered("what does this mean", sel: "Ceci n'est pas une pipe.").contains("define"), "a sentence isn't looked up in the dictionary")
check(offered("what's 100 US dollars in euros", web: true) == ["calc"], "currency goes to calc, not the web")
check(!offered("what does this mean", web: true, sel: "x").contains("web_search"), "a question about the selection stays off the web")
check(offered("translate this to French", sel: "Hello") == ["translate"], "translate")
check(Tools.compact(.init(name: "web_search", args: ["query": "q"]), String(repeating: "x", count: 1000)).count < 340, "tool results stored compactly")

// Web: parsing, tested on saved shapes of each service's answer.
let ddg = #"<div class="result"><a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fa&amp;rut=x">Example <b>A</b></a><a class="result__snippet" href="x">First &amp; best</a></div>"#
    + #"<a rel="nofollow" class="result__a" href="https://duckduckgo.com/y.js?ad=1">Ad</a>"#
check(Web.parseDuckDuckGo(ddg) == [Web.Result(title: "Example A", url: "https://example.com/a", snippet: "First & best")], "DuckDuckGo results, ads skipped: \(Web.parseDuckDuckGo(ddg))")
check(Web.parseDuckDuckGo("<html>rate limited</html>").isEmpty, "DuckDuckGo error page")
let wiki = #"{"pages":[{"key":"Lima","title":"Lima","excerpt":"<span class=\"searchmatch\">Lima</span> is the capital","description":"Capital of Peru"}]}"#
check(Web.parseWikipedia(wiki) == [Web.Result(title: "Lima", url: "https://en.wikipedia.org/wiki/Lima", snippet: "Capital of Peru. Lima is the capital")], "Wikipedia")
check(Web.parseJSON(#"{"results":[{"url":"https://a.org","title":"A","description":"d"},{"url":"ftp://b"}]}"#, list: "results", title: "title", url: "url", snippet: "description").count == 1, "Marginalia/SearXNG JSON")
let a1 = Web.Result(title: "A", url: "https://www.a.org/", snippet: ""), b1 = Web.Result(title: "B", url: "https://b.org", snippet: "")
check(Web.merge([[a1, b1], [Web.Result(title: "A2", url: "http://a.org", snippet: "")]]).map(\.title) == ["A", "B"], "merged without duplicate URLs")
let page = "<html><head><style>x{}</style><script>evil()</script></head><body><nav>Menu</nav><article><h1>Title</h1><p>One &amp; two.</p><p>Three&#33;</p></article><footer>©</footer></body></html>"
check(Web.text(page) == "Title\nOne & two.\nThree!", "readable page text: \(Web.text(page).debugDescription)")

// Meeting notes: LFM3's tagged lines → notes, entity pages and the fixed ontology.
do {
    let reply = """
    # Meeting Notes
    # Pricing review
    ## Summary
    The team agreed on new pricing.
    ## Key points
    - **Enterprise tier** is underpriced
    ## Decisions
    1. Raise the Pro plan to 20 dollars
    ## Actions
    - Rahul: send the new price sheet to Priya
    ## People
    - Rahul (Speaker 2)
    - Me
    - Speaker 2 (mentioned as looking at numbers)
    * Priya
    ## Topics
    - Pro plan
    - pro plan (again)
    ## Links
    - subject | relation | object
    - Rahul | owns | Pro plan
    - Priya | approved | Pro plan
    ---
    *Note: links follow the format.*
    """
    let e = Notes.parse(reply)
    check(e.title == "Pricing review" && e.summary == "The team agreed on new pricing.", "title and summary")
    check(e.points == ["Enterprise tier is underpriced"] && e.decisions == ["Raise the Pro plan to 20 dollars"], "bullets, numbering, bold: \(e.points)")
    check(e.people == ["Rahul", "Priya"], "asides and speaker labels go: \(e.people)")
    check(e.topics == ["Pro plan"], "topics deduplicated: \(e.topics)")
    check(e.actions.count == 1 && e.actions[0].who == "Rahul", "action owner")
    check(e.links == [Notes.Link(from: "Rahul", relation: "owns", to: "Pro plan"), Notes.Link(from: "Priya", relation: "mentions", to: "Pro plan"),
                      Notes.Link(from: "Rahul", relation: "owns", to: "send the new price sheet to Priya")],
          "unknown relations become mentions, format echo dropped, action owners own: \(e.links)")
    let files = Notes.meetingFiles(e, folder: "2026-12-13 1530 Pricing review", when: "Dec 13", speakers: ["Me", "Them"])
    check(files["summary.md"]?.contains("[[Rahul]] · [[Priya]]") == true, "summary links people")
    check(files["actions.md"]?.contains("- [ ] **[[Rahul]]**: send the new price sheet to [[Priya]]") == true, "actions link: \(files["actions.md"] ?? "")")
    check(files["graph.md"]?.contains("[[Rahul]] → owns → [[Pro plan]]") == true, "graph")
    var page = Notes.entityPage(nil, entity: "Rahul", kind: "Person", folder: "2026-12-13 1530 Pricing review", title: e.title, e)
    check(page.hasPrefix("# Rahul\n") && page.contains("## [[2026-12-13 1530 Pricing review/notes/summary|Pricing review]]")
          && page.contains("→ owns →"), "entity page: \(page)")
    page = Notes.entityPage(page, entity: "Rahul", kind: "Person", folder: "2026-12-13 1530 Pricing review", title: e.title, e)
    check(page.components(separatedBy: "## [[2026-12-13 1530").count == 2, "reprocessing replaces the meeting's section")
    page = Notes.entityPage(page, entity: "Rahul", kind: "Person", folder: "2026-12-14 0900 Launch", title: "Launch", Notes.Extract())
    check(page.components(separatedBy: "\n## [[").count == 3 && page.hasSuffix("- Came up.\n"), "next meeting appends")
    var l = e
    Notes.parseLinks("- **Priya** | Decided | pro plan\nRahul | owns | the moon\nRahul | likes | Priya\nPro plan | blocks | Pro plan", into: &l)
    check(l.links.suffix(2) == [Notes.Link(from: "Priya", relation: "decided", to: "Pro plan"), Notes.Link(from: "Rahul", relation: "mentions", to: "Priya")],
          "graph links between known names only: \(l.links)")
    check(Notes.linkPrompt(Notes.Extract()) == nil, "no graph pass without two names")
    // Answers are cut where the list ends, and checked against what was said.
    check(Notes.bullets("- Rahul\n- Priya  \n\nActually, only names:\n- Me") == ["Rahul", "Priya"], "a list stops at the first comment")
    check(Notes.bullets("- No explicit decisions were made.\n- The talk was about cars.").isEmpty && Notes.bullets("- None").isEmpty, "none is an empty list")
    check(Notes.bullets("- 4 of 20 are bad\n- No price change\n- [Name]: do it\n- No other decisions were made.") == ["4 of 20 are bad", "No price change"], "placeholders and closing remarks go")
    check(Notes.parse("# Key points\n- 4 of 20 are bad\n2. Two").points == ["4 of 20 are bad", "Two"], "numbering goes, counts stay")
    check(!Notes.listEnded("Rahul\n- Pri") && !Notes.listEnded("Rahul\n") && Notes.listEnded("Rahul\nActually"), "streaming stops past the list")
    var m = Notes.assemble(["They met.", "\"Gearbox plan\"", "- The gearbox waits for Meera", "- Meera will inspect the gearbox\n- Me: write to the customer\n- Me: write to the customer\n- The van is blocked",
                            "- Meera will inspect it\n- Keep the date", "- Meera\n- Me\n- The customer\n- Anna", "- Gearbox"], transcript: "Me: Meera checks the gearbox for the customer.")
    check(m.title == "Gearbox plan" && m.people == ["Meera"] && m.decisions == ["Keep the date"], "people were named, tasks aren't decisions: \(m)")
    check(m.actions.map(\.who) == ["Meera", "Me"] && m.actions[0].what == "inspect the gearbox", "owners: \(m.actions)")
    Notes.joinMentions(&m)
    check(m.links.contains(.init(from: "Meera", relation: "mentions", to: "Gearbox")), "names in one fact are joined: \(m.links)")
    check(Notes.name("Q3/Q4: plan?") == "Q3Q4 plan", "file-safe names")
}

// The Meetings window reads the files back: list, links and graph.
do {
    let root = FileManager.default.temporaryDirectory.appending(path: "vault-\(UUID().uuidString)"), v = Vault(root: root)
    defer { try? FileManager.default.removeItem(at: root) }
    func put(_ path: String, _ text: String) {
        let f = root.appending(path: path)
        try! FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.write(to: f, atomically: true, encoding: .utf8)
    }
    check(v.meetings().isEmpty && v.graph().nodes.isEmpty, "no folder yet")
    var e = Notes.Extract(); e.title = "Pricing review"; e.summary = "Rahul raised the Pro plan."
    e.people = ["Rahul", "Priya"]; e.topics = ["Pro plan"]; e.decisions = ["Pro plan goes to 20"]; e.actions = [("Rahul", "send the sheet to Priya")]
    e.links = [.init(from: "Rahul", relation: "owns", to: "Pro plan"), .init(from: "Rahul", relation: "owns", to: "send the sheet to Priya")]
    let a = "2026-12-13 1530 Pricing review"
    for (f, t) in Notes.meetingFiles(e, folder: a, when: "Dec 13", speakers: ["Me"]) { put("\(a)/notes/\(f)", t) }
    for n in e.people { put("People/\(n).md", "# \(n)") }
    put("Topics/Pro plan.md", "# Pro plan"); put("2026-12-14 0900/transcripts/transcript.md", "# Live"); put("Ontology.md", "x")
    check(v.meetings().map(\.title) == ["Meeting", "Pricing review"] && v.meetings().map(\.hasNotes) == [false, true], "newest first: \(v.meetings())")
    check(v.resolve("Rahul") == "People/Rahul" && v.resolve("Pro plan") == "Topics/Pro plan" && v.resolve("\(a)/notes/summary") != nil, "links resolve")
    check(v.resolve("../x") == nil && v.resolve("/etc/hosts") == nil && v.resolve("Nobody") == nil, "links stay in the vault")
    let g = v.graph(a)
    check(g.nodes.count == 4 && g.edges.filter { $0.relation == "owns" } == [.init(from: "People/Rahul", to: "Topics/Pro plan", relation: "owns")],
          "graph: the meeting, its people and topics, named relations, no tasks as nodes: \(g)")
    check(g == v.graph(), "one meeting with notes: the whole graph is its graph")
    let at = Vault.layout(g)
    check(at.count == 4 && at.values.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) } && Set(at.values.map { "\($0)" }).count == 4, "layout in view: \(at)")
    let page = v.notes(a) ?? ""
    check(page.contains("## Decisions") && page.contains("- [ ] **[[Rahul]]**") && !page.contains("|Transcript]]"), "notes as one page: \(page)")
    // Folders: a meeting moves with its links, and an empty folder goes.
    put("People/Rahul.md", "# Rahul\n\n## [[\(a)/notes/summary|Pricing review]]\n")
    let moved = try! v.move(v.meetings()[1], to: "Client X")
    check(moved == "Client X/\(a)" && v.meetings().map(\.group) == [nil, "Client X"] && v.meetings()[1].title == "Pricing review", "in a folder: \(v.meetings())")
    check(Vault.links(v.read("People/Rahul.md")!).allSatisfy { v.resolve($0) != nil } && Vault.links(v.read("\(moved)/notes/summary.md")!).contains("\(moved)/notes/decisions"), "links follow")
    check(v.graph().nodes.count == 4 && v.notes(moved) == page, "same graph and notes from a folder")
    check((try? v.move(v.meetings()[1], to: "../out")) == nil && Vault.group("People") == nil && Vault.group("2026-12-13 1530") == nil && Vault.group(" A/B ") == "AB", "safe folder names")
    check(try! v.move(v.meetings()[1], to: nil) == a && !FileManager.default.fileExists(atPath: root.appending(path: "Client X").path), "out again, the empty folder is gone")
    check(Vault.links(v.read("People/Rahul.md")!) == ["\(a)/notes/summary"], "links back")
    // Deleting: the meeting leaves the pages it was on; a page with nothing else goes, one with the user's own words stays.
    let b = "2026-12-15 1000 Second"
    put("\(b)/notes/summary.md", "# Second")
    for (n, kind) in [("People/Rahul", "Person"), ("People/Priya", "Person"), ("Topics/Pro plan", "Topic")] {
        put("\(n).md", Notes.entityPage(nil, entity: String(n.split(separator: "/")[1]), kind: kind, folder: a, title: e.title, e))
    }
    put("People/Rahul.md", Notes.entityPage(v.read("People/Rahul.md"), entity: "Rahul", kind: "Person", folder: b, title: "Second", e))
    put("Topics/Pro plan.md", v.read("Topics/Pro plan.md")!.replacingOccurrences(of: "\n\n## ", with: "\n\nMy own line.\n\n## "))
    let inX = try! v.move(v.meetings().first { $0.folder == a }!, to: "X")
    try! v.delete(v.meetings().first { $0.folder == inX }!) { try FileManager.default.removeItem(at: $0) }
    check(v.meetings().map(\.folder) == [b, "2026-12-14 0900"] && !FileManager.default.fileExists(atPath: root.appending(path: "X").path), "deleted, with its empty folder: \(v.meetings())")
    check(v.read("People/Priya.md") == nil && Vault.links(v.read("People/Rahul.md")!).first == "\(b)/notes/summary" && !v.read("People/Rahul.md")!.contains(a), "pages forget it: \(v.read("People/Rahul.md") ?? "")")
    check(v.read("Topics/Pro plan.md")?.contains("My own line.") == true && !v.read("Topics/Pro plan.md")!.contains(a), "the user's words stay")
    check(Notes.bare("# Priya\n\nPerson. Every meeting it came up in, newest last.\n") && !Notes.bare("# Priya\n\nMet her in Pune.\n"), "a page from 0.3.0 is empty too")
    check(Vault.markdown("see [[A/b c|B]] and [[Rahul]].") == "see [B](voicepad-note:A%2Fb%20c) and [Rahul](voicepad-note:Rahul).", "wikilinks: \(Vault.markdown("see [[A/b c|B]] and [[Rahul]]."))")
}

if failures > 0 { print("\(failures) test(s) failed"); exit(1) }
print("  core tests passed")
