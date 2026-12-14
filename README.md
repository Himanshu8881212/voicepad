# VoicePad

**Private, on-device dictation and a voice assistant for macOS.** Hold one key and speak: your words are
typed wherever the cursor is blinking, in any app. Hold the other key and ask: rewrite the text you
selected, write a reply, or get an answer. Speech recognition, clean-up and the assistant all run on your
Mac. No account, no API keys, and no settings to fiddle with: dictation never leaves the machine; Ask goes online
only when a question needs the web.

- **Fast.** Typically 0.1–0.3 s from releasing the key to text on screen.
- **Clean.** Drops "um"s and repeats, keeps only what you meant when you correct yourself
  ("at two, sorry, three" → "at 3"), turns spoken lists into bullet points, and writes numbers, prices
  and email addresses the way you'd type them.
- **Everywhere.** Native apps, browsers, Electron apps, terminals: anything with a text cursor.
- **Ask.** Select text and say "make this more formal", "translate this to Spanish" or "what's the
  total?"; or, with nothing selected, "reply to my landlord saying the heating is broken".
- **Meetings.** Start a meeting from the menu: VoicePad transcribes you and the call live, works out who
  spoke, and writes linked notes (summary, decisions, actions, people, topics) into a folder you can open in
  Obsidian as a knowledge graph.
- **Quiet.** A menu-bar icon, and a small pill at the bottom of the screen while you talk.

## Install

