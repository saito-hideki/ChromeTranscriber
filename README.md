English | [日本語](README-ja.md)

# ChromeTranscriber

A Mac app that transcribes the audio of videos playing in Google Chrome into Japanese text in near real time.

- **Audio capture**: Uses ScreenCaptureKit to capture only Chrome's audio (no virtual device such as BlackHole needed, and sound from other apps is not picked up)
- **Transcription**: Runs WhisperKit (Whisper optimized for Apple Silicon) or, experimentally, Cohere Transcribe 2.0 locally. It is free, and your audio is never sent anywhere
- **Display**: Every few seconds, finalized sentences are appended with timestamps, while the in-progress text is shown in gray
- **Other**: Copy, save as text (⌘S), always on top, start/stop (⌘Space)

## Requirements

- An Apple Silicon Mac running macOS 14 (Sonoma) or later (translation with Apple's engine requires macOS 15 Sequoia or later; PLaMo works on macOS 14 too)
- Xcode 16 or later (`xcode-select -p` must point to Xcode)

## Build and run

```bash
cd ~/devel/ChromeTranscriber
chmod +x build_app.sh
./build_app.sh
open build/ChromeTranscriber.app
```

The first build takes a few minutes to fetch dependencies. You can also open the project in Xcode with `open Package.swift` (when run from Xcode, the screen recording permission is requested for Xcode instead).

## First launch

1. When you press "Start" (開始), you will be asked for **Screen & System Audio Recording** permission.
   Turn on ChromeTranscriber in System Settings › Privacy & Security › Screen & System Audio Recording, then restart the app.
2. The selected model is downloaded from Hugging Face (the high-accuracy model is about 630 MB, first time only).
3. Play a video in Chrome and transcription begins.

> Because the app is ad-hoc signed, **the screen recording permission may be reset every time you rebuild**. If that happens, turn it off and back on once in System Settings.

## Choosing a model

| Model | Notes |
|---|---|
| High accuracy (large-v3 turbo / about 630 MB) | Default. Compressed large-v3 turbo. Keeps up in roughly real time on M1 or later |
| High accuracy, uncompressed (large-v3 turbo) | Uncompressed version. Larger, but good speed and accuracy on a Mac |
| High accuracy, slow (large-v3 / about 950 MB) | The original large-v3 rather than turbo. Noticeably slower; if a lag warning appears, go back to turbo |
| Experimental (Cohere 2.0 / about 4 GB) | Cohere Transcribe 2.0. In the developer's own tests it makes about half as many errors in Japanese as large-v3. Needs a large download and plenty of memory |
| Experimental, light (Cohere 2.0 Nano / about 0.5 GB) | Small and fast version of the above. Weaker when languages are mixed |
| Standard (small) | Light and fast, with somewhat lower accuracy |
| Lightweight (base) | For older Macs or saving battery |

## Comparing two models (experimental)

Pick a second model from the "比較" (Compare) menu to transcribe each finalized line with it too, and see where the two results differ. The default is 比較なし (off). Picking the same model as the main one also turns it off.

- The main model works as before and goes first. The second model runs in the background after a line is finalized.
- In the timeline format, lines that differ show both results below the line with the differing parts highlighted. Punctuation, spaces, full/half width and letter case are ignored. Speech that only the second model could transcribe is shown too.
- The footer shows matching lines / compared lines. The button next to it saves only the differing lines to a text file. Normal Copy, Save and translation use the main model's text, except for the lines described next.
- When the main model returns no text, or far too little for the amount of speech, and the second model has clearly more, the second model's text is used for the line. The line is marked "比較モデルの結果で補いました" in the Timeline format, and （比較モデル） is added in Timeline Copy and Save. The Paragraphs format uses the text without a mark. If the second model hears nothing either, a line with hardly any text is removed.
- Both models stay in memory, and the load on the Mac increases. If more than about 60 seconds of audio is waiting, the comparison is skipped for that line.

## Language mode

Pick the language mode from the menu next to the model picker.

| Mode | Behavior |
|---|---|
| 日本語＋英語 (Japanese + English, default) | Transcribes in Japanese but keeps English words and sentences in English. If a segment comes back empty, it is retried with automatic language detection |
| 言語を自動判定 (Auto-detect) | Detects the language for each segment. Good for videos whose language varies or is unknown |
| 日本語のみ (Japanese only) | Fixes the language to Japanese (the previous behavior) |
| 英語のみ (English only) | Fixes the language to English. For English videos; Japanese speech may be translated into English or skipped |

## Display format

Switch between the two formats at the top right of the window. You can switch at any time, and text already transcribed is reformatted too. Copy and Save use the format currently shown.

| Format | Behavior |
|---|---|
| 時系列 (Timeline, default) | One entry per finalized line, with timestamps |
| 段落 (Paragraphs) | No timestamps. Lines are joined into paragraphs, split at long pauses, at topic-changing phrases, or at a sentence end once the paragraph is long enough. Translations are also shown per paragraph |

## Translation

Pick a target language from the translation menu (翻訳なし = no translation, Japanese, English, Chinese (Simplified), Korean, French, German, Spanish). Each finalized line is translated and shown in gray under the original. Copy and Save include the translation on the line after the original.

- Pick what translates from the 翻訳エンジン (Translation engine) menu. All engines run on the Mac, and audio and text never leave it.

| Engine | Notes |
|---|---|
| Apple翻訳 (default on macOS 15 or later) | Apple's Translation framework. Not available on macOS 14 |
| PLaMo 3 2B (about 1.8 GB) | PLaMo 3 Translate by Preferred Networks, run on the GPU with llama.cpp. Fast. macOS 14 or later |
| PLaMo 3 8B (about 5.3 GB) | The larger, more accurate version. Slower and uses more memory |

- PLaMo also gets the two lines before each line as context, so that wording stays consistent. The model is downloaded from Hugging Face the first time you translate with it, and the progress is shown next to the menu. Canceling a download starts it over the next time.
- PLaMo models are stored in `~/Library/Application Support/ChromeTranscriber/Models`. To free the space, quit the app and delete the `.gguf` file there. It is downloaded again when needed.
- PLaMo has its own license. See [License](#license) before using it for work.
- With Apple's engine, the first time you use a language pair, macOS asks to download the language. You can also manage languages in System Settings › General › Language & Region › Translation Languages.
- Lines that are already in the target language are not translated. Only lines finalized after you choose a target are translated. Lines still waiting when you change the target are left untranslated.

## Tuning

These can be changed near the top of `Sources/ChromeTranscriber/TranscriptionController.swift`.

- `maxSegmentSeconds` (15 seconds): length at which speech is force-split when someone keeps talking
- `softSegmentSeconds` (8 seconds): past this length, a short breath-like pause (`pauseWindowSeconds` 0.3 s, quieter than `pauseRelativeLevel` 25% of the segment average) is enough to split
- `maxComparisonBacklogSeconds` (60 seconds): comparisons are skipped when more audio than this is waiting for the second model
- `silenceRMS` (0.008): upper limit of the threshold for detecting silence. It drops to `silenceRelativeLevel` (15%) of the loudest sound in the audio not yet finalized, but never below `minSilenceRMS` (0.002), so a quiet speaker after a loud one is not taken for silence. Raise `silenceRMS` if segments are rarely split on videos with loud background music
- `minVoicedSeconds` (0.3 seconds): a segment with less sound than this is discarded as silence
- `minCharactersPerVoicedSecond` (4): when a segment with at least `sparseCheckSeconds` (3 seconds) of sound has less text than this, the model is assumed to have lost speech. The second model's text is used, or without a comparison model the segment is transcribed again in two halves
- `language` ("ja"): main language used by the "Japanese + English" and "Japanese only" modes
- Translation targets: add or remove cases in `TranslationTarget` in `Sources/ChromeTranscriber/LiveTranslation.swift`
- Paragraph splitting: pause lengths, paragraph lengths and topic-changing phrases are at the top of `ParagraphGrouping` in `Sources/ChromeTranscriber/ParagraphGrouping.swift`
- `mixedPrompt`: example text given to Whisper in "Japanese + English" mode to show that English should be kept as is
- `japanesePrompt` / `englishPrompt`: example text given to Whisper in the "Japanese only" / "English only" modes to encourage punctuation
- Punctuation repair: `Sources/ChromeTranscriber/Punctuation.swift` fills in Japanese 「、」「。」 that Whisper left out (spaces used in place of punctuation, and sentence endings such as 「です」)

To investigate missed speech, check the "空振り N 区間" (missed segments) count and the "無音扱い N 区間" (faint sound treated as silence) count in the footer, or run this in Terminal to see the result of each segment:

```
log stream --predicate 'subsystem == "ChromeTranscriber"'
```

## Project layout

```
Package.swift                         Dependencies (WhisperKit, FluidAudio, llama.cpp)
Sources/ChromeTranscriber/
  ChromeTranscriberApp.swift          App entry point
  ContentView.swift                   UI
  AudioCapture.swift                  Chrome audio capture and 16 kHz conversion
  TranscriptionController.swift       Segmentation and transcription
  CohereTranscriber.swift             Cohere Transcribe 2.0 (experimental)
  ModelComparison.swift               Results of comparing two models
  TextDiff.swift                      Finds where two results differ
  ParagraphGrouping.swift             Groups lines into paragraphs
  Punctuation.swift                   Fills in missing Japanese punctuation
  LiveTranslation.swift               On-device translation (engines and target languages)
  PlamoTranslator.swift               PLaMo 3 Translate (download and llama.cpp)
Resources/Info.plist                  Settings for the .app
Resources/PLaMo-LICENSE.txt           PLaMo Community License Agreement (copy)
Resources/AppIcon.icns                App icon (source: AppIcon.svg)
build_app.sh                          Script that builds the .app
```

## License

Released under the [MIT License](LICENSE). Copyright (c) 2026 Hideki Saito.

Licenses for third-party software used by this app are listed in [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES).

### PLaMo

**Built with PLaMo**

The PLaMo 3 Translate models are not covered by the MIT License but by the PLaMo Community License Agreement ([copy in this repository](Resources/PLaMo-LICENSE.txt), [original](https://huggingface.co/pfnet/plamo-3-translate-2b-GGUF/blob/main/LICENSE/en)). You accept it by using the models. The main points of the November 17, 2026 revision are below. The agreement itself is what counts.

- Commercial use, which includes use inside a company, requires [prior registration](https://forms.gle/mTL8tBLrMYXKNZD56) and is allowed only while the most recent annual revenue of you and your affiliates is not over 1 billion yen (Article 3).
- You may publish translations without saying that PLaMo made them. If they make up all or a substantial part of a book, paper or similar long publication, say in it that PLaMo was used (Article 5).
- If you give the models to others, for example inside an app, you must pass on the agreement and show "Built with PLaMo" (Article 4).

## Trademarks

Google Chrome is a trademark of Google LLC. This project is not affiliated with, endorsed by, or sponsored by Google LLC.
