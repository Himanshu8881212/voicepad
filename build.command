#!/bin/bash
# Tests, builds, signs (ad hoc) and packages VoicePad.app + VoicePad-<version>.dmg into ./build.
# Needs only the Command Line Tools (no Xcode) and uv (for the one-time model conversion).
set -euo pipefail
cd "$(dirname "$0")"
xcrun --find swiftc >/dev/null 2>&1 || { echo "Install Command Line Tools: xcode-select --install"; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)
SDK=$(xcrun --sdk macosx --show-sdk-path); TARGET="$(uname -m)-apple-macos15.0"
OUT=build; rm -rf "$OUT"; mkdir -p "$OUT"
PHONON=vendor/Phonon-2-CoreML
S1=vendor/S1-mini-4bit
S1_REPO=superwhisper/S1-mini; S1_REV=88f6b15896c73bbb13a3b596e0afe8ea0d5150b4; MLX_LM=0.32.2
LFM3=vendor/LFM3-1.7B-4bit
LFM3_REPO=LiquidAI/LFM3-1.7B-MLX-4bit; LFM3_REV=91f34088d6946482cbcae11b85d4657093618c34
# MLX's GPU kernels, prebuilt by MLX for the exact core version mlx-swift wraps (Package.resolved → mlx-swift
# 0.33.1 → mlx 0.32.5). Change all three together.
METAL=vendor/mlx-metal; METAL_VER=0.32.5
METAL_URL=https://files.pythonhosted.org/packages/e7/a3/d8420d6f61fb704fd14be453eb1993baa01310155783c128739db3d7acd7/mlx_metal-0.32.5-py3-none-macosx_26_0_arm64.whl
METAL_SHA=b63657c86bcdce634536717b2415464da7b944ef09134cb96e90b3dc8ad043eb

echo "› Tests"
xcrun swiftc -swift-version 5 -sdk "$SDK" -target "$TARGET" Sources/VoicePad/Trigger.swift Sources/VoicePad/Polish.swift Sources/VoicePad/Ask.swift Sources/VoicePad/Notes.swift Sources/VoicePad/Vault.swift Sources/VoicePad/Tools/Calc.swift Sources/VoicePad/Tools/Now.swift Sources/VoicePad/Tools/Tools.swift Sources/VoicePad/Tools/Web.swift Tests/main.swift -o "$OUT/tests"
"$OUT/tests"

echo "› Phonon-2 (speech to text)"
W="$PHONON/Phonon-2.mlpackage/Data/com.apple.CoreML/weights/weight.bin"
[ -f "$W" ] || { echo "  downloading Phonon-2 weights (314 MB, once)"; mkdir -p "$(dirname "$W")"
  curl -fL --retry 3 -o "$W" "https://huggingface.co/FermionResearch/Phonon-2-CoreML/resolve/main/Phonon-2.mlpackage/Data/com.apple.CoreML/weights/weight.bin"; }
(cd "$PHONON" && shasum -a 256 -c --quiet SHA256SUMS --ignore-missing)

echo "› S1-mini by Superwhisper (clean-up), MLX 4-bit"
if [ ! -f "$S1/model.safetensors" ]; then
  command -v uv >/dev/null || { echo "Install uv (https://docs.astral.sh/uv/) to convert the model once"; exit 1; }
  echo "  downloading and quantizing $S1_REPO@${S1_REV:0:7} (1.5 GB download, once)"
  rm -rf "$S1"
  PY=(uv run --quiet --no-project --python 3.12 --with "mlx-lm==$MLX_LM" python -I)
  SRC=$("${PY[@]}" -c 'import sys; from huggingface_hub import snapshot_download as d; print(d(sys.argv[1], revision=sys.argv[2]))' "$S1_REPO" "$S1_REV")
  "${PY[@]}" -m mlx_lm convert --hf-path "$SRC" --mlx-path "$S1" -q --q-bits 4
  cp "$SRC/LICENSE" "$SRC/NOTICE" "$S1/"     # Apache 2.0 + the naming clause
fi

