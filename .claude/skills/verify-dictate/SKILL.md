---
name: verify-dictate
description: Drive the Dictate macOS menu-bar app the way a user does (real Right Option hotkey, real speech into the Mac's microphone, real text field) and capture proof. Use after changing dictation, live typing, cleanup/formatting, hotkeys, the pill, or text injection, and whenever you need to show a Dictate change works in the real app rather than in unit tests.
---

# Verify Dictate

Dictate is an accessory (menu-bar) app. A user taps **Right Option** to start recording, speaks, taps it again to stop, and the words appear in whatever text field has focus. This skill does exactly that. `dictatectl` posts the hotkey as hardware events, plays speech with `say` through the speakers into the built-in microphone, and reads the focused field back through Accessibility.

All commands go through one helper, run from the repo root:

```
.claude/skills/verify-dictate/scripts/dictatectl <command>
```

Below, `dictatectl` means that path.

## Before you start: this drives the user's real desktop

- Only one Dictate can run. The repo build shares the bundle id `io.github.omnididact.Dictate`, the hotkey, settings and `~/Library/Application Support/Dictate/history.json` with the user's installed copy. `launch` quits the running copy gracefully, snapshots history and settings, and `cleanup` restores both and relaunches the copy it quit. Never run two verification sessions at once.
- It needs the desktop to itself. It takes keyboard focus (TextEdit comes to the front) and speaks out loud, with the volume raised to 75% for each phrase and then restored. If the user types or clicks during a run, their keystrokes land in the target document and Dictate types into whatever they focused. Ask the user to leave the Mac alone for the run. `dictate` refuses to run, and fails afterwards, when TextEdit is not in front. Report that as "desktop in use", not as an app bug.
- The shell running `dictatectl` needs Accessibility permission (doctor checks it). The app's own Accessibility and microphone grants survive rebuilds because `scripts/build_app.sh` signs with the stable local certificate in `.signing/`.

## Commands

- `dictatectl launch [--no-build]` builds with `scripts/build_app.sh`, quits any running Dictate, snapshots shared state, starts `Dictate.app` from the repo, and creates the evidence folder `verify-artifacts/<timestamp>/`. It is ready when it prints `launched pid N`. The first successful dictation is the real readiness proof, because model load gives no signal.
- `dictatectl doctor` is read-only. It checks there is exactly one Dictate, that it is this repo's build and the one this run started, that the binary is newer than every source file, that the model is installed, that this shell has Accessibility, and that the speakers are not muted. Run it first, and again whenever anything looks off. Any `FAIL` means stop and fix it before driving.
- `dictatectl target [name]` creates an empty `<evidence>/<name>.txt`, opens it in TextEdit, and confirms TextEdit is in front with the caret in the document.
- `dictatectl dictate "<sentence>"` taps Right Option, speaks the sentence, taps Right Option again, waits `SETTLE` seconds (default 3), and prints the target document's text. It stops with an error if TextEdit is not in front before or after.
- `dictatectl say "<sentence>"` only speaks. Use it between your own `keys` calls for custom flows.
- `dictatectl keys <right-option|option-down|option-up|chord|escape|return|focused-text|frontmost|trusted>` posts one gesture or reads one value. `chord` is Right Option + Right Command, the Enhanced prompt gesture.
- `dictatectl read` prints the text of the newest target's TextEdit window, read through System Events, even if focus has moved elsewhere. Direct Accessibility reads of TextEdit from the helper fail with `-25204` on this Mac while System Events succeeds, so do not "simplify" this back to `keys focused-text`.
- `dictatectl shot <name>` writes a full-screen screenshot to `<evidence>/<name>.png`. Take one while recording to capture the pill.
- `dictatectl history [n]` prints the newest `n` History entries (default 1).
- `dictatectl cleanup` kills only the PID this run started, closes the TextEdit documents it opened without saving, restores history and settings, and relaunches the Dictate it quit. Evidence in `verify-artifacts/` is kept. Run it after every run, failed ones included.

## Typical proof

```
dictatectl launch
dictatectl doctor
dictatectl target dictate-basic
dictatectl dictate "The quick brown fox jumps over the lazy dog." | tee verify-artifacts/<run>/dictate-basic.out
dictatectl history 1
dictatectl cleanup
```

Expected output is the sentence itself, capitalised and with a period, both from `dictate` and from `history`.

## Evidence and proof standards

- Evidence goes in `verify-artifacts/<timestamp>/` (gitignored). The `.txt` target files hold what the user's field contained. Save `dictate` output with `tee` and screenshots with `shot`.
- Exercise the real path. Use the hotkey and speech, never internal setters or unit tests, as proof of a user-facing change.
- Capture the action and the result. A screenshot during recording (the pill) plus the field text after stopping beats a final screen alone.
- Check the side effect too. A finished dictation adds a History entry, so confirm it with `history`.
- Recognition is real ASR, so compare words case-insensitively and ignore punctuation unless punctuation is what you are testing. Use plain, common words. Rare names fail on the speech path, not on your change.

## Feature map

Recipes per feature are in [features/README.md](features/README.md). A proof that drives one convenient entry point is incomplete when the map lists others.

## Cleanup and failure recovery

If a command dies midway, still run `dictatectl cleanup`. It is safe to run twice. If `launch` says a run is already active, a previous run never cleaned up, so run `cleanup` first. Scratch state lives in `.build/verify/` and evidence in `verify-artifacts/`.
