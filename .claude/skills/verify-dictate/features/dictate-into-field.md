# Dictate into a text field

The user starts a recording with the global shortcut, speaks, and stops. The words land in the focused text field of the front app, typed live while speaking when Stream live is on, and the dictation appears in History.

## Sub-features

- `dictate-toggle` taps Right Option to start and again to stop.
- `dictate-hold` holds Right Option while speaking and releases it to stop (Hold to Talk mode).
- `dictate-live` places completed sentences in the field before the recording stops (Stream live output mode).
- `dictate-history` adds the finished dictation to History.

## How to get to it (user POV)

- Tap Right Option, speak, tap Right Option.
- With Activation set to Hold to Talk in Settings, hold Right Option while speaking.
- Click the record control in the floating pill or the menu-bar popover.

## Driving it with dictatectl

Preconditions:

- Baseline preconditions from the index hold.
- `dictatectl target <name>` reported `focused`.

- **Toggle dictation.** Run `dictatectl target dictate-toggle`, then `dictatectl dictate "The quick brown fox jumps over the lazy dog."`. The printed field text is the sentence.
- **Pill visible while recording.** Run `dictatectl keys right-option`, `dictatectl say "Testing the floating pill."`, `dictatectl shot pill-recording`, then `dictatectl keys right-option`. The screenshot shows the pill with a running timer near the bottom of the screen.
- **Live typing.** With Output mode set to Stream live, run `dictatectl keys right-option`, `dictatectl say "This is the first sentence. This is the second sentence."`, wait 1 second, run `dictatectl read` before stopping, then `dictatectl keys right-option`, wait 3 seconds, and `dictatectl read` again. The mid-recording read already contains both sentences, with the final period still held back. The read after stopping adds that period and changes nothing else.
- **Hold to talk.** In Settings set Activation to Hold to Talk. Run `dictatectl target dictate-hold`, `dictatectl keys option-down`, `dictatectl say "Holding the key while I talk."`, `dictatectl keys option-up`, wait 3 seconds, then `dictatectl read`. The field contains the sentence.
- **History.** Run `dictatectl history 1`. The newest entry matches the last dictation.

## Gotchas

- `say` must be audible to the built-in mic. A muted Mac, headphones or an external input device as the default breaks the run, and doctor catches only the mute.
- The first dictation after launch also proves the model loaded. If it returns nothing, wait 5 seconds and retry once before reporting a failure.
- Filler-only phrases such as "okay" or "um" intentionally produce no text and no History entry.
- If the user types or clicks during a run, their keys land in the target document and the run is invalid. `dictate` aborts when TextEdit loses the front.
- AppleScript `make new document` fails on this Mac with a CleanMyMac scripting error. Use `dictatectl target` instead.
