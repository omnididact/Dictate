# Changelog

Each release lists what changed for people who use Dictate.

## Unreleased

### Added

- Open Settings › Version history to see the installed build and read release notes offline.

### Changed

- While you dictate, the line under the pill shows the icon of the app your words are going into instead of an arrow.
- The pill says “Still working” when live text stops coming while you speak.

### Fixed

- Pressing the dictation shortcut no longer shows “Loading model…” and makes you wait every so often. The model now stays loaded by default instead of unloading after a period of idle time, and it is no longer unloaded on routine memory-pressure warnings, only when macOS is critically short of memory and you chose an idle timeout. If you set a timeout earlier, you can switch it to Never in Settings › Local engine › Unload when idle.
- The cursor no longer ends up one character before the end of your dictation (usually in front of the final period) in apps where Dictate types through Accessibility, such as Notes, Mail and TextEdit.
- A transcription that fails no longer loses what you said. Dictate copies the text it had so far and keeps the recording, and “Retry last recording” in the menu bar transcribes it again.
- History keeps your last 500 dictations instead of silently dropping everything after 40, and says so in Settings.
- An enhanced prompt no longer loses its first words when you moved between text fields before switching to prompt mode.

## 1.1.0

### Fixed

- Question marks, exclamation marks and commas no longer appear in the middle of sentences after a pause or during long dictations.
- Live typing no longer loses words when focus moves to another field, no longer stops for good after one failed write, and keeps up when a web or Electron text box redraws itself.
- Live typing no longer types the same text twice when Dictate attaches to a field after it started typing.
- Live typing is no longer silently turned off by switching prompt mode on and back off while recording.
- When live typing can't finish, Dictate pastes or copies only the part it didn't type, instead of the whole text.
- Live typing never types into password fields, and no longer runs half-dictated commands in terminals by sending a line break.
- Undo now refuses to delete anything when the text changed after it was typed, instead of deleting whatever was in front of the cursor.
- Right Option + Delete goes back to deleting a word as soon as you type something else after a dictation.
- Pasting puts back whatever was on your clipboard before.
- "Scratch that", "replace that with" and "actually make it" only work as commands at the start of a sentence, so they no longer delete words from ordinary speech.
- Real repeated words such as "that that" are kept, and removing "um" no longer leaves a stray comma.
- Learn corrections only learns likely mishearings, not changes of mind or edits to common words.
- The microphone turns off as soon as you stop recording.
- Pressing the shortcut while Dictate is still transcribing starts the next recording when it finishes, instead of being ignored. Escape (or ✕ on the pill) cancels transcribing and copies what was heard.
- Connecting AirPods or another audio device mid-dictation keeps your chosen microphone and no longer ends the recording.
- Sleeping the Mac or switching users while recording stops the recording and copies the text.
- The start of the first word is less likely to be cut off.
- Hold Space to mute no longer swaps the order of letters typed quickly after a space.
- A damaged voice model can be downloaded again from the error message.
- One unreadable entry no longer erases all of History.
- Enhance prompt finds Codex and Claude Code installed with nvm, Volta, asdf, mise, pnpm or Bun, and shows the tool's own error message when it fails.
- Pausing media resumes only the app that was paused.
- Settings carry over from builds that used the old bundle ID. Microphone and Accessibility access must be granted again.

### Changed

- The pill shows which app and field your words are going to, and warns when live typing has stopped or there is no text field.
- The pill shows "Loading model…" while the voice model loads, and keeps the model loaded for 30 minutes by default instead of 5.
- The pill's Undo button now appears after a paste, and failures show what went wrong with a Fix button where one helps.
- Dictate warns in the menu and in Settings when Accessibility access is off, and setup can finish in Copy only mode without it.
- The prompt review window's keys only act in the app you were working in.
- Settings use plainer wording, and the Streaming tab is now called Output.
- VoiceOver announces when Dictate starts listening, pastes, copies or hits an error, and reads the Settings switches correctly.
- The waveform and glow animations use much less CPU.
- When an update is found, Dictate adds a dot to its menu-bar icon, an "Update to Dictate…" row to the menu and a notification, instead of opening an update window behind your other apps. It now checks every 4 hours instead of once a day.

## 1.0.0

First public release.

- A setup window walks through microphone access, Accessibility access, and the voice model download.
- Dictate downloads the voice model on first launch, resumes a download that stopped, and checks every file before it uses the model.
- Dictate checks for updates and can install them on its own.
- Choose the model and effort for enhanced prompts in Settings, or from the review window.
