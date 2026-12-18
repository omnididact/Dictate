# Enhanced prompt

The user records a draft with Right Option + Right Command and presses the gesture again to send it to Codex or Claude Code for a rewrite. A review panel compares the rewrite with the original, and pressing the gesture once more inserts the selected version. Escape dismisses the review.

## Sub-features

- `enhance-record` records a draft that stays out of the field.
- `enhance-rewrite` sends the draft to the selected provider and shows the review.
- `enhance-insert` inserts the selected version into the field.
- `enhance-dismiss` closes the review with Escape and inserts nothing.

## How to get to it (user POV)

- Press Right Option and Right Command together to start, speak, then press them together again.
- Control-Shift-Space also works.

## Driving it with dictatectl

Preconditions:

- Baseline preconditions from the index hold.
- The provider chosen in Settings (`codex` or `claude`) is installed on `PATH` and signed in. Without it this journey must fail, with the reason recorded.

- **Record a draft.** Run `dictatectl target enhance`, `dictatectl keys chord`, then `dictatectl say "write a function that adds two numbers"`. Run `dictatectl read`. The field is still empty.
- **Rewrite.** Run `dictatectl keys chord` and wait up to 30 seconds. Run `dictatectl shot enhance-review`. The screenshot shows the review comparing the original and the rewrite.
- **Insert.** Run `dictatectl keys chord`, wait 2 seconds, then run `dictatectl read`. The field contains the rewritten prompt, not the raw draft.
- **Dismiss.** Repeat the first two steps on a fresh target, then run `dictatectl keys escape` and `dictatectl read`. The field is empty.

## Gotchas

- The rewrite calls an outside provider over the network and uses the user's quota. Run it only when the change touches this flow.
- Provider latency varies. Take the review screenshot only once the rewrite is visible, and allow up to 30 seconds.
