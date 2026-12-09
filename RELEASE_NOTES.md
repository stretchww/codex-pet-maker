# v1.1.0

Generated pets now display the actual Codex task output instead of only a fixed
completion message. Markdown and XML-like wrappers are cleaned for the compact
multi-line bubble, while the full original output remains available through
the new **Copy latest output** menu action.

The Codex connection confirmation now explicitly reminds users to completely
quit and reopen ChatGPT/Codex after updating `notify`.

## Also included from v1.0.0

Initial release of Codex Pet Maker.

## Included

- Offline image import and foreground extraction using macOS Vision
- Existing transparent PNG support
- Clear photo and soft pixel styles
- Configurable pet name, size, and completion message
- Standalone Universal macOS pet app export
- Transparent floating window, drag positioning, and completion animation
- Optional Codex `agent-turn-complete` integration
- Previous `notify` command chaining and one-click restore

## Compatibility

- macOS 14 or later
- Apple Silicon and Intel

## Installation note

This release is ad-hoc signed and not notarized. If macOS blocks the first
launch, right-click `Codex Pet Maker.app` and choose **Open**. Public notarized
distribution requires an Apple Developer ID certificate.
