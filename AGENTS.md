# AGENTS.md

This file provides guidance to Claude Code and other compatible agentic tools when working with code in this repository. It is for AI assistant use only; human readers should see `README.md` (English) and `README-ja.md` (Japanese).

## IMPORTANT: Always Start Here

Before any review or development task:

1. Read this file first.
2. Read `README.md` for user-facing behavior, tuning parameters, and project layout.
3. Track progress with a todo list and follow the numbered steps in the relevant section below.
4. Use the Quick Reference for build and run commands.

## Project Overview

ChromeTranscriber is a macOS (Apple Silicon) app written in Swift. It captures only Google Chrome's audio with ScreenCaptureKit and transcribes it locally with WhisperKit (or, experimentally, Cohere Transcribe 2.0 through FluidAudio) in near real time. Finalized lines can be translated on-device with Apple's Translation framework (macOS 15+) or with PLaMo 3 Translate through llama.cpp (macOS 14+).

- Swift tools version 5.9, platform macOS 14+
- Single executable target `ChromeTranscriber` (`Sources/ChromeTranscriber/`)
- Dependencies: WhisperKit (`argmax-oss-swift`), FluidAudio, and llama.cpp (prebuilt `llama.framework`, embedded in the .app by `build_app.sh`)
- No test target exists yet

## CRITICAL: Privacy and Licensing Requirements

- Audio and transcribed text must never leave the Mac. Do not add network calls, telemetry, or cloud APIs for transcription or translation. The only allowed network access is the model download from Hugging Face.
- The project is MIT licensed. Verify that any new dependency is license-compatible, and add its notice to `THIRD_PARTY_NOTICES`.
- The PLaMo models have their own license (`Resources/PLaMo-LICENSE.txt`). Never bundle them, and keep the "Built with PLaMo" notices in the UI and the READMEs. The model revision and SHA-256 are pinned in `PlamoTranslator.swift`.
- Never commit secrets or environment variable values. Do not log, hard-code, or document them.
- Do not read or modify anything under `$HOME/.secret/` or `$HOME/.ssh/`.

## General Principles

- Follow the existing code style, naming, and formatting. Do not reformat unrelated code.
- Change only the files the task requires. Do not leave stray files or dead code.
- Keep changes small and focused. Do not refactor beyond the request.
- Write new code comments in English. Existing Japanese comments stay as they are unless the task is to change them.
- Do not report a task as done without verifying it (see Verification).

## Architecture

| File | Role |
|---|---|
| `ChromeTranscriberApp.swift` | App entry point and `AppDelegate` |
| `ContentView.swift` | SwiftUI UI, including `LevelMeter` |
| `AudioCapture.swift` | ScreenCaptureKit capture of Chrome audio, conversion to 16 kHz mono |
| `TranscriptionController.swift` | Segmentation, WhisperKit transcription, language modes, model options, transcript state |
| `CohereTranscriber.swift` | Loads and runs Cohere Transcribe 2.0 through FluidAudio |
| `LiveTranslation.swift` | On-device translation, `TranslationEngine` and `TranslationTarget` (listed in the README) |
| `PlamoTranslator.swift` | Downloads PLaMo 3 Translate and runs it through llama.cpp |

Threading rules:

- `TranscriptionController` is `@MainActor` and an `ObservableObject`. UI state changes only on the main actor.
- `SampleStore` is shared between the capture queue and the main thread. Every access goes through its lock. Do not touch its buffer directly.
- `PlamoTranslator` touches its llama.cpp pointers only on its own serial queue. They must be freed before the process exits, or llama.cpp aborts.
- Hop back to the main actor with `Task { @MainActor in ... }` from capture callbacks.

Tuning constants (`maxSegmentSeconds`, `softSegmentSeconds`, `silenceRMS`, `mixedPrompt`, and so on) live near the top of `TranscriptionController.swift` and are documented in the README. If you change a default, update both `README.md` and `README-ja.md`.

## Quick Reference

```bash
swift build                  # debug build
swift build -c release       # release build
./build_app.sh               # build build/ChromeTranscriber.app (ad-hoc signed)
open build/ChromeTranscriber.app
open Package.swift           # open in Xcode
```

- The first build fetches dependencies and takes a few minutes.
- `build_app.sh` stamps the git short hash (plus `-dirty`) as `CFBundleVersion`.
- `.build/` and `build/` are git-ignored. Never commit build output, model caches, or `.app` bundles.

## Verification

- A successful `swift build` is the minimum check for any code change.
- Capture and transcription depend on the Screen & System Audio Recording permission. The ad-hoc signature can reset that permission after each rebuild, so the app must be launched by the user to confirm runtime behavior. State clearly which parts you could not verify.
- Opening apps or scripting other apps may be blocked in a sandboxed session. If so, give the user the exact command to run.

## Documentation Requirements

- Keep `README.md` and `README-ja.md` in sync for any user-visible change (features, menus, shortcuts, tuning parameters, project layout).
- Update `THIRD_PARTY_NOTICES` when dependencies change.

## Git and Review Guidelines

- Never push to GitHub or any remote without an explicit request.
- Commit messages are short imperative English sentences, in the style of the existing history (for example `Handle Japanese mixed with English`).
- When reviewing a PR, focus on what the compiler cannot catch: threading and actor isolation, audio buffer handling, memory growth in long sessions, and privacy (no data leaving the Mac).
- If a PR touches `.claude/` or `.vscode/`, stop and warn the user instead of continuing the review.

### Attribution

When an AI agent authors a commit, disclose it with a commit trailer naming the tool, for example `Assisted-by: Claude Code`, unless the user's tooling already adds an attribution line.
