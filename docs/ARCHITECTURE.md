# Architecture

Dictate records the microphone, transcribes the audio on the Mac, and types the text into the app you were using. This page follows one dictation through the code.

## From microphone to text field

```mermaid
flowchart LR
	Key[Right Option] --> Hotkeys
	Hotkeys --> AppState
	AppState --> Session[DictationSession]
	Mic[Microphone] --> Recorder[AudioRecorder]
	Recorder -->|16 kHz samples| Preview[LivePreview]
	Recorder --> Session
	Recorder --> Meter[SpeechMeter]
	Session --> Preview
	Preview -->|audio window| Engine[ParakeetEngine]
	Engine -->|text| Stabilizer[PreviewStabilizer]
	Stabilizer -->|committed sentences| Cleanup[SpeechCleanup and TranscriptFormatting]
	Cleanup --> Typer[LiveTyper or TextInjector]
	Typer --> Field[Focused text field]
	Session --> Pill[Floating pill]
```

1. `HotkeyManager` sees Right Option and tells `AppState` to start a dictation session.
2. `AppState` records which app and text field should receive the text, then starts `DictationSession`.
3. `AudioRecorder` captures 16 kHz mono audio. `SpeechMeter` runs libfvad on the same audio to tell speech from silence.
4. While you speak, `LivePreview` sends the recent audio to `ParakeetEngine` a few times a second. The engine returns the text for that audio. `PreviewPacing` decides when a pause settles the text, when it gets its period, and when the preview counts as stalled.
5. `PreviewStabilizer` compares each new result with the last one. Words that stopped changing become committed sentences. The rest stay in the pill as a preview.
6. `SpeechCleanup` applies voice corrections such as "scratch that" and removes filler words. `TranscriptFormatting` applies the dictionary and the casing for the front app.
7. In **Stream live** mode, `LiveTyper` types each committed sentence into the field as it arrives. In **Paste on stop** mode, `TextInjector` pastes the whole text when you stop.
8. When you stop, `DictationSession` takes the preview's draft, which transcribes only the audio the preview had not finished. `PreviewStabilizer` merges that final text with what was already typed, and Dictate fixes the field if they differ.

## Folders

`Sources/ParakeetCore` loads the Parakeet Core ML models and runs the decoder. It knows nothing about the app. You can test it with audio files alone.

`Sources/Dictate/App` holds `AppState`, the one object that owns the app's state, split across files by concern: recording, live typing, prompts, delivery, history, settings, and system events. `DictateApp.swift` sets up the menu bar item and windows. `Updates.swift` starts Sparkle.

`Sources/Dictate/Audio` captures the microphone and detects speech. `SpaceMute` mutes the microphone while you hold Space during a dictation. `MediaController` pauses music and video while you talk.

`Sources/Dictate/Dictation` turns audio into final text. `DictationSession` runs one recording from microphone to result, `LivePreview` drives the engine while you speak, `PreviewPacing` holds the pause and stall rules, `PreviewStabilizer` decides what is committed, and `SpeechCleanup` and `TranscriptFormatting` shape the words.

`Sources/Dictate/Typing` puts text into other apps through the Accessibility API and synthetic key presses. `InputFieldResolver` finds a text field when none has focus. `TargetRouting` follows or locks the destination when you click elsewhere. `Selection` reads selected text for voice edits.

`Sources/Dictate/Hotkeys` listens for the global shortcuts and the keys used while a prompt review is open.

`Sources/Dictate/Prompt` sends a draft to the `codex` or `claude` command-line tool and shows the review window. `PromptWorker` keeps one tool process ready so the rewrite starts faster.

`Sources/Dictate/Model` owns the voice model. `SpeechModel` downloads, loads, unloads and repairs it, and keeps it in memory while anything is using it. `ModelDownload` fetches it from Hugging Face. `ModelManifest.swift` lists every file with its size and SHA-256 hash, and the download checks each file against it.

`Sources/Dictate/UI` has the floating pill, the menu bar popover, the Settings window, and the setup window.

## Design decisions

The model runs in-process on Core ML. A server process or a cloud API would add a network hop and a privacy question for every word.

Sentences are committed only after their words stop changing. Text already typed into another app is expensive to take back, so Dictate waits a moment rather than typing a guess and fixing it.

The app has no Xcode project. `swift build` builds it, and `scripts/build_app.sh` wraps the binary into `Dictate.app`.
