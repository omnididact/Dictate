# Cancel a recording

Pressing Escape while recording throws the recording away. Nothing is typed into the field and nothing is added to History.

## Sub-features

- `cancel-escape` presses Escape during a recording.

## How to get to it (user POV)

- Press Escape while the pill shows a recording.

## Driving it with dictatectl

Preconditions:

- Baseline preconditions from the index hold.
- Output mode is Paste on stop, so nothing reaches the field before the cancel. With Stream live, sentences already typed stay put by design.

- **Start and speak.** Run `dictatectl target cancel`, `dictatectl history 1` (note the entry), `dictatectl keys right-option`, then `dictatectl say "This sentence should never appear."`.
- **Cancel.** Run `dictatectl keys escape`, wait 2 seconds, then run `dictatectl read`. The field is empty.
- **No History entry.** Run `dictatectl history 1`. It prints the same entry as before the recording.

## Gotchas

- Escape is only captured while recording. Pressed afterwards, it goes to TextEdit.
