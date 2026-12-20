# Inline AI dictation editing + pause-triggered live preview

## Goal

One recording, one shortcut: dictate content, optionally speak inline edit
instructions at any point, see raw + edited partial text in a floating HUD,
press the shortcut again to finish. Final result is pasted once.

```
press H → speak → raw partial in HUD
  pause > X s → VAD triggers preview refresh from current transcript
  user speaks edits / more content
  pause > X s → next preview
press H → final transcript → final result → paste once
```

## Settings

- **Inline Edit Preview** toggle (default on).
  - On: new prompt + pause-triggered previews.
  - Off: old one-shot `TextCleaner.clean` with the original prompt; HUD still
    shows live raw partial text.
- **Preview pause** slider `0.3...3.0 s` (default `0.3 s`, stored in
  `previewPauseSeconds`). Read at recording start.

## VAD

- Conservative energy RMS VAD with hysteresis and one configurable silence
  length. Below the keep threshold for that length ends the speech run and
  fires `.paused`; there is no separate hangover and VAD pause timer.
- Runs in parallel on copies of converted audio buffers off the realtime tap.
  It never mutates, slices, gates, or finalizes the STT input stream. No
  `finalizeThrough` calls during recording. Wired into both Apple
  `Transcriber` and shared `Microphone16kCapture` (Qwen cloud + local Qwen3).
- VAD events are timing only: `.speechStarted` and `.paused(duration:)`.
  Recording ends only on explicit shortcut press.
- Default thresholds (normalized 0...1): start RMS `0.012`, keep RMS `0.0072`,
  20 ms frames, 300 ms configurable silence length.

### Benchmark

Corpus: 12 local debug recordings from
`~/Library/Application Support/SpeakClean/Debug/` totaling `123.95 s`
(16 kHz mono PCM). VAD candidates measured over 30 corpus passes; STT measured
with `SpeechAnalyzer` + `DictationTranscriber(locale: en_US,
reportingOptions: [.volatileResults])` via `SpeechAnalyzer(inputAudioFile:...)`
on the same 12 files.

| Candidate | CPU per audio second | Real-time factor | Notes |
|---|---:|---:|---|
| Peak amplitude | 7.77 µs | 128,698x | cheapest, noise-sensitive |
| Mean absolute | 7.43 µs | 134,591x | similar cost |
| RMS | 7.35 µs | 136,024x | standard |
| RMS + ZCR | 15.51 µs | 64,462x | ~2x cost, extra gate |
| RMS + hysteresis (chosen) | 6.83 µs | 146,442x | production state machine |
| Apple `SpeechDetector` | n/a | n/a | crashed (`SIGTRAP`) in file-mode analyzer during evaluation |

STT on same corpus: CPU `0.319 s` for `123.95 s` audio (`2.57 ms` CPU per
audio second, `388.8x` realtime CPU), wall `3.882 s` (`31.3 ms` per audio
second). Chosen VAD cost ≈ `0.27%` of STT CPU and ≈ `0.02%` of STT wall time.

Chosen: **RMS + hysteresis**. Negligible compute vs STT, best robustness of
lightweight candidates. (Benchmark sanity run used the earlier 1.2 s pause
setting; compute cost is independent of silence length.)

## STT partial/snapshot behavior

Observed with `SpeechAnalyzer` file mode and live streaming:

- Volatile results arrive during recording; text is cumulative for the current
  un-finalized utterance and can revise earlier words.
- Final results are emitted only when recording finalizes (no intermediate
  finals during pause silence). Therefore previews use the current volatile
  snapshot at the pause; the final call always uses the final STT transcript.
- `Transcriber` now forwards each volatile/final result as
  `TranscriptUpdate(committed:volatile:)`. HUD raw text = trimmed partial.
- Qwen-Audio cloud forwards `result-generated` sentences as partial updates
  (sentence_end=false is volatile; sentence_end=true commits the sentence).
- Local Qwen3-ASR is batch-only: at each VAD pause the transcriber builds a
  WAV snapshot from captured PCM and asks the warm `llama-server` for the
  transcript so far, then feeds it through the same preview pipeline. Final
  stop still transcribes the complete WAV through the normal provider path.
- Preview requests are debounced `150 ms` after `.paused` / volatile updates,
  cancelled on `.speechStarted`, and guarded by a generation counter plus
  snapshot equality so stale LLM responses never overwrite newer text.
- On final stop, if the last preview transcript string equals the final
  transcript string, that preview result is reused; otherwise a final inline
  call runs.

## LLM prompt / call format

`TextCleaner.inlineUpdate(previousResult:transcript:dictionary:model:apiKey:url:)`
sends the same DeepSeek Chat Completions envelope as `clean` (`deepseek-flash`,
`temperature: 0`, `stream: false`, `thinking: disabled`), with:

- system: `TextCleaner.inlineInstructions(dictionary:)`
- user:

```
<previous_result>
<last result shown to the user>
</previous_result>

<transcript>
<full raw STT transcript so far>
</transcript>
```

Prompt rules:

- `previous_result` = last partial result shown to user (empty initially).
- `transcript` = full raw speech so far, authoritative if volatile text revised.
- User speech may be dictation content, an edit instruction about
  `previous_result`, both, or a self-correction.
- The keyword `"edit"` usually introduces an edit instruction, but not always:
  it can be ordinary content (`send it to the edit team`), and edits can occur
  without it (`actually 4`, `make it shorter`). When unsure, keep as content.
  Never treat keyword as a hard split; output only final text.
- Includes cleanup rules (fillers, self-corrections, punctuation, numbers,
  lists), edit handling, examples, and dictionary preservation block.

## Files

- `Sources/SpeakCleanCore/VoiceActivityDetector.swift` — VAD, events, monitor
- `Sources/SpeakCleanCore/Transcriber.swift` — volatile/final transcript
  updates, VAD attachment
- `Sources/SpeakCleanCore/PCM16Capture.swift` — VAD attachment + in-memory WAV
  snapshot encoder for local Qwen previews
- `Sources/SpeakCleanCore/QwenASRTranscriber.swift` — partial sentence updates
  + VAD attachment
- `Sources/SpeakCleanCore/Qwen3LocalASR.swift` — partial transcription at pause
  + VAD attachment
- `Sources/SpeakCleanCore/TextCleaner.swift` — inline prompt + call, old prompt
  unchanged
- `Sources/speak-clean/PreviewHUD.swift` — non-activating floating HUD
- `Sources/speak-clean/RecordingCoordinator.swift` — preview pipeline, final
  reuse, old/new toggle handling
- `Sources/speak-clean/PersonalLibrary.swift` — new settings/defaults
- `Sources/speak-clean/SettingsView.swift` — toggle + pause slider

## Non-goals

- No auto-stop/silence end; no VAD audio gating; no hard keyword parsing.
- No second shortcut or post-paste adjust window.
- No streaming LLM tokens; no selection/AX rewrite.