1. Download `VoicePad.dmg` from [Releases](../../releases/latest) and drag **VoicePad** to **Applications**.
2. Open it. The app isn't notarized by Apple, so macOS blocks the first launch:
   open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
   (Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/VoicePad.app`.)
3. Click the waveform icon in the menu bar and grant the two permissions it asks for:
   - **Microphone**, to hear you.
   - **Accessibility**, to see the trigger key in every app and to paste the text.
4. On the very first launch, macOS prepares the voice model for the Neural Engine. This takes about
   a minute and happens once. You can already record; the text arrives when it's ready.

**Requirements:** a Mac with Apple Silicon (M1 or later) and macOS 26 or later. About 1.9 GB of disk.
Memory: about 1.6 GB with all models ready, 0.6 GB after a memory warning (see [Memory](#memory)).

## Use

VoicePad has two keys, both set in the menu (Left or Right Control, Option or Command, Right Shift, or
fn/🌐):

| Key | Default | Does |
| --- | --- | --- |
| **Dictate** | Left ⌃ Control | Types what you say, cleaned up |
| **Ask** | Right ⌥ Option | Edits, writes or answers, with LFM3 |

Both work the same way:

| Do this | Get this |
| --- | --- |
| **Hold** the key, speak, release | Push-to-talk: done when you let go |
| **Double-tap** the key | Hands-free: speak as long as you like, tap once more to finish |
| **Esc** while recording | Cancel; nothing happens |
| Click **Copy** on the pill (5 s; the ring shows the time left) | Copy what was just typed, if a dialog stole the focus |
| Menu-bar icon → Last → copy | The last text VoicePad typed, any time later |

### Ask

What Ask does depends on whether text is selected when you press the key, and on how you phrase it:

| | Nothing selected | Text selected |
| --- | --- | --- |
| **Edit** ("make this formal", "fix the spelling", "translate to French", "shorter") | — | The selection is replaced. **Undo** on the pill for 5 s. |
| **Write** ("reply saying…", "write a note…", "tell my boss…") | Typed at the cursor | Shown on the answer card |
| **Ask** ("what…", "how…", "is this…", "summarize…", "explain…") | Answer card | Answer card, about the selection |

The **answer card** appears above the pill and fills in as the answer is written. **Copy**, **Insert** (type
it at the cursor) and **Replace** (put it in place of the selection) do what they say; Esc or ✕ closes it.

Questions form a **session**: a follow-up like "and the second point?" knows what came before. **New** on the
pill starts over; the ring around it shows how much of the conversation the model is holding. A session
also ends after 15 minutes without a question. Long sessions never run out of room: once one reaches 80%
of its space, the older turns are summarized in the background (facts, numbers, names and decisions kept)
and the last four stay word for word.

Ask uses small **tools** instead of guessing, offered only when a request calls for them:

| Tool | For | How |
| --- | --- | --- |
| `calc` | Arithmetic (`17.5% of 2,340`, `2 lakh / 3`), units (`42 km in miles`, `350 F to C`, `2 GB in MB`), currency | Its own parser; Foundation units; European Central Bank daily rates (web lookups on) |
| `now` | Today's date and time, days between dates, a date plus N days, the weekday of a date | Calendar |
| `define` | Meanings and spelling | The Mac's built-in dictionaries |
| `translate` | Translation | Apple's on-device translation (missing language packs: System Settings → General → Language & Region → Translation Languages) |
| `web_search`, `fetch_page` | Facts about the world (web lookups on) | See below |

#### Web lookups 🌐

Ask goes online only when a question needs current facts; the pill shows 🌐 and where it went. It may:

- search **Wikipedia** and **DuckDuckGo** (in parallel), falling back to **Marginalia**; if you enter your
  own **SearXNG** server (`defaults write io.github.himanshu8881212.voicepad searx https://…`), it is asked first;
- read up to three of the result pages (3 s and 1 MB each at most);
- fetch the European Central Bank's daily exchange rates, once a day, for currency conversion.

Exactly what is sent: your question as the search query (and the page addresses it reads), with the
user agent `VoicePad/0.2 (open-source dictation app for macOS)`. No account, key, cookie or identifier.
While a lookup runs, the pill shows 🌐 and where the query went. Answers from the web list the pages they
used, and say so when those pages don't contain the answer.

### Meetings

Press **Start** on the Meeting card in the menu, and **Stop** when the meeting ends. VoicePad records two
sides: your microphone (**Me**) and everything the Mac plays, which on a call is everyone else (**Them**).
On speakers, echo cancellation keeps the call from being heard twice. While you talk, a live transcript
grows in `transcripts/transcript.md`.

**Open notes and transcripts**, on the same card, opens the Meetings window: the list on the left, the
meeting's notes or transcript in the middle (live while the meeting runs, with speakers after), and the
knowledge graph on the right, for this meeting or all of them. Click a name in the notes or a node in the graph to open its page; point at a node
to see what it is joined to, and how.

When you stop, VoicePad finds who spoke on each side (pyannote speaker diarization, on the Neural Engine
through [FluidAudio](https://github.com/FluidInference/FluidAudio)). With one person on a side it keeps
Me or Them; in a room with several people on one mic, it numbers them (Speaker 1, Speaker 2), and several
people on the call become Remote 1, Remote 2. Each turn is transcribed again in one piece, and LFM3 writes
the notes. A 30-minute meeting takes about a minute. The recording is deleted once the notes are written.

To keep related meetings together, put them in a folder (a client, a project): right-click a meeting, use the
folder button beside its title, or drag it onto a folder. It is a real folder on disk, and links follow the meeting.

To delete a meeting, use the trash button beside its title or right-click it. It goes to the Trash, and the pages of
the people and topics it mentioned forget it.

Everything goes into `~/Documents/Meetings`, plain markdown that links together:

```
Meetings/
  Ontology.md                       the five relations every link uses
  People/Rahul.md                   a section for each meeting Rahul came up in
  Topics/Pro plan.md
  2026-12-13 1530 Pricing review/
    transcripts/transcript.md
    notes/summary.md, decisions.md, actions.md, graph.md
```

The graph uses five relations: **decided**, **owns**, **mentions**, **blocks** and **follows-up**.
Keeping the list fixed keeps the graph readable after a hundred meetings. The folder also opens as a
vault in [Obsidian](https://obsidian.md) and any text editor reads it.

The first time, macOS asks to let VoicePad record system audio ("System Audio Recording Only"). The two
speaker models (about 20 MB) download from Hugging Face the first time a meeting ends. Audio never leaves
the Mac.

### Writing style

| Setting | Options |
| --- | --- |
| **Style** | **Casual** (lowercase, your words as said) · **Relaxed** (your phrasing, "I'm" capitalized) · **Standard** (written English, contractions kept; the default) · **Formal** (contractions expanded: "I am", "cannot") |

Spoken lists of three or more items always become bullet points. In Mail, Outlook, Spark and other mail
apps, and in webmail tabs (Gmail, Outlook, Proton Mail…), dictated emails are laid out with the greeting,
body and sign-off on their own lines; everywhere else text stays as sentences.

You can switch windows or Spaces while you talk: the pill stays on top, and the text goes wherever the
cursor is when you finish.

### What the clean-up does

| You say | You get |
| --- | --- |
| "Um, can we, uh, meet on Friday?" | Can we meet on Friday? |
| "Let's have the call at two, sorry, sorry, three PM tomorrow." | Let's have the call at 3pm tomorrow. |
| "The deadline is Monday. Scratch that. The deadline is Wednesday." | The deadline is Wednesday. |
| "The total is like twenty three thousand, no, twenty four thousand dollars." | The total is $24,000. |
| "Send it to support at example dot com." | Send it to support@example.com. |
| "The plan is first set up the database, second write the API and third build the front end." | The plan is:<br>- Set up the database.<br>- Write the API.<br>- Build the front end. |

Questions and commands are cleaned, never answered: dictate "write me a poem" and you get
"Write me a poem."

## How it works

```
Dictate:  mic ──► Phonon-2 ──────► S1-mini ─────────► paste at the caret
                  Neural Engine    GPU (MLX)
Ask:      mic ──► Phonon-2 ──────► LFM3-1.7B ───────► replace the selection · type · answer card
                  + the selection  GPU (MLX) + tools
```

1. **[Phonon-2](https://huggingface.co/FermionResearch/Phonon-2)** (Fermion Research, Core ML on the
   Neural Engine) turns speech into text: ~40–90 ms, even for a minute of speech.
2. **[S1-mini](https://huggingface.co/superwhisper/S1-mini)** by Superwhisper (0.6B, 4-bit, MLX on the
   GPU) turns that transcript into written text: fillers and false starts out, self-corrections resolved
   to what you landed on, lists as bullets, numbers and addresses in written form. It is trained for this
   one job and nothing else, so it doesn't reword what you said, and a dictated question or command
   comes back cleaned, never answered. Its fixed prompt is prefilled once at launch, so a sentence costs
   ~50–150 ms. Long dictations go through in chunks of whole sentences.
   The Style setting, bullet lists and email layout are S1-mini's own trained options (Styling, Structure,
   Context), so none of them needs extra rules.
3. The text goes in through the clipboard and ⌘V (instant, works in every app and keyboard layout), and
   your clipboard is put back half a second later. VoicePad's text is marked transient, so clipboard
   managers ignore it.

Both models load when the app starts, so the first dictation is as fast as the rest. There are no
hand-written clean-up rules: what the clean-up does is what S1-mini learned.

4. **Ask** uses **[LFM3-1.7B](https://huggingface.co/LiquidAI/LFM3-1.7B)** by Liquid AI (Liquid's own
   4-bit MLX build, on the GPU through mlx-swift-lm). The selection is read through Accessibility the
   moment the Ask key goes down (or, in apps that don't offer it, by copying it and putting your clipboard
   back). Where the answer goes (edit, write, answer) is decided from the wording of the request: LFM3
   itself picked correctly only 11–16 times in 22 tries, the wording rules 28 of 28. LFM3 gets the request
   first and the text after it, with no system prompt, which is what it follows best; it runs greedy, with
   thinking off, and its tools in its own tool-call format, at most three rounds per request.

## Memory

| State | Measured (M-series, macOS 26) | Target |
| --- | --- | --- |
| Idle, all models ready | 1.6 GB | ≤ 1.7 GB |
| Ask, 40-turn session at 80% of its space | 2.5 GB peak | ≤ 2.8 GB |
| After a memory-pressure warning | 0.6 GB | ≤ 0.7 GB |

- Phonon-2, S1-mini and LFM3 stay in memory, so answers start at once.
- Under **memory pressure** VoicePad gives memory back: on a warning LFM3 and its conversation cache
  (they return on the next Ask), on a critical warning S1-mini too (dictation is then typed as heard until
  the pressure clears).
- When the Mac runs **hot**, answers are shorter, one web page is read instead of three, and summarizing
  waits until it cools.
- A session's cache is limited to 35% of LFM3's 262,144-token context (91,750 tokens) and stored in 8 bits.
- Idle, VoicePad uses no CPU: it reacts to key events and does nothing else.
- ⌥-click the menu-bar icon for a debug line: memory in use, the models loaded, and the session's tokens.

## Updates

VoicePad checks GitHub Releases a few times a day (the only other network call besides web lookups). A newer
version downloads in the background, is checked against its SHA-256 and VoicePad's signing certificate, and is
staged beside the app; **Restart** in the menu swaps it in. VoicePad must be in a folder it can write to, such as Applications.

## For other apps (CodePad)

While VoicePad runs, other apps of yours on the Mac can use its speech recognition, clean-up and Ask over
a local socket (same user only): see [docs/pads-protocol.md](docs/pads-protocol.md).

## Known limits

- **Clean-up is English only.** Phonon-2 recognises about 25 European languages; dictation in another
  language is typed exactly as Phonon heard it.
- **Things S1-mini doesn't catch:** "…sorry, *what I mean is* …" stays as said; a spoken list needs at
  least three items to become bullets; a correction in a one-sentence dictation ("two weeks. No, actually
  three weeks") can be left uncorrected.
- **Password fields.** macOS blocks pasting into secure fields, so VoicePad can't type there.
- **Ask is a 1.7B model.** It is good at rewriting, short replies and questions about the text you give
  it; it doesn't know recent events (that's what web lookups are for) and can be wrong.
- **Selection in VS Code and some web apps.** Where an app doesn't share its selection through
  Accessibility, VoicePad copies it (⌘C) instead; with nothing selected, some editors copy the whole line.
- **Synonyms.** macOS's thesaurus is reachable only through private API, so `define` gives meanings and
  spelling but no synonyms.
- **Meeting speakers.** A side with one voice is Me or Them; voices on the same side are numbered, not
  named, and two similar voices can be merged into one. Names said in the meeting become People pages, but
  VoicePad doesn't yet learn which voice is whose.
- **Meeting notes come from a 1.7B model.** They are a good first draft: check names and numbers, which
  can be misheard (a name may be spelled the way it sounded).
- **Size.** All three models ship inside the app, which makes it a 1.4 GB download.

## Troubleshooting

- **Nothing happens when I hold the key.** Check that both permissions are granted: the menu shows an
  **Allow** button for anything missing. A new Accessibility grant takes about a second to apply.
- **The text didn't appear.** Another window probably took the focus. Click **Copy** on the pill, or
  copy the last dictation from the menu.
- **Video calls.** Dictation works while Teams, Zoom, Meet or FaceTime has the microphone.

## Build from source

Only the Command Line Tools are needed (`xcode-select --install`), not Xcode, plus
[uv](https://docs.astral.sh/uv/) for the one-time model conversion.

```sh
./build.command          # tests, models, app, DMG → build/VoicePad-<version>.dmg
./test-e2e.command       # macOS speaks dictations and Ask requests and runs them through the built app
```

The first build downloads Phonon-2 (314 MB), downloads S1-mini and quantizes it to 4-bit with mlx-lm,
and downloads LFM3-1.7B (Liquid's MLX 4-bit build, 990 MB) at a pinned revision, checking every file
against its SHA-256.

Command-line modes of the built app (`build/VoicePad.app/Contents/MacOS/VoicePad …`):

| Mode | Does |
| --- | --- |
| `--transcribe clip.wav [ask]` | A 16 kHz mono clip through Phonon-2 and S1-mini (or Ask), with timings |
| `--clean [style] [prose] [email] < lines` | Transcripts through S1-mini |
| `--ask < lines` | `selection \|\|\| request` lines through Ask (routing, tools, answer) |
| `--ask session < Tests/ask-session.txt` | The same in one session, compacting as the app does |
| `--ask raw < lines` | Bare one-turn chats with LFM3 (Tests/lfm3-parity.txt compares them with Python mlx-vlm) |
| `--ask --eval Tests/ask-cases.txt` | The Ask eval: pass/fail and latency per case |
| `--render-menu out.png [dark]` | Draws the menu panel |
| `--meeting me.wav [them.wav]` | A recorded meeting through speakers, transcript and notes, into a scratch vault |
| `--notes transcript.txt` | LFM3's notes for a transcript (`Speaker: text` lines), raw and parsed |
| `--record-meeting 20` | Records a real meeting (mic and system audio) for 20 s, then writes its notes |

The Command Line Tools have no Metal compiler, so MLX's GPU kernels come prebuilt from the
matching `mlx-metal` release (see `Tools/metal-stub`).

All the code is in `Sources/VoicePad`:

| File | Does |
| --- | --- |
| `Trigger.swift` | Hold vs double-tap state machine for the trigger key |
| `Voice.swift` | Mic capture → 16 kHz mono → Phonon-2 |
| `Polish.swift` | S1-mini's input format, chunking, the checks on its answer |
| `Cleaner.swift` | S1-mini on MLX with a prefilled prompt cache |
| `Insert.swift` | Paste at the caret, clipboard restore |
| `Selection.swift` | Reads the selection and the app in front when the Ask key goes down |
| `Ask.swift` | LFM3's chat format, routing, prompts, session budget |
| `Asker.swift` | LFM3 on MLX: the session's KV cache, tool rounds, compaction |
| `Tools/` | `calc`, `now`, `define`, `translate`, web search and pages, and the tool-call format |
| `Meeting.swift` | Meetings: mic and system-audio tracks, live transcript, speakers (FluidAudio), notes |
| `Notes.swift` | LFM3's meeting notes → markdown files, entity pages and the fixed ontology |
| `Vault.swift`, `MeetingsWindow.swift` | The Meetings window: reads those files back as a list, documents and a graph |
| `Pads.swift` | The local socket for other apps ([protocol](docs/pads-protocol.md)) |
| `Model.swift`, `Views.swift`, `Main.swift` | App state, menu, pill, answer card |

## Licences

- VoicePad code: [MIT](LICENSE).
- Phonon-2 weights: © Fermion Research, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/),
  derived from NVIDIA Parakeet TDT 0.6B v3 (CC BY 4.0). The `phonon-coreml` runtime: Apache 2.0.
- **S1-mini** by **Superwhisper**: © Superwhisper, Apache 2.0 with a naming clause (LICENSE and NOTICE are
  included in the app), derived from Qwen3-0.6B (Apache 2.0, © Alibaba Cloud).
- **LFM3-1.7B** by **Liquid AI**: © Liquid AI, [LFM Open License v1.0](https://huggingface.co/LiquidAI/LFM3-1.7B/blob/main/LICENSE)
  (its LICENSE is included in the app next to the weights). These are open weights under Liquid's own
  licence, not an OSI-approved open-source licence; read it before building on VoicePad commercially.
- Speaker diarization (meetings): FluidAudio, Apache 2.0, © Fluid Inference; the pyannote Community-1 models
  it downloads are CC BY 4.0 (© pyannote, Hervé Bredin), converted to Core ML by Fluid Inference.
- MLX, mlx-swift and mlx-swift-lm: MIT, © Apple. swift-transformers: Apache 2.0, © Hugging Face.

| Model | By | Licence | Used for |
| --- | --- | --- | --- |
| Phonon-2 | Fermion Research | CC BY 4.0 (attribution) | Speech to text |
| S1-mini | Superwhisper | Apache 2.0 with naming clause | Dictation clean-up |
| LFM3-1.7B | Liquid AI | LFM Open License v1.0 (open weights) | Ask, meeting notes |
| pyannote Community-1 (Core ML) | pyannote, via Fluid Inference | CC BY 4.0 | Who spoke in a meeting |
