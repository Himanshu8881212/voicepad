# Pads protocol (version 1)

How another app on the same Mac (first of all [CodePad](https://github.com/Himanshu8881212/codepad)) uses
VoicePad's speech recognition, clean-up and Ask while VoicePad is running. When VoicePad isn't running, the
other app falls back to its own speech recognition.

## Finding VoicePad

VoicePad writes two files when it starts and removes both when it quits:

| File | What it is |
|---|---|
| `~/Library/Application Support/Pads/voicepad.json` | The manifest |
| `~/Library/Application Support/Pads/voicepad.sock` | A Unix domain socket (stream) |

```json
{
  "app": "VoicePad",
  "appVersion": "0.2.0",
  "capabilities": ["transcribe", "polish_prompt", "ask"],
  "pid": 4242,
  "socket": "/Users/you/Library/Application Support/Pads/voicepad.sock",
  "version": 1
}
```

Treat VoicePad as available when the manifest exists, its `pid` is alive (`kill(pid, 0) == 0`), and the
socket accepts a connection. A manifest left behind by a crash fails one of those checks. `version` is the
protocol version described here; check `capabilities` before calling a method.

## Security

- The socket is `0600` in a `0700` folder, and VoicePad also checks the peer with `getpeereid`: only
  processes of the same user can connect. Everything else is closed at once.
- Nothing leaves the Mac, except that `ask` may use the web when the user has turned on web lookups in
  VoicePad's menu, exactly as their own Asks do.
- `polish_prompt` only rewrites text. VoicePad never sends the prompt anywhere or runs anything.

## Messages

JSON lines: one request object per line, UTF-8, ending in `\n`. Each request gets exactly one response line,
in order. A connection can carry any number of requests; requests on one connection run one at a time.

```
→ {"id": 1, "method": "ask", "params": {"question": "what does this error mean", "context": "…"}}
← {"id": 1, "result": {"answer": "…"}}
← {"id": 2, "error": "unknown method …"}
```

`id` is copied back as given (any JSON value). A response has either `result` or `error` (a message).

## Methods

### `transcribe`

Speech to cleaned text, with the user's writing style (bullet lists on, email layout off).

| Param | Type | |
|---|---|---|
| `audio` | string | base64 of 16 kHz mono **float32 little-endian** samples, −1…1 |

Result: `{"text": "cleaned text", "raw": "what Phonon-2 heard"}`. Under 0.25 s of audio gives empty strings.
60 s of audio is about 5 MB of base64.

### `polish_prompt`

A rough spoken request, plus what the terminal shows, turned into a clear prompt for a coding agent.

| Param | Type | |
|---|---|---|
| `text` | string | the spoken request (for example a `transcribe` result) |
| `context` | string, optional | recent terminal output; the middle is cut beyond about 12k characters |

Result: `{"prompt": "…"}`.

### `ask`

A question, optionally about some text, answered by LFM3 with the same tools and web setting the user
chose. It does not join or change the user's own Ask session.

| Param | Type | |
|---|---|---|
| `question` | string | |
| `context` | string, optional | text the question is about |

Result: `{"answer": "…"}`.

## Timing

The first request after VoicePad starts may wait for the models to load (seconds), as may one after a
memory warning (LFM3 reloads on the next `polish_prompt` or `ask`). Typical times on Apple Silicon: `transcribe` 0.1–0.4 s
for a sentence, `polish_prompt` and `ask` 0.3–3 s.

## Example (Python)

```python
import base64, json, os, socket, numpy as np
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(os.path.expanduser("~/Library/Application Support/Pads/voicepad.sock"))
audio = np.zeros(16000, dtype="<f4")   # 1 s of 16 kHz mono
s.sendall((json.dumps({"id": 1, "method": "transcribe", "params": {"audio": base64.b64encode(audio.tobytes()).decode()}}) + "\n").encode())
print(s.makefile().readline())
```
