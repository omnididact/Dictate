<div align="center">
  <img src="Assets/Dictate.png" alt="Dictate app icon" width="128" height="128" />
  <h1>Dictate</h1>
  <p>Private, on-device dictation for macOS. Press a key, talk, and your words appear in any app.</p>

  <a href="https://github.com/omnididact/Dictate/releases/latest"><img src="https://img.shields.io/github/v/release/omnididact/Dictate" alt="Latest release" /></a>
  <img src="https://img.shields.io/badge/macOS-15%2B%20%C2%B7%20Apple%20silicon-black?logo=apple" alt="macOS 15 or later on Apple silicon" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License" /></a>
  <a href="https://github.com/omnididact/Dictate/actions/workflows/ci.yml"><img src="https://github.com/omnididact/Dictate/actions/workflows/ci.yml/badge.svg" alt="CI status" /></a>

  <p>
    <a href="https://github.com/omnididact/Dictate/releases/latest">Download</a> ·
    <a href="docs/TUTORIAL.md">Tutorial</a> ·
    <a href="CHANGELOG.md">Changelog</a>
  </p>
</div>

![Dictate typing two spoken sentences into a text editor](docs/media/dictate.gif)

## Install

1. Download `Dictate-<version>.dmg` from the [latest release](https://github.com/omnididact/Dictate/releases/latest).
2. Open the DMG and drag `Dictate` onto the `Applications` folder.
3. Open `Dictate.app`. macOS blocks it the first time because the app is not notarized by Apple.
4. Open **System Settings** > **Privacy & Security**, scroll to the message about Dictate, and click **Open Anyway**.

The setup window then asks for microphone and Accessibility access and downloads the voice model (464 MB, one time). After that, Dictate checks for updates on its own.

## Features

- Press Right Option to start and stop recording, or switch to hold-to-talk in Settings. Press Escape to cancel.
- Choose how text arrives. **Stream live** types sentences into the focused field while you speak. **Paste on stop** pastes the whole text when you stop. **Copy only** puts it on the clipboard.
- A floating pill shows which app and field receive your words, with a mute button, an expandable live transcript, and **Undo** for the last paste.
- Speech recognition runs on your Mac with NVIDIA Parakeet TDT 0.6B v2 on Core ML. It needs no account.
- Fix mistakes by voice. Say "scratch that" to remove the last sentence, "replace that with" to swap it, or "actually make it" to change the last word.
- Add preferred spellings to the dictionary. With **Learn corrections** on, Dictate saves a spelling after you correct the same word twice.
- Formatting follows the front app, with different rules for code editors, chat apps, email, and AI assistants.
- Turn a spoken draft into a cleaner prompt with Codex or Claude Code, compare it with the original, and insert the one you want.
- Select text and edit it by voice.
- History keeps your last 500 dictations.
- Dictate can pause music and video while you talk.

## See it

The floating pill has a mute button, a live transcript, and **Undo**.

![The pill muting, expanding its transcript, and undoing a paste](docs/media/pill.gif)

Say "scratch that" or "actually make it" to fix what you just said.

![Voice corrections removing and changing a sentence](docs/media/corrections.gif)

The dictionary fixes words that Dictate hears wrong.

![A dictionary rule turning "swift UI" into "SwiftUI"](docs/media/dictionary.gif)

Right Option and Right Command turn a spoken draft into a clean prompt.

![A rambling spoken draft rewritten into a prompt and inserted into a chat box](docs/media/prompt.gif)

Select text, then say how to change it.

![A selected paragraph rewritten by voice](docs/media/edit.gif)

The setup window takes about a minute.

![The setup window from Welcome to Done](docs/media/setup.gif)

## Privacy

Audio never leaves your Mac. Transcripts leave it only when you ask for an enhanced prompt. History is stored in `~/Library/Application Support/Dictate/history.json`.

Dictate connects to the network in three cases:

- The first launch downloads the voice model from [Hugging Face](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v2-coreml).
- Dictate checks for updates in the background by reading `appcast.xml` from this repository's releases. **Settings** > **General** controls whether it installs them without asking.
- An enhanced prompt sends the transcript to the `codex` or `claude` command-line tool that you installed and signed in to. Dictate starts these tools only when you record a prompt draft or edit selected text.

## Requirements

- macOS 15 or later.
- A Mac with Apple silicon. Release builds are `arm64` only.
- About 1 GB of free disk space for the app and the voice model.
- For enhanced prompts only, the [Codex CLI](https://github.com/openai/codex) or [Claude Code](https://claude.com/claude-code).

## Build from source

```sh
git clone https://github.com/omnididact/Dictate.git
cd Dictate
scripts/build_app.sh
open Dictate.app
```

[CONTRIBUTING.md](CONTRIBUTING.md) explains the tests, the benchmark, and the local signing certificate.

## Documentation

- [Tutorial](docs/TUTORIAL.md) walks through setup and each feature.
- [Architecture](docs/ARCHITECTURE.md) follows audio from the microphone to the text field.
- [Glossary](docs/GLOSSARY.md) defines each feature in detail.
- [Changelog](CHANGELOG.md) lists the changes in each release.

## Acknowledgments

- [NVIDIA Parakeet TDT 0.6B v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2) does the speech recognition.
- [FluidInference](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v2-coreml) converted the model to Core ML.
- [libfvad](https://github.com/dpirch/libfvad) detects when you are speaking.
- [Sparkle](https://sparkle-project.org) delivers updates.

## License

Dictate is released under the [MIT License](LICENSE). The voice model and the libraries that Dictate uses have their own licenses, listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
