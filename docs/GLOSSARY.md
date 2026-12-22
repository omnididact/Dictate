# Dictate

Dictate turns a microphone recording into text on the Mac.

## Language

**Dictation session**. One microphone capture with one destination and a set of formatting rules chosen when capture starts. It ends when the user stops or cancels it.

**Live preview (Sentence-commit)**. While you speak, the floating pill drafts your in-progress phrase so you see words in real time without duplicating what is already in your app. Completed sentences are cemented strictly append-only into your text box, and brief thinking pauses hold back tentative periods so continuing a sentence never injects stray periods. Switch **Output mode** in Settings between **Stream live**, **Paste on stop**, and **Copy only**.

**Dictionary alias**. The text Dictate usually hears for a word or phrase. Dictate can replace it with the preferred spelling.

**Hold-to-talk recording**. A dictation session started by holding the global shortcut. Releasing that shortcut ends the session.

**Floating pill**. A small window that shows recording controls, a click-to-mute button, an expand/collapse transcript chevron, and the latest words without taking focus from the app where you are typing. Drag near an edge to snap. Double-click the center to copy the latest dictation. Click the chevron (or scroll up) while recording to expand the transcript. After pasting, click **Undo** on the completion toast (or press Right Option + Delete) to revert it. When an active text field sits behind the pill during dictation, the pill automatically glides out of the way so you can see what is being typed, then returns once you finish.

**Enhanced prompt**. Press Right Option and Right Command together to record a draft. Repeat the shortcut to send the transcript to Codex or Claude Code. Control-Shift-Space also works. Prompt drafts stay out of the input field until you accept a version. Choose the provider, model, effort and Code or General style in Settings. Compare the rewrite with the original, then press the shortcut again to insert or copy the selected version. Escape dismisses the review. History keeps both versions.

**Clipboard preview**. Choose Clipboard in History to review copied text on your Mac. Choose Enhance to send the draft to the selected provider. Dictate leaves clipboard prompts out of History.

**Speech detection**. Dictate waits for speech before typing, keeps a short audio buffer around words and skips long stretches of silence. Filler-only phrases such as “okay” and “um” do not create a history entry. Set Stop after silence to finish automatically after a pause in toggle mode.

**Voice corrections**. Say “scratch that” to remove the last sentence in the current recording or “replace that with” and dictate the replacement. Say “actually make it” to correct the last word. Turn off Voice corrections when quoting those phrases.

**Selected text**. Highlight text and press Right Option and Right Command together. Choose Enhance or Speak edit. Stop a spoken edit with Right Option. Compare the versions and choose Replace. If the selection changes, Dictate copies the result instead. When an app cannot share its selection with macOS, copy the text and choose Clipboard in History.

**App context**. Dictate uses the front app’s category to format coding prompts, assistant prompts, emails and chat messages. It does not include surrounding document text. Turn off Adapt to active app to always use your chosen style.

**Learn corrections**. Enable this in Dictionary. Correct a term in the same native text field within 30 seconds of insertion. After two matching corrections in one app session, Dictate saves the spelling in Dictionary. You can edit or remove it there.

**Auto-focus text field**. When no text box is focused in the active app, Dictate inspects the window and focuses an unmistakable text bar (such as a chat composer, prominent in-page web search bar, or single-field dialog) before typing or pasting, and remembers the last used input per window. When Dictate cannot find or confirm a text field, it types at the keyboard focus, so apps that draw their own text, such as code editors, still receive the words.

**Target routing (Lock & Follow)**. While recording, the floating pill shows which app and field your words are going to, along with a Lock / Follow toggle. In **Follow** mode, clicking a text box in another app (or another field in the same app) routes subsequent speech there non-destructively — leaving any sentences already cemented in the previous field intact. In **Locked** mode—or whenever you switch away without clicking a text box—Dictate buffers your words in the pill (and updates native text fields in the background) and returns to the pinned app when you stop.

**Speech model**. The one owner of the voice model: whether its files are present, downloading, loaded or unloaded, and who is using it. It stays loaded while a recording is being captured or transcribed.

**Live output**. The one owner, for a single recording, of where the words go and what has already landed: the target and its lock, the text typed so far, the move from one field to another and the final delivery. Each recording starts with a new one.
