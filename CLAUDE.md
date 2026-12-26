# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What is this?

speak-clean is an open-source macOS menu bar app (Apple Silicon, macOS 26+) that captures mic audio, transcribes via Apple's on-device `SpeechAnalyzer` (with `.punctuation` enabled), Alibaba DashScope's streaming `Qwen-Audio-3.1-ASR-Flash`, or local `Qwen3-ASR 1.7B` via a warm `llama-server` (all selectable in Settings), cleans filler words via DeepSeek (`deepseek-flash`, non-thinking mode), and pastes the result into the active app.

## Build & Run

```bash
# Provide your DeepSeek API key via ~/.env (DEEPSEEK_API_KEY=sk-...),
# process environment, or the Settings window (menu bar → Settings…).
# Optional model override via Settings or CLI:
# defaults write local.speakclean deepseekModel "deepseek-flash"

swift build                           # debug build
swift build -c release                # release build
swift run speak-clean                 # run as menu bar app
scripts/install.sh                    # build, sign ('SpeakClean Dev'), replace /Applications/SpeakClean.app, relaunch
swift test --skip TextCleanerIntegrationTests   # unit tests (default; skip live DeepSeek calls)
swift test --filter TextCleanerIntegrationTests # integration tests (only when explicitly requested)
swift test --filter AppControllerTests
```

Requires **Swift 6.2+**, **macOS 26.0+**, Apple Silicon, and a `DEEPSEEK_API_KEY`. Pure SPM project — no Swift package dependencies, no Xcode project file.

## Architecture

Two targets plus tests:

- **`speak-clean`** (executable): menu bar UI, hotkey, recording orchestration.
  - `SpeakCleanApp.swift` — `@main` SwiftUI app. Two scenes: `MenuBarExtra` (menu with Settings…/Edit Dictionary/Reset/Quit) and `Settings` hosting `SettingsView`. `.accessory` activation policy set in `init()` before the scene renders.
  - `SettingsView.swift` — Tabbed SwiftUI Settings window: **General** (press-to-record Dictate shortcuts with "Add another", Speech-to-Text engine picker for Apple SpeechAnalyzer, Qwen-Audio-3.1-ASR-Flash with DashScope region/custom endpoint & optional API key, and local Qwen3-ASR 1.7B, DeepSeek Cleanup Model & optional API Key `SecureField`, Debug Mode toggle, "Open Debug Folder…", and "Reset to Defaults") and **Transcriptions** (scrollable history of final transcriptions from the last 7 days with date/time, search filter, and one-click Copy). Apply-on-commit: shortcut capture triggers `coordinator.reinstallHotkey()`; provider/endpoint/model/API key triggers `coordinator.reset()`; debug mode toggles immediately.
  - `Shortcut.swift` — `ModifierKey` (Left/Right + `Fn` + legacy side-agnostic), `ShortcutKey` (keyboard keys + extra mouse buttons), `Shortcut` parsing/formatting/validation (alphanumeric-only, reserved system shortcuts, duplicates), and `ShortcutMatcher` runtime state machine (including clean tap-release detection for modifier-only shortcuts and multi-modifier chords).
  - `ShortcutRecorderView.swift` — `ShortcutCaptureSession` state machine, `KeycapPill` badges, and `ShortcutRecorderField` press-to-record control using a temporary local `NSEvent` monitor.
  - `RecordingCoordinator.swift` — `@Observable @MainActor` class. Owns the `AppController`, `RecordingPhase` (`.idle` / `.recording` / `.processing`), the global/local hotkey `NSEvent` monitors (backed by `ShortcutMatcher`), `isCapturingShortcut` pause flag, optional per-recording `DebugRecordingSession`, and the per-press record/stop/paste Task. `reinstallHotkey()` lets the Settings view apply shortcut changes without restarting the app.
  - `AppController.swift` — `@Observable @MainActor` 2-state machine (`.ready` / `.notReady(reason:)`). Owns the Apple `Transcriber`, cloud `QwenASRTranscriber`, and local `Qwen3LocalASRTranscriber`. One public action: `reset()` re-runs availability checks.
  - `AvailabilityChecker.swift` — `runAvailabilityChecks(cleanupModel:apiKey:sttProvider:dashscopeApiKey:dashscopeBaseURL:)` free function. Checks, in order: DeepSeek API key present → `GET https://api.deepseek.com/models` reachable, key accepted, and configured model listed → (if Qwen ASR selected) DashScope API key present and `<baseURL>/models` reachable/accepted → (if local Qwen3-ASR selected) model files + `llama-server` present and warm server healthy → mic permission → (if Apple native STT selected) `DictationTranscriber.supportedLocale` → `AssetInventory.assetInstallationRequest`. Any failure produces a user-facing reason string.
  - `PersonalLibrary.swift` — `AppConfig`: UserDefaults-backed `shortcut`/`shortcuts`, `sttProvider` (key `sttProvider`, default `.appleNative`), `dashscopeApiKey` (key `dashscopeApiKey`), `dashscopeBaseURL` (key `dashscopeBaseURL`), `cleanupModel` (key `deepseekModel`, default `deepseek-flash`), optional `apiKey` (key `deepseekApiKey`), and `debugMode` (key `debugMode`, default `false`), `defaultShortcut` / `defaultSTTProvider` / `defaultCleanupModel` / `defaultDebugMode` constants (source of truth for registered defaults and the Reset button), `parse(_:)` shortcut string parser, dictionary file at `~/Library/Application Support/SpeakClean/dictionary.txt`, debug directory at `~/Library/Application Support/SpeakClean/Debug/`, history file at `~/Library/Application Support/SpeakClean/history.json`, `loadDictionary()` helper.
