# Tutorial

In this tutorial, you install Dictate, dictate your first sentence into Notes, and then try each feature once. It takes about 15 minutes, including a one-time download of 464 MB.

## Install Dictate

1. Download `Dictate-<version>.dmg` from the [latest release](https://github.com/omnididact/Dictate/releases/latest).
2. Open the DMG and drag `Dictate` onto the `Applications` folder.
3. Open `Dictate.app`.

	macOS says that it cannot check the app for malicious software. Dictate is not notarized by Apple, so macOS shows this message once.

4. Open **System Settings** > **Privacy & Security**, scroll down to the message about Dictate, and click **Open Anyway**.

The **Set Up Dictate** window opens, and a Dictate icon appears in the menu bar.

## Finish setup

![The setup window from Welcome to Done](media/setup.gif)

The setup window lists six steps on the left. Each step unlocks after the one before it is done. The voice model starts to download as soon as the window opens, and its progress shows at the bottom of every step.

1. On **Welcome**, click **Get started**.
2. On **Microphone**, click **Allow microphone**, then click **Allow** in the macOS prompt.
3. On **Accessibility**, click **Open Accessibility settings**. In **System Settings**, turn on **Dictate** in the Accessibility list, then return to the setup window.

	Dictate needs Accessibility access to type into other apps. Without it, Dictate can only copy text to the clipboard. If Dictate is already switched on but the step does not tick off, select **Dictate** in the list, click **−**, then add it again. To skip this for now, click **Use Copy only for now**.

4. On **Voice model**, wait for the download to finish. If the download stops, click **Retry**. It continues from where it stopped.
5. On **Try it**, press Right Option, read the sentence on screen out loud, then press Right Option again. The step turns green when Dictate hears you.
6. On **Done**, click **Start dictating**.

You can close the window at any step. To open it again, right-click the menu bar icon and choose **Set Up Dictate…**.

## Dictate your first sentence

![Dictate typing two spoken sentences into a text editor](media/dictate.gif)

1. Open Notes and click in a new note.
2. Press Right Option once. The floating pill appears and shows that Dictate is listening.
3. Say "The quick brown fox jumps over the lazy dog."
4. Press Right Option again.

The sentence appears in the note, with a capital letter and a period. In **Stream live** mode, which is the default, the words appear in the note while you speak.

To cancel a dictation, press Escape instead of Right Option. Dictate removes any text that it typed during the dictation.

## Use hold-to-talk instead

1. Right-click the menu bar icon and choose **Settings…**.
2. Open **Voice & shortcuts** and set **Shortcut behavior** to **Hold to talk**.
3. Hold Right Option while you speak, and release it to stop.

## Choose how text arrives

In **Settings** > **Output**, set **Output mode**. You can also change it from **Output** in the menu bar icon's menu.

- **Stream live** types each sentence as soon as Dictate is sure of it.
- **Paste on stop** pastes the whole text when you stop.
- **Copy only** puts the text on the clipboard and types nothing.

## Use the floating pill

![The pill muting, expanding its transcript, and undoing a paste](media/pill.gif)

- Click the microphone in the pill to mute the microphone. To mute with the keyboard, turn on **Hold Space to mute** in **Settings** > **Voice & shortcuts** (it is off by default and works with **Press to start, press to stop**), then hold Space during a dictation.
- While you dictate, the line under the pill shows the app and field that receive the text, or warns you when nothing is being typed.
- Click the chevron, or scroll up on the pill, to expand the transcript while you speak.
- Double-click the middle of the pill to copy the latest dictation.
- After a paste, the pill shows **Undo** for a few seconds. Click it, or press Right Option and Delete together, to remove the pasted text.
- Drag the pill near a screen edge to snap it there. To move it back, right-click the menu bar icon and choose **Reset Pill Position**.

## Correct mistakes by voice

![Voice corrections removing and changing a sentence](media/corrections.gif)

Try these during one dictation:

1. Say "Send the report on Monday. Scratch that." Dictate removes the last sentence.
2. Say "Send the report on Monday. Replace that with send it on Tuesday." Dictate swaps the last sentence for the new one.
3. Say "Meet at five, actually make it six." Dictate changes "five" to "six".

To dictate these phrases literally, turn off **Voice corrections** in Settings.

## Teach Dictate a spelling

![A dictionary rule turning "swift UI" into "SwiftUI"](media/dictionary.gif)

1. Open **Settings** > **Dictionary**.
2. Add the word the way Dictate hears it, and the spelling you want.

Turn on **Learn corrections** to let Dictate add entries by itself. When you fix the same word twice in the same text field within 30 seconds of dictating it, Dictate saves your spelling.

## Turn a spoken draft into a prompt

![A rambling spoken draft rewritten into a prompt and inserted into a chat box](media/prompt.gif)

You need the [Codex CLI](https://github.com/openai/codex) or [Claude Code](https://claude.com/claude-code), installed and signed in. Choose one in **Settings** > **Enhance prompt**, along with its model and effort. Higher effort gives a more careful rewrite but takes longer.

1. Click in the chat box of an AI app.
2. Press Right Option and Right Command together, and describe what you want.
3. Press Right Option and Right Command together again. Dictate sends the draft to the tool you chose.
4. Compare the rewrite with your original in the review window.
5. Press the shortcut again to insert the selected version. Press Escape to dismiss the review.

History keeps both versions.

## Edit selected text by voice

![A selected paragraph rewritten by voice](media/edit.gif)

1. Select a paragraph in any app.
2. Press Right Option and Right Command together.
3. Choose **Speak edit** and say the change, such as "make this more formal".
4. Press Right Option to stop.
5. Compare the versions and choose **Replace**.

If the app does not share its selection with macOS, copy the text first, click the menu bar icon, and choose **Enhance clipboard**.

## Find a past dictation

Open **Settings** > **History**. Click **Copy** or **Paste** on an entry to use it again.

## Troubleshooting

**Nothing is typed, but the pill shows the words.** Dictate has lost Accessibility access. Open **System Settings** > **Privacy & Security** > **Accessibility**, turn **Dictate** off and on again, then restart Dictate.

**The pill says Download failed.** Check your internet connection, then click **Download failed · Retry** on the pill, or press Right Option again. The download resumes where it stopped.

**macOS says Dictate is damaged or cannot be opened.** Follow step 4 of [Install Dictate](#install-dictate). If the message stays, run `xattr -dr com.apple.quarantine /Applications/Dictate.app` in Terminal and open the app again.

**The text goes to the wrong app.** While you dictate, the pill shows the app and field that will receive the text. Click a text field to send the text there, or click the lock to keep the current target.
