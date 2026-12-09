# VoicePad

**Private, on-device dictation for macOS.** Hold a key, speak, let go: your words are typed wherever the
cursor is blinking, in any app. Speech recognition and clean-up both run on your Mac. No account, no
network, no audio ever leaves the machine.

- **Fast.** Typically 0.1–0.3 s from releasing the key to text on screen.
- **Clean.** Drops "um"s and repeats, keeps only what you meant when you correct yourself
  ("at two, sorry, three" → "at 3"), turns spoken lists into bullet points, and writes numbers, prices
  and email addresses the way you'd type them.
- **Everywhere.** Native apps, browsers, Electron apps, terminals: anything with a text cursor.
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

**Requirements:** a Mac with Apple Silicon (M1 or later) and macOS 26 or later. About 0.9 GB of disk,
and about 0.6 GB of memory while running.

## Use

| Do this | Get this |
| --- | --- |
| **Hold** the trigger key, speak, release | Push-to-talk: the text is typed when you let go |
| **Double-tap** the trigger key | Hands-free: speak as long as you like, tap once more to finish |
| **Esc** while recording | Cancel; nothing is typed |
| Click **Copy** on the pill (5 s; the ring shows the time left) | Copy what was just typed, if a dialog stole the focus |
| Menu-bar icon → last dictation → copy | The last dictation, any time later |

The trigger key is set in the menu: Left or Right Control, Option or Command, Right Shift, or fn/🌐
(default: Left Control).

The menu also sets how your words are written:

| Setting | Options |
| --- | --- |
| **Style** | **Casual** (lowercase, no apostrophes, your words as said) · **Relaxed** (your phrasing, "I'm" capitalized) · **Standard** (written English, contractions kept; the default) · **Formal** (contractions expanded: "I am", "cannot") |
| **Bullet lists** | On: three or more spoken items become a bulleted list. Off: always sentences. |
| **Email layout** | On: greeting, body and sign-off on their own lines. |

Every dictation in every app is typed exactly as heard and cleaned the same way, whichever window you
switch to while talking: the text goes wherever the cursor is when you finish.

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
mic ──► Phonon-2 ──────► S1-mini ─────────► paste at the caret
        Neural Engine    GPU (MLX)
```

1. **[Phonon-2](https://huggingface.co/FermionResearch/Phonon-2)** (Fermion Research, Core ML on the
   Neural Engine) turns speech into text: ~40–90 ms, even for a minute of speech.
2. **[S1-mini](https://huggingface.co/superwhisper/S1-mini)** by Superwhisper (0.6B, 4-bit, MLX on the
   GPU) turns that transcript into written text: fillers and false starts out, self-corrections resolved
   to what you landed on, lists as bullets, numbers and addresses in written form. It is trained for this
   one job and nothing else, so it doesn't reword what you said, and a dictated question or command
   comes back cleaned, never answered. Its fixed prompt is prefilled once at launch, so a sentence costs
   ~50–150 ms. Long dictations go through in chunks of whole sentences.
   The menu's Style, Bullet lists and Email layout settings are S1-mini's own trained options
   (Styling, Structure, Context), so changing them doesn't need any extra rules.
3. The text goes in through the clipboard and ⌘V (instant, works in every app and keyboard layout), and
   your clipboard is put back half a second later. VoicePad's text is marked transient, so clipboard
   managers ignore it.

Both models load when the app starts, so the first dictation is as fast as the rest. There are no
hand-written clean-up rules: what the clean-up does is what S1-mini learned.

## Known limits

- **Clean-up is English only.** Phonon-2 recognises about 25 European languages; dictation in another
  language is typed exactly as Phonon heard it.
- **Things S1-mini doesn't catch:** "…sorry, *what I mean is* …" stays as said; a spoken list needs at
  least three items to become bullets; numbered items can be read as amounts ("one, apples" → "One
  apple").
- **Password fields.** macOS blocks pasting into secure fields, so VoicePad can't type there.
- **Size.** Both models ship inside the app, which makes it a 0.65 GB download.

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
./test-e2e.command       # macOS speaks a few dictations and runs them through the built app
```

The first build downloads Phonon-2 (314 MB), and downloads S1-mini and quantizes it to 4-bit with
mlx-lm. The Command Line Tools have no Metal compiler, so MLX's GPU kernels come prebuilt from the
matching `mlx-metal` release (see `Tools/metal-stub`).

All the code is in `Sources/VoicePad`:

| File | Does |
| --- | --- |
| `Trigger.swift` | Hold vs double-tap state machine for the trigger key |
| `Voice.swift` | Mic capture → 16 kHz mono → Phonon-2 |
| `Polish.swift` | S1-mini's input format, chunking, the checks on its answer |
| `Cleaner.swift` | S1-mini on MLX with a prefilled prompt cache |
| `Insert.swift` | Paste at the caret, clipboard restore |
| `Model.swift`, `Views.swift`, `Main.swift` | App state, menu, pill |

## Licences

- VoicePad code: [MIT](LICENSE).
- Phonon-2 weights: © Fermion Research, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/),
  derived from NVIDIA Parakeet TDT 0.6B v3 (CC BY 4.0). The `phonon-coreml` runtime: Apache 2.0.
- **S1-mini** by **Superwhisper**: © Superwhisper, Apache 2.0 with a naming clause (LICENSE and NOTICE are
  included in the app), derived from Qwen3-0.6B (Apache 2.0, © Alibaba Cloud).
- MLX, mlx-swift and mlx-swift-lm: MIT, © Apple.