- **`SpeakCleanCore`** (library): reusable core.
  - `Transcriber.swift` — `@MainActor` streaming session around `SpeechAnalyzer` + `DictationTranscriber` (with `transcriptionOptions: [.punctuation]`). `start(audioOutputURL:)` installs an `AVAudioEngine` tap that converts PCM buffers and yields `AnalyzerInput` into an `AsyncStream` (and optionally mirrors converted buffers to a WAV file via `AudioFileWriter` in debug mode); `stop()` finalizes and returns the accumulated text; `cancel()` aborts.
  - `QwenASRTranscriber.swift` — `STTProvider`, `DashScopeEndpointPreset`, stateless `QwenASRClient` (maps the HTTP base URL to `wss://<host>/api-ws/v1/inference`, builds `run-task`/`finish-task` frames, maps dictionary entries to DashScope instant hotwords), and `@MainActor QwenASRTranscriber` (streams 16 kHz mono PCM chunks over DashScope's WebSocket API for `qwen-audio-3.1-asr-flash-streaming` while recording; accumulates `sentence_end=true` results and finishes immediately after `finish-task`).
  - `Qwen3LocalASR.swift` — `Qwen3LocalASRConfiguration` (resolves `~/asr-models/qwen3-asr-1.7b` or `QWEN3_ASR_DIR`, and `llama-server` from PATH/Homebrew or `QWEN3_ASR_SERVER`), `Qwen3LocalASRClient` (OpenAI-compatible `/v1/chat/completions` audio request), `Qwen3LocalASRService` (actor that keeps a warm `llama-server` child process alive on a free localhost port; starts/health-checks once, stopped when switching providers or quitting), and `@MainActor Qwen3LocalASRTranscriber` (captures 16 kHz mono PCM and transcribes pause-delimited segments while recording; `stop()` waits only for the last one, and `partialTranscript()` (pause previews) reuses finished segments and transcribes only the open one; also runs the model on silence at start to page it back in).
  - `PauseSegmenter.swift` — energy-based cutter (pause ≥ 0.7 s after ≥ 8 s, forced cut at 20 s) with a threshold relative to the loudest frame, so quiet mics are not dropped.
  - `PCM16Capture.swift` — shared `@MainActor` 16 kHz mono PCM microphone capture for non-Apple backends: converts/streams PCM chunks to a callback and optionally mirrors to a debug WAV.
  - `DebugRecorder.swift` — `AudioFileWriter` (thread-safe serial-queue 16-bit PCM WAV writer) and `DebugRecordingSession` (creates timestamped per-recording artifact folders containing `audio.wav`, `transcript.txt`, `cleaned.txt`, and `metadata.json`, and prunes folders older than 7 days).
  - `TranscriptionHistory.swift` — `TranscriptionEntry` and `TranscriptionHistoryStore` (JSON-backed store of final transcriptions with automatic 7-day retention pruning).
  - `TextCleaner.swift` — caseless enum that POSTs to DeepSeek's OpenAI-compatible `https://api.deepseek.com/chat/completions` endpoint with `thinking: {"type": "disabled"}` and `temperature: 0`. `clean(_:dictionary:model:apiKey:url:)` defaults to `TextCleaner.defaultModel = "deepseek-flash"`. `resolveAPIKey(override:environment:dotEnvURL:)` checks Settings override → `DEEPSEEK_API_KEY` env → `~/.env`. `instructions(dictionary:)` exposes prompt-building for unit tests.

## Data flow

Press shortcut → selected backend starts capturing immediately. Apple streams buffers into `SpeechAnalyzer`; Qwen cloud streams PCM chunks over WebSocket while recording; local Qwen3 sends each pause-delimited segment to the already-warm `llama-server` while recording. A DeepSeek connection is opened at record start. Press shortcut again → backend returns raw text → `TextCleaner.clean(raw, dictionary:model:apiKey:)` POSTs to DeepSeek → `pasteText(cleaned)` via `NSPasteboard` + Cmd+V.

## Failure model

**One recovery mechanism: Reset.** Any error during availability checks, recording, or cleanup transitions `AppController` to `.notReady(reason:)`. The hotkey becomes a no-op; the menu shows the reason as a disabled top item. User clicks "Reset" → `AppController.reset()` re-runs all availability checks. No per-error fallback paths, no auto-retry.

Reasons surfaced by the availability checker are actionable — e.g. `"DeepSeek API key missing. Add DEEPSEEK_API_KEY to ~/.env or Settings."` or `"DeepSeek API key rejected. Check DEEPSEEK_API_KEY in ~/.env or Settings."`.

## Key design decisions

- **Headless AppKit / SwiftUI menu bar** — `.accessory` activation policy, no dock icon.
- **Cloud DeepSeek (`deepseek-flash`, non-thinking) for cleanup** — replaced local Ollama + Gemma 4 E2B (archived at git tag `archive/ollama-local`) after benchmarking showed `deepseek-flash` with thinking disabled passes 18/18 prompt tests deterministically in ~0.5s at ~$0.00005/dictation with zero local RAM/disk/Ollama setup.
- **API key resolution order** — Settings override → `DEEPSEEK_API_KEY` env → `~/.env`, so Finder-launched `.app` bundles (which don't inherit shell dotfiles) work seamlessly with `~/.env`.
- **Streaming STT (Apple-native), not batch** — `AVAudioEngine` tap feeds `SpeechAnalyzer` live. No `AVAudioRecorder`; WAV files are written only when Debug Mode is enabled (mirroring converted PCM buffers asynchronously on a background queue).
- **Lowest-latency method per STT option** — Apple streams on-device; Qwen cloud uses the real-time `qwen-audio-3.1-asr-flash-streaming` WebSocket path (audio streamed while speaking, not uploaded after stop); local Qwen3 keeps a warm `llama-server` process to avoid the ~7 s cold model load on every dictation (warm inference ~0.4 s).
- **Stateless single-turn cleanup request** — no conversation state carries across utterances; the shared system prompt benefits from DeepSeek's automatic prefix caching.
- **Dictionary is read at each recording** — cheap, always fresh, no file watcher.
- **`TextCleaner` is a caseless enum (no instance, not @MainActor)** — it's a stateless HTTP client; `URLSession` is thread-safe.
- **No CLI mode** — removed when we switched off whisper.cpp. If debugging is needed later, add a file-driven harness then.
- **`AnalysisContext.contextualStrings` is not wired yet** — per the design spec, the attachment point on `SpeechAnalyzer` wasn't confirmable from the docs. The dictionary is injected only into the cleanup prompt. STT-side biasing can be added later if accuracy on dictionary words turns out to be the bottleneck.

## App icon

Authored in `scripts/render-icon.swift` (SwiftUI `ImageRenderer`, 1024 px canvas, squircle + gradient + the menu-bar glyph). Regenerate with `scripts/build-icon.sh` — writes `Resources/AppIcon/icon-1024.png` and `Resources/AppIcon/AppIcon.icns`, both committed. `scripts/build-app.sh` copies the `.icns` into the bundle; it is not built at `swift build` time.

## Worktrees

Git worktrees should be created in `.worktrees/` directory.

## Files

- `idea.md` — Historical living document from early iterations.
- `docs/superpowers/specs/` — Design specs across the project's evolution (note: cleanup engine is now DeepSeek cloud-only; prior local Ollama + Gemma era is archived at tag `archive/ollama-local`).
