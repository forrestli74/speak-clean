# SpeakClean

Dictation for macOS. Capture audio, transcribe on-device, clean up filler words with DeepSeek (`deepseek-flash`), paste into the active app.

## Download

[**Download SpeakClean.dmg** (latest)](https://github.com/forrestli74/speak-clean/releases/latest/download/SpeakClean.dmg)

### First-time install

1. Open the DMG and drag `SpeakClean.app` to `Applications`.
2. In `/Applications`, **right-click** `SpeakClean.app` → **Open**. Click **Open** in the "Apple cannot verify..." dialog. (One-time per install — standard macOS flow for apps not on the App Store.)
3. On first launch, grant:
    - **Microphone** permission (prompted automatically)
    - **Accessibility** permission (required for the global hotkey and paste — add SpeakClean in System Settings → Privacy & Security → Accessibility)

### Updates

Download the new DMG from the same URL and drag the new `.app` into `/Applications`, replacing the old one. Your permission grants carry over automatically — no re-granting needed.

### Requirements

macOS 26+, Apple Silicon, and a DeepSeek API key (`DEEPSEEK_API_KEY`).

## How it works

Press the configured shortcut (default: `option+space`) to start recording. macOS captures microphone audio and transcribes it using one of three engines (selectable in **Settings…**):

- **Apple SpeechAnalyzer (On-Device)** (default): streaming recognition while you speak.
- **Qwen-Audio-3.1-ASR-Flash**: low-latency streaming over DashScope (`~/.dashscope/api_key`, `DASHSCOPE_API_KEY` in `~/.env`, or Settings). Audio is sent to the configured DashScope endpoint.
- **Qwen3-ASR 1.7B (Local)**: runs locally with a warm `llama-server` (`~/asr-models/qwen3-asr-1.7b/Qwen3-ASR-1.7B-Q8_0.gguf`, `llama.cpp` installed). Audio stays on this Mac; about 1 GB RAM stays warm while selected.

Press the shortcut again to stop — the raw transcript is sent to DeepSeek (`deepseek-flash`, non-thinking mode) for filler-word, self-correction, punctuation, and list cleanup, then pasted into whatever app has focus. Each engine uses its lowest-latency path: streaming audio during recording when supported, and a pre-warmed server for the local model.

## Setup

Provide your DeepSeek API key in any of these ways (checked in order):

1. Open the menu-bar icon → **Settings…** and paste it into **API Key**, or
2. Set `DEEPSEEK_API_KEY=sk-...` in your `~/.env` file (or environment).

The menu-bar icon shows readiness. Click it for Settings (change shortcut, DeepSeek model, API key, or toggle Debug Mode) and a Reset action if something needs re-checking.

## Debug Mode

Enable **Debug Mode** in **Settings…** (or via `defaults write local.speakclean debugMode -bool true`) to save each recording locally under `~/Library/Application Support/SpeakClean/Debug/<timestamp>/`:

- `audio.wav` — PCM audio captured and sent to `SpeechAnalyzer`
- `transcript.txt` — raw speech-to-text transcript
- `cleaned.txt` — cleaned output returned by DeepSeek
- `metadata.json` — model, locale, dictionary, timings, raw/cleaned text, and any error

Click **Open Debug Folder…** in **Settings…** to inspect recordings in Finder. Debug folders and transcription history entries older than 7 days are automatically removed.

## Development

See `CLAUDE.md` for architecture, build instructions, and design decisions. Pure Swift Package Manager project — `swift build`, `swift test`. Requires Swift 6.2+, macOS 26+, Apple Silicon.
