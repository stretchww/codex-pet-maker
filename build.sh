#!/bin/bash

set -euo pipefail

root="$(cd "$(dirname "$0")" && pwd)"
build="$root/build"
app="$build/Codex Pet Maker.app"
contents="$app/Contents"
sdk="$(xcrun --sdk macosx --show-sdk-path)"

rm -rf "$build"
mkdir -p "$contents/MacOS" "$contents/Resources"

for arch in arm64 x86_64; do
  xcrun swiftc \
    -target "$arch-apple-macosx14.0" \
    -sdk "$sdk" \
    -O \
    -framework AppKit \
    -framework Foundation \
    "$root/PetRuntime.swift" \
    -o "$build/TemplateRuntime-$arch"

  xcrun swiftc \
    -target "$arch-apple-macosx14.0" \
    -sdk "$sdk" \
    -O \
    -framework AppKit \
    -framework CoreImage \
    -framework Foundation \
    -framework ImageIO \
    -framework UniformTypeIdentifiers \
    -framework Vision \
    "$root/PetMaker.swift" \
    -o "$build/CodexPetMaker-$arch"
done

lipo -create "$build/TemplateRuntime-arm64" "$build/TemplateRuntime-x86_64" \
  -output "$contents/Resources/TemplateRuntime"
lipo -create "$build/CodexPetMaker-arm64" "$build/CodexPetMaker-x86_64" \
  -output "$contents/MacOS/CodexPetMaker"

cp "$root/Info.plist" "$contents/Info.plist"
chmod +x "$contents/MacOS/CodexPetMaker" "$contents/Resources/TemplateRuntime"
codesign --force --deep --sign - "$app"

echo "$app"
