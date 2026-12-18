# Dictate verification map

This directory is the maintained source for verifying Dictate's user-facing behavior. Read the index before driving the app, then use the matching feature file as the recipe.

## Baseline preconditions

- `dictatectl launch` has started this repo's build, and `dictatectl doctor` reports no `FAIL`.
- Settings are the user's own, restored by cleanup. Recipes that need a setting say so and set it through the Settings window, then cleanup restores the snapshot.
- Default activation mode is **Toggle**: tap Right Option to start, tap again to stop.
- A blank TextEdit document from `dictatectl target <name>` is the focused field.

## Driving conventions

- Every command is `dictatectl <command>` from the repo root.
- Speak plain common words. The speech path is real, so unusual names make a run flaky for reasons unrelated to the change.
- Compare transcripts case-insensitively and ignore punctuation, unless the feature under test is punctuation or casing.
- Run `dictatectl cleanup` after every run, including failed ones.

## Proof and skip reporting

- Proof includes the spoken sentence, the field text after stopping, the newest History entry, and a screenshot during recording when the pill matters.
- Record the feature ID and entry point with every artifact.
- Report an unreachable path with the command tried and the unmet precondition. Do not report a path as verified through a different entry point.

## Features

- [Dictate into a text field](./dictate-into-field.md) covers toggle and hold-to-talk dictation, live typing, and History.
- [Cancel a recording](./cancel-recording.md) covers Escape during recording.
- [Voice corrections](./voice-corrections.md) covers "scratch that" and "replace that with".
- [Enhanced prompt](./enhanced-prompt.md) covers the Right Option + Right Command draft, rewrite and review flow.