echo "› LFM3-1.7B by Liquid AI (Ask), MLX 4-bit"
# Liquid's own MLX build, used as published: every file is checked against the hashes below.
LFM3_FILES="LICENSE:4d28ca14dedc0b3d0fcc2b3339f0e79931faa33874f3d24f522183a8fc70068c
chat_template.jinja:306497f109439afcfa248f4ef5800601de24942e2981d632ae63fc5c070ceb12
config.json:7df2ea819f9a31b770192a0a9dc1b7953a7dd8c41b816cc3905bbec99ef332bd
generation_config.json:0095ba7158e938b1e2d3082d412f00d8be85e42cbbd7608b63866f7a081cf270
model.safetensors:1be5bf672013cd91aa62148f77c5eea8d2784a95845d5fe826e08c7b84823815
model.safetensors.index.json:2c8b88e25f6a1055164dd051436b170872200047bce4b3ec5f2a58f6ef929a75
special_tokens_map.json:7946f864cbfb62a1b041bda937244210a1a87f4a6cab3a48b791131b2cd57f88
tokenizer.json:41927bd314d17d7d7fadb44e10cd0919f7b71528d7741596d8cbd15c6945ec44
tokenizer_config.json:b77214b9f12be74b9e5e1dab35d7dace077a31be969314bf38866fd6c8163853"
mkdir -p "$LFM3"
for entry in $LFM3_FILES; do
  f=${entry%%:*}; sha=${entry#*:}
  if ! echo "$sha  $LFM3/$f" | shasum -a 256 -c --quiet 2>/dev/null; then
    echo "  downloading $f"
    curl -fL --retry 3 -s -o "$LFM3/$f" "https://huggingface.co/$LFM3_REPO/resolve/$LFM3_REV/$f"
    echo "$sha  $LFM3/$f" | shasum -a 256 -c --quiet || { echo "  $f does not match its checksum"; exit 1; }
  fi
done

echo "› MLX Metal kernels $METAL_VER"
if [ ! -f "$METAL/mlx.metallib" ]; then
  mkdir -p "$METAL"; curl -fsL --retry 3 -o "$METAL/wheel.zip" "$METAL_URL"
  echo "$METAL_SHA  $METAL/wheel.zip" | shasum -a 256 -c --quiet
  unzip -q -o -j "$METAL/wheel.zip" "mlx/lib/mlx.metallib" -d "$METAL"; rm "$METAL/wheel.zip"
fi

echo "› App"
# Tools/metal-stub stands in for Xcode's Metal compiler; the real kernels are the metallib above.
PATH="$PWD/Tools/metal-stub:$PATH" swift build -c release --product VoicePad 2>&1 | grep -vE "^\[[0-9]+/[0-9]+\]" || true
BIN=$(swift build -c release --show-bin-path); [ -x "$BIN/VoicePad" ] || { echo "Build failed"; exit 1; }
APP="$OUT/VoicePad.app"; RES="$APP/Contents/Resources"; mkdir -p "$APP/Contents/MacOS" "$RES/Phonon-2"
cp Info.plist "$APP/Contents/"; cp Resources/AppIcon.icns "$RES/"
cp "$BIN/VoicePad" "$APP/Contents/MacOS/"
for b in "$BIN"/*.bundle; do cp -R "$b" "$RES/"; done      # SwiftPM resource bundles (tokenizer configs, MLX)
# A clean SwiftPM build may skip the Cmlx bundle (the stub compiles no kernels), so make sure it exists.
mkdir -p "$RES/mlx-swift_Cmlx.bundle/Contents/Resources"
cp "$METAL/mlx.metallib" "$RES/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib"
cp -R "$S1" "$LFM3" "$RES/"

echo "› Voice model (precompiled, so the app never compiles it)"
cp "$PHONON"/{manifest.json,decoder.bin,LICENSE-WEIGHTS-CC-BY-4.0.txt,NOTICE} "$RES/Phonon-2/"
xcrun swiftc -sdk "$SDK" -target "$TARGET" Tools/CompileModel.swift -o "$OUT/compile-model"
"$OUT/compile-model" "$PHONON/Phonon-2.mlpackage" "$RES/Phonon-2/Phonon-2.mlmodelc"
cp vendor/phonon-coreml/LICENSE "$RES/Phonon-2/LICENSE-CODE-Apache-2.0.txt"

# A stable identity keeps macOS's Accessibility and Microphone grants across rebuilds and updates (they track
# the certificate, not each build's hash): the project's self-signed "VoicePad Signing" when it is in the
# keychain (CI imports it from secrets), otherwise ad hoc.
SIGN=${VOICEPAD_SIGN_IDENTITY:-$(security find-identity -p codesigning 2>/dev/null | grep -q '"VoicePad Signing"' && echo "VoicePad Signing" || echo -)}
codesign --force --deep --sign "$SIGN" ${VOICEPAD_KEYCHAIN:+--keychain "$VOICEPAD_KEYCHAIN"} "$APP"
codesign --verify --strict "$APP"; codesign -d -r- "$APP" 2>&1 | grep designated

echo "› DMG"
STAGE="$OUT/dmg"; mkdir -p "$STAGE"; cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "VoicePad $VERSION" -srcfolder "$STAGE" -format UDZO "$OUT/VoicePad-$VERSION.dmg"
rm -rf "$STAGE" "$OUT/tests" "$OUT/compile-model"
du -sh "$APP" "$OUT/VoicePad-$VERSION.dmg"
echo "Done: $PWD/$OUT/VoicePad-$VERSION.dmg"
