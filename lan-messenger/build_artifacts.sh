#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="$ROOT_DIR/mobile-builds"
mkdir -p "$OUT_DIR"

echo "=== [1/4] Building React PWA Frontend ==="
(cd "$ROOT_DIR/frontend" && npm install && npm run build)

echo "=== [2/4] Running Flutter Analyze & Tests ==="
cd "$ROOT_DIR/mobile_flutter"
flutter pub get
flutter analyze --no-fatal-infos
flutter test

echo "=== [3/4] Building Android Release APK ==="
if [ -d "/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home" ]; then
  export JAVA_HOME="/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home"
fi
if [ -z "${ANDROID_HOME:-}" ] && [ -d "$HOME/Library/Android/sdk" ]; then
  export ANDROID_HOME="$HOME/Library/Android/sdk"
fi
flutter build apk --release
cp "$ROOT_DIR/mobile_flutter/build/app/outputs/flutter-apk/app-release.apk" "$OUT_DIR/lan-messenger.apk"

echo "=== [4/4] Building iOS Release IPA (unsigned) ==="
flutter build ios --release --no-codesign
TMP_IPA="$(mktemp -d)"
mkdir -p "$TMP_IPA/Payload"
cp -R "$ROOT_DIR/mobile_flutter/build/ios/iphoneos/Runner.app" "$TMP_IPA/Payload/Runner.app"
(cd "$TMP_IPA" && zip -qry "$OUT_DIR/lan-messenger.ipa" Payload)
rm -rf "$TMP_IPA"

if [ "${1:-}" = "--docker" ]; then
  echo "=== [Bonus] Building Docker Image ==="
  docker build -t lan-messenger:latest "$ROOT_DIR"
fi

echo ""
echo "=== Build Complete ==="
ls -lh "$OUT_DIR/lan-messenger.apk" "$OUT_DIR/lan-messenger.ipa"
