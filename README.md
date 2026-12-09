# Codex Pet Maker

Turn one image into a native macOS desktop pet that can celebrate when a Codex
task finishes. Image processing is local-only: the source image never leaves
the Mac.

## Download

Download the latest Universal macOS build from
[GitHub Releases](https://github.com/stretchww/codex-pet-maker/releases/latest).
The release includes a `SHA256SUMS` file for integrity verification.

## Features

- Drag and drop PNG, JPG, HEIC, TIFF, or GIF images.
- Preserve an existing alpha channel or remove an opaque background with
  Apple's on-device Vision framework.
- Export a standalone, draggable desktop pet `.app`.
- Choose a clear photo or soft pixel treatment.
- Configure pet size and completion message.
- Optionally connect the generated pet to Codex's `agent-turn-complete` event.
- Show a cleaned multi-line summary of the completed task output.
- Copy the full latest Codex output from the pet menu.
- Preserve and chain an existing Codex `notify` command.
- Restore the previous Codex configuration from the pet's menu.
- Build for both Apple Silicon and Intel Macs.

## Requirements

- macOS 14 or later
- Xcode Command Line Tools when building from source
- Codex is optional. The desktop pet works without it, but automatic completion
  reactions require Codex's external `notify` event.

Regular ChatGPT desktop chats do not currently expose an equivalent completion
hook. Double-clicking a generated pet can still open ChatGPT when it is
installed.

## Build

```bash
chmod +x build.sh
./build.sh
```

The Universal app is written to:

```text
build/Codex Pet Maker.app
```

The build script targets macOS 14 for both `arm64` and `x86_64`, combines the
binaries with `lipo`, and applies an ad-hoc signature.

## Use

1. Open `Codex Pet Maker.app`.
2. Drop in an image or choose one with the file picker.
3. Pick a style, name, display size, and completion message.
4. Export the generated app to `~/Applications` or `/Applications`.
5. Launch the pet and use its menu bar item to test the animation.
6. Optionally choose **Connect Codex** after moving the pet to its final path.
7. Completely quit and reopen ChatGPT/Codex so its desktop backend reloads the
   `notify` configuration.

The generated pet stores its current absolute path in `~/.codex/config.toml`.
If the app is moved later, connect it again from the new location. Use
**Restore previous Codex configuration** before deleting a connected pet.

## Privacy and safety

- Foreground extraction uses macOS Vision locally.
- The Maker does not contain analytics or network upload code.
- Codex integration requires explicit confirmation from the generated pet.
- The previous `notify` command is backed up and forwarded rather than silently
  discarded.

## Distribution

GitHub release builds are ad-hoc signed for direct testing. On first launch,
macOS may require right-clicking the app and choosing **Open**. Broad public
distribution should use an Apple Developer ID Application certificate and
Apple notarization.

This repository does not include a software license. Source is publicly
visible, but no additional reuse rights are granted unless a license is added.
