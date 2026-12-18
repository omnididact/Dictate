# Contributing to Dictate

Dictate is a Swift package with two targets. `ParakeetCore` runs the speech model. `Dictate` is the menu bar app. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how they fit together.

## Set up

You need macOS 15 or later on Apple silicon, and Xcode 26 or its command-line tools.

```sh
git clone https://github.com/omnididact/Dictate.git
cd Dictate
swift build
```

## Run the tests

```sh
swift test
```

The default run needs no network, microphone, or model. Tests that do need them are skipped unless you set an environment variable:

| Variable | Test it turns on |
| --- | --- |
| `DICTATE_DOWNLOAD_INTO=<folder>` | Downloads the full model into `<folder>` and loads it. |
| `DICTATE_LIVE_AX_TEST=1` | Types into a real text field through Accessibility. |
| `DICTATE_TEST_AI=1` | Sends a prompt through the Codex or Claude Code command-line tool. |
| `DICTATE_BENCH=1` | Replays the benchmark corpus. Use `scripts/bench.sh` instead of setting it by hand. |

CI runs `swift build` and `swift test` on every pull request.

## Build the app

```sh
scripts/build_app.sh
open Dictate.app
```

The script builds a release binary, wraps it in `Dictate.app` with `Sparkle.framework`, and signs it.

### Why the app is signed with a local certificate

macOS ties the Accessibility permission to the app's code signature. An ad hoc signature changes on every build, so macOS forgets the permission after each rebuild. `scripts/build_app.sh` avoids that.

- On the first run, the script creates a self-signed certificate named `Dictate Local Signing` in `.signing/`, inside its own keychain.
- Every later build signs with that certificate, so Accessibility stays granted.
- The certificate never enters your login keychain and needs no Apple account.
- `.signing/` is in `.gitignore`. Each contributor gets a different certificate.

Delete `.signing/` to start over. macOS then asks for Accessibility again.

## Measure recognition quality

Run `scripts/bench.sh` before and after any change to audio, decoding, or live typing.

```sh
brew install sox
scripts/bench.sh 3
```

The argument is the number of runs. The first run renders a test corpus from `bench/corpus.tsv` with the macOS `say` command and `sox`. The script then replays the clips through the app's streaming code and prints the median, minimum, and maximum of each metric across runs. Watch these three:

- `corpus_wer` is the word error rate against the script in `bench/corpus.tsv`. Lower is better.
- `first_commit_p50_ms` is the median time until the first sentence is committed to the text field.
- `preview_rewrites` counts how often the live preview replaced words it already showed.

The results go to `bench/results/`. Run the benchmark three times and compare the range, because `corpus_wer` varies by about 0.003 between single runs. The benchmark needs the voice model, so launch the app once first.

## Check a change in the real app

Unit tests do not prove that text reaches another app. `.claude/skills/verify-dictate/` has `dictatectl`, a script that builds the app, speaks into the microphone with `say`, presses the real hotkey, and reads back the text field. The scenarios in `.claude/skills/verify-dictate/features/` cover dictation, cancel, voice corrections, and enhanced prompts.

`dictatectl` plays audio out loud and takes keyboard focus while it runs.

## Regenerate the feature GIFs

The GIFs in `docs/media/` are drawn from `scripts/showcase/scenes.html`, not recorded from the screen. They use invented text only. After a UI change, update the scene and run:

```sh
scripts/make_showcase.sh            # every scene
scripts/make_showcase.sh pill       # one scene
```

The script needs Google Chrome and `ffmpeg` (`brew install ffmpeg`). It renders each frame in headless Chrome, then builds the GIF with a two-pass palette. Set `CHROME` to use a Chrome binary at another path. Open `scenes.html` in a browser and call `render("pill", 2.5)` in the console to check a single frame.

## Make a release

Maintainers run:

```sh
scripts/release.sh 1.2.0
```

The script builds the app with that version, zips it, signs the zip with the Sparkle key from the login keychain, writes `appcast.xml`, builds a DMG for first-time installs, tags `v1.2.0`, and publishes a GitHub release. Run it with `PUBLISH=0` to build the files without tagging or publishing.

## Pull requests

- Keep each pull request to one change.
- Run `swift test`. For changes to audio, decoding, or typing, include `scripts/bench.sh` results from before and after.
- The code has no comments. Name things so the code explains itself, and put the reason for a change in the commit message.
