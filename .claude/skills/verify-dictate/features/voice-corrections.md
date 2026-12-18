# Voice corrections

Spoken commands edit the current recording. "Scratch that" removes the last sentence, and "replace that with" swaps the last sentence for what follows.

## Sub-features

- `correct-scratch` removes the previous sentence.
- `correct-replace` replaces the previous sentence.

## How to get to it (user POV)

- Say "scratch that" or "replace that with ..." during a recording, with Voice corrections on in Settings.

## Driving it with dictatectl

Preconditions:

- Baseline preconditions from the index hold.
- Voice corrections is on in Settings.
- Output mode is Paste on stop, so the corrected text is what gets placed.

- **Scratch that.** Run `dictatectl target correct-scratch`, then `dictatectl dictate "Keep this sentence. Remove this one. Scratch that."`. The field contains `Keep this sentence.` and not `Remove this one`.
- **Replace that with.** Run `dictatectl target correct-replace`, then `dictatectl dictate "The meeting is on Monday. Replace that with the meeting is on Friday."`. The field reads `The meeting is on Friday.`

## Gotchas

- `say` runs sentences together quickly. If the command merges into the previous sentence, add `SAY_RATE=150`.
- With Stream live, sentences may already be typed before the command is heard, which is a different behavior. Test that path deliberately, not by accident.
