# VoicePad

**Private, on-device dictation for macOS.** Hold a key, speak, let go: your words are typed wherever the
cursor is blinking, in any app. Speech recognition and clean-up both run on your Mac. No account, no
network, no audio ever leaves the machine.

- **Fast.** Typically 0.1–0.3 s from releasing the key to text on screen.
- **Clean.** Drops "um"s and repeats, keeps only what you meant when you correct yourself
  ("at two, sorry, three" → "at three"), and turns spoken lists into bullet points.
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

**Requirements:** a Mac with Apple Silicon (M1 or later) and macOS 26 or later. About 1.2 GB of disk,
and about 0.8 GB of memory while running.

## Use

| Do this | Get this |
| --- | --- |
| **Hold** the trigger key, speak, release | Push-to-talk: the text is typed when you let go |
| **Double-tap** the trigger key | Hands-free: speak as long as you like, tap once more to finish |
| **Esc** while recording | Cancel; nothing is typed |
| Click **Copy** on the pill (5 s; the ring shows the time left) | Copy what was just typed, if a dialog stole the focus |
| Menu-bar icon → last dictation → copy | The last dictation, any time later |

The trigger key is set in the menu: Left or Right Control, Option or Command, Right Shift, or fn/🌐
(default: Left Control). **Fix grammar** switches the clean-up off if you want the raw transcript.

### What the clean-up does

| You say | You get |
| --- | --- |
| "Um, can we, uh, meet on Friday?" | Can we meet on Friday? |
| "Let's meet at three, sorry, four PM." | Let's meet at four PM. |
| "The budget is five thousand. Scratch that. It's fifty thousand." | It's fifty thousand. |
| "I need three things: first, milk, second, eggs, third, bread." | I need three things:<br>- Milk<br>- Eggs<br>- Bread |

Questions and commands are cleaned, never answered: dictate "write me a poem" and you get
"Write me a poem."

## How it works

```
mic ──► Phonon-2 ──────► rules ──► LFM2.5-1.2B ──────────► paste at the caret
        Neural Engine    instant   GPU, only when needed
```

1. **[Phonon-2](https://huggingface.co/FermionResearch/Phonon-2)** (Fermion Research, Core ML on the
   Neural Engine) turns speech into punctuated text: ~40–90 ms, even for a minute of speech.
2. **Rules** remove filler sounds, apply "scratch that", and lay out lists as bullets.
3. **[LFM2.5-1.2B-Base](https://huggingface.co/LiquidAI/LFM2.5-1.2B-Base)** (Liquid AI, 4-bit, MLX on the
   GPU) rewrites only the sentences that still need it: corrections ("sorry", "I mean", "actually"),
   repeated words, "like". It's the *base* model prompted with raw → clean examples, so it rewrites
   instead of chatting. The examples are prefilled once at launch and reused, so each sentence costs
   ~0.1–0.2 s. Sentences with nothing to fix skip it.
4. The text goes in through the clipboard and ⌘V (instant, works in every app and keyboard layout), and
   your clipboard is put back half a second later. VoicePad's text is marked transient, so clipboard
   managers ignore it.

Both models load when the app starts, so the first dictation is as fast as the rest.

## Known limits

- **English.** Phonon-2 recognises other European languages, but the clean-up is tuned for English.
- **Rephrasing.** The clean-up occasionally changes a word or two. Turn off **Fix grammar** if you need
  verbatim text.
- **Password fields.** macOS blocks pasting into secure fields, so VoicePad can't type there.
- **Size.** Both models ship inside the app, which makes it a 0.9 GB download.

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

The first build downloads Phonon-2 (314 MB), and downloads LFM2.5-1.2B-Base and quantizes it to 4-bit
with mlx-lm. The Command Line Tools have no Metal compiler, so MLX's GPU kernels come prebuilt from the
matching `mlx-metal` release (see `Tools/metal-stub`).

All the code is in `Sources/VoicePad`:

| File | Does |
| --- | --- |
| `Trigger.swift` | Hold vs double-tap state machine for the trigger key |
| `Voice.swift` | Mic capture → 16 kHz mono → Phonon-2 |
| `Polish.swift` | Rules: fillers, "scratch that", lists, splitting; the model's prompt and guards |
| `Cleaner.swift` | LFM2.5 on MLX with a prefilled prompt cache |
| `Insert.swift` | Paste at the caret, clipboard restore |
| `Model.swift`, `Views.swift`, `Main.swift` | App state, menu, pill |

## Licences

- VoicePad code: [MIT](LICENSE).
- Phonon-2 weights: © Fermion Research, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/),
  derived from NVIDIA Parakeet TDT 0.6B v3 (CC BY 4.0). The `phonon-coreml` runtime: Apache 2.0.
- LFM2.5-1.2B-Base weights: © Liquid AI, LFM Open License v1.0 (included in the app). Its terms limit
  commercial use by organisations above a revenue threshold; read it before using VoicePad inside a
  commercial product.
- MLX, mlx-swift and mlx-swift-lm: MIT, © Apple.
