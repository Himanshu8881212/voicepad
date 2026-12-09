#!/bin/bash
# End-to-end check of the built app: macOS speaks a few dictations, VoicePad transcribes and cleans them.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/VoicePad.app/Contents/MacOS/VoicePad; [ -x "$APP" ] || ./build.command
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
i=0
while IFS= read -r line; do
  i=$((i+1)); say -o "$T/$i.wav" --data-format=LEF32@16000 "$line"
  echo "› said: $line"; "$APP" --transcribe "$T/$i.wav"
done <<'LINES'
Um, so I was thinking we should, uh, meet tomorrow at three to discuss the project.
What is the capital of France
Hey Claude, refactor the auth module to use async await and add tests for the token refresh path.
LINES
