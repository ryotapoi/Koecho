# Changelog

All notable changes to Koecho are documented here. See [CHANGELOG.ja.md](CHANGELOG.ja.md) for Japanese.

Release artifacts are available on [GitHub Releases](https://github.com/ryotapoi/Koecho/releases).

## 2.3.0 — 2027-01-02

### New Features

- Japanese (Haas) is now available for on-device voice input. Download the model (about 0.7 GB) in Manage Languages → Other, then select it from the language list like any other language. Use the gear next to License to choose short, standard, or long lookahead; the choice takes effect the next time listening starts.
- While Koecho hears your voice but has no text to show yet, three small moving dots now appear just below the cursor, or at the end of the text in a script's prompt field. They disappear as soon as text appears. With standard recognition, which shows text quickly, they appear only when the text is later than usual.

### Changes

- When speech arrives while you are composing Japanese text, the composition is now committed as shown and the speech appears right after it. Previously the speech was held, without any preview, until you finished composing.

### Bug Fixes

- Fixed an issue where extending a selection without moving its start, such as with Shift + Right Arrow, could insert words spoken before the selection that had not appeared yet. They are now discarded, as they already were when moving the cursor.
- Fixed an issue where, if you edited again right after an edit, words you had spoken before the second edit could appear at the new position.

## 2.2.13 — 2027-01-01

### Changes

- Custom script output is now used exactly as written, including leading and trailing spaces and line breaks. Commands such as `echo` add a line break at the end, which was previously removed and now stays; use `printf '%s'` to leave it out. Output that contains only spaces or line breaks now counts as success, and only empty output is treated as a failure.
- The volume is now lowered only while the input panel is open and voice input is on. With the panel open, turning voice input off brings the original volume back, and turning it on lowers the volume. Previously this was decided when the panel opened and did not change until it closed.

### Improvements

- If you keep the volume while another app uses a microphone, the original volume now also comes back when a call or other microphone use starts after the input panel opens. It is not lowered again until the next time you open the panel. The same applies when you open the panel during a call.
- When auto-replacement is on, words that were not yet finalized when you run a manual script are now replaced before they reach the script.

### Bug Fixes

- Fixed an issue where clearing the text while voice input was restarting showed "Listening…" even though speech could not be entered yet.
- Fixed an issue where setting the volume to zero yourself while the input panel had it lowered could be undone when the panel closed.
- Fixed an issue where, during a call on a Bluetooth headset, using voice input with another microphone made the other person inaudible at the default 5%.
- When you choose to mute a Bluetooth headset, unmuting it yourself now brings the sound back in cases where it previously stayed silent. Any volume you set after unmuting stays when the panel closes.
- Fixed an issue where turning a Bluetooth headset off and on while its volume was lowered left it at the lowered volume. The original volume now comes back when it reconnects.
- Fixed an issue where, when you choose to lower the volume of a Bluetooth headset, it could go completely silent during voice input.
- Fixed an issue where a mute you had set on a Bluetooth headset could be removed when the input panel closed or when the next call started.

## 2.2.12 — 2027-01-01

### New Features

- The empty text area and the voice button now show when voice input is getting ready. When speech can be entered, "Preparing…" changes to "Listening…". A Bluetooth headset microphone takes about a second to switch to its call mode, and speech during that time was lost without any sign.

### Improvements

- Voice input with a Bluetooth headset microphone now starts sooner. When it ends, the headset also returns to playback quality sooner.

### Bug Fixes

- If you change the output volume while the input panel has it lowered, closing the panel now keeps your volume. Previously it went back to the volume from before the panel opened.
- When you choose to lower the volume of a Bluetooth headset, it no longer goes silent during voice input at low levels such as the default 5%. Setting the level to 0% still silences it.
- Lowering now also works on Bluetooth headsets that take more than two seconds to switch to call mode.
- When you choose to mute a Bluetooth headset, unmuting it yourself during voice input now lasts until you open the panel again. Previously the next edit muted it again.
- If you had muted a Bluetooth headset yourself, choosing its microphone while the input panel was open no longer removes that mute when the panel closes.
- Fixed an issue where the volume could stay low if pasting failed while Koecho was quitting.

## 2.2.11 — 2026-12-31

### New Features

- You can now choose what happens to the volume when a Bluetooth headset is both the microphone and the output: don't lower, mute, or lower. The default is don't lower. This replaces the headphone option from 2.2.10, and that setting is not carried over. On any other output, including wired headphones, volume ducking lowers the volume when it is on.
- Volume ducking now fades the volume down and back up.

### Improvements

- Settings now measures the microphone input level only while you are testing it with the Test button. Previously, just opening Settings switched a Bluetooth headset to its call mode and changed the sound being played.

### Bug Fixes

- Fixed an issue where, if a Bluetooth headset was the Mac's input, choosing another microphone in Koecho, such as the built-in one, made voice input fail to start or record from the headset instead.
- Fixed bursts of loud or distorted sound when a Bluetooth headset switched between playback and call modes for voice input. This applies when you choose to lower or mute the volume.
- Fixed an issue where closing the input panel could undo a volume increase you made while it was open.
- Fixed an issue where the volume could stay low if you quit with Cmd+Q or logged out while the input panel was open. If you quit right after pasting, Koecho also restores the clipboard first.
- Text you are still composing in a script's prompt field is now passed to a manual script. Previously it was dropped.
- If a manual script fails, the selection and the position where speech is inserted now stay as they were. Previously both moved to the end of the text.

## 2.2.10 — 2026-12-31

### New Features

- Volume Ducking settings now have two more options: keep the volume on headphones and earphones, and keep the volume while another app is using a microphone. Both are on by default. Previously, if volume ducking was on, Koecho turned the volume down even on headphones or during a call. Devices that do not report their type are treated as speakers.

### Bug Fixes

- Fixed an issue where a Bluetooth headset's volume could stay low after the input panel closed when its microphone was used for voice input.
- Fixed cases where words already shown could disappear or be inserted twice: when voice input was turned off and quickly back on, when the language was switched repeatedly, when a script's prompt field was edited, or when recognition failed partway through.
- Fixed an issue where words on screen were lost if speech recognition moved on to the next words without finalizing them.
- Words spoken just before you run a manual script are now added to the text or the prompt field before the script receives them. Previously, words that arrived while voice input was stopping were lost.
- If a manual script fails, the prompt field now stays open and keeps your instructions. Previously the field closed and the instructions were lost.

### Internal

- One formal model now covers voice input from start to stop, replacing the previous three models.

## 2.2.9 — 2026-12-31

### Bug Fixes

- If macOS cancels speech recognition while Koecho is listening, Koecho now shows "Speech recognition stopped. Edit the text to try again." Previously it showed a technical error message.
- If you confirm while speaking into a script's prompt field and an auto-run script then fails, the field now keeps the final recognition result received while voice input was stopping. Previously that result was lost and the earlier, unfinished text stayed in the field.

### Internal

- Logs now record how voice input restarts after an error, and whether macOS cancelled speech recognition.

## 2.2.8 — 2026-12-29

### Bug Fixes

- When pasting or an auto-run script fails and you return to the input panel, voice input now resumes if it is on, and other audio is turned down again. Previously the voice button stayed on but Koecho was not listening.
- If voice input cannot start or recognition fails, Koecho now tries again the next time you edit the text or move the caret. Replacements, built-in text operations, undoing a script, and typing in a script's prompt field also count as edits. The error stays visible until voice input resumes. Previously typing hid the error while voice input stayed stopped.
- If a speech model cannot be downloaded, the error stays visible and editing does not start another download. To try again, reopen the panel or turn voice input off and on.
- If speech recognition ends without an error, Koecho now shows "Speech recognition stopped. Edit the text to try again." Previously it still appeared to be listening.
- If voice input also fails after a paste or script failure, the paste or script error is shown first. The voice input error appears once you edit the text.
- If an auto-run script fails while a script's prompt field is open, the text in the field is kept, including speech still being recognized, and further speech goes into that field.

## 2.2.7 — 2026-12-29

### Internal

- Koecho has no user-facing changes in this version.
- Tests now run audio files through the real on-device speech recognizer. They check that speech still in progress is pasted when you confirm, and that speech before and after a caret move is inserted at the right positions.
- Tests no longer leave settings files in `~/Library/Preferences`, and verification rejects tests that would.
- Architecture decision records already explained by the code and tests were removed.

## 2.2.6 — 2026-12-22

### Internal

- Koecho has no user-facing changes in this version.
- Tests no longer let their windows take keyboard focus or appear on screen, and a test now fails if a real key press or mouse action reaches the app while it runs.
- A test now covers the input panel from confirmation through sending the text to the chosen app and restoring the original clipboard.

## 2.2.5 — 2026-12-21

### Bug Fixes

- While Japanese text is being converted, Koecho no longer underlines it when it matches a replacement rule. The underline looked the same as the conversion underline. Replacement now applies only to confirmed text; with Auto-replace off, candidates appear once the text is confirmed.
- Speaking after moving the caret no longer puts a leading punctuation mark at the start of the new utterance (for example "。こんにちは"). Koecho now restarts voice recognition after a caret move.

### Internal

- The replacement shortcut no longer searches for the same replacement candidates twice, which makes it lighter on long text.
- The formal model of clipboard restoration after pasting now follows the order used by the app. The app's behavior is unchanged.
- Verification scripts can now clean up after an interrupted run, and several tests were made more stable.

## 2.2.4 — 2026-12-21

### Internal

- Koecho has no user-facing changes in this version.
- Verification now rejects reintroducing implementation choices that were deliberately avoided for the Settings window, dictation, input level metering, the shortcut recorder, volume ducking, and script list reordering.
- Script commands and text replacement ranges now use distinct types, so a raw string cannot be passed to the shell and ranges in different units cannot be mixed.
- Only the input text view can reference its text storage.
- Previews no longer leave preference files in `~/Library/Preferences`.
- Most architecture decision records and code comments were removed or replaced by checks.

## 2.2.3 — 2026-12-20

### Bug Fixes

- If Koecho cannot save a history entry after pasting, it now shows "Could Not Save Previous History Entry" the next time you open the panel, and the History settings show "History Has Not Been Saved". The paste itself is not interrupted. Previously the entry was silently missing. If old entries cannot be deleted after you change the history entry limit or retention days, Koecho now shows "History Could Not Be Cleared".
- On macOS 27.3 and later, the paste permission instructions now point to System & App Protection Override under Privacy & Security. Previously they pointed to Accessibility, where this permission cannot be granted.
- The recognition language menu in the input panel and in the menu bar now lists the same languages in the same order and is available while voice input is off. The arrow next to the language button in the input panel is now the same size as the other menu arrows.
- While Koecho is waiting for speech to stop before confirming, you can no longer change the recognition language or voice input from the panel or the menu bar.
- When voice input, the input level meter, or language loading is restarted quickly, a result from the earlier attempt no longer overrides the newer one.
- If a saved recognition language is no longer available, Koecho now corrects it at launch even when Settings is still loading languages.

### Internal

- Settings pages and the input panel share their components for protection notices, shortcut rows, script reordering, and language menus.
- Verification now checks panel action availability, row bindings, unlocalized display strings, ownership of asynchronous completions, and the links between formal models and Swift declarations.

## 2.2.2 — 2026-12-18

### Bug Fixes

- If Koecho cannot read whether the built-in scripts were already added, it now shows a warning at launch and does not add them again. Previously the built-in scripts could be added again.

### Internal

- Builds run from Xcode now use a separate app identity, so their settings, history, and permissions no longer mix with the installed Koecho. Xcode previews and tests also keep their settings and history apart from everyday data.
- Verification now checks the Xcode version, formal models, source rules, comment limits, Markdown links, and recorded build settings and saved data formats.

## 2.2.1 — 2026-12-13

### What's New

- You can now assign the same shortcut to more than one action. Settings > Shortcuts and the script editor show a "Duplicate Shortcuts" section that lists the actions assigned to each key.
- In Settings > Shortcuts and the script editor, you can record and clear shortcuts with the keyboard and VoiceOver. Assigned shortcuts show the clear button as soon as the screen opens.
- The input level meter in Settings can now be read with VoiceOver.

### Bug Fixes

- The menu bar item "Close Input Panel" is now "Cancel Input" and closes the panel without pasting. It used to confirm and paste the text.
- When saved settings cannot be read, the warning at launch now names the settings that were reset to their defaults. No setting is reset silently anymore. If the history entry limit or retention days cannot be read, history is not deleted until you set them again.
- Saved shortcuts in uppercase are now read as lowercase. Invalid saved shortcuts produce a warning and fall back to the default or to unassigned. Previously such a shortcut appeared assigned but did nothing.
- While replacement rules are protected because they could not be read, adding a rule from the input panel shows the reason and keeps Add disabled, and the replacement you typed is kept. Saved data with duplicate rule IDs is also protected, so deleting one rule no longer removes another.
- Confirming again after an automatic script fails no longer applies replacements twice. The script runs on the same text as before.
- If writing to the clipboard fails, pasting shows an error and keeps the panel and its text, and copying from History no longer shows "Copied!".
- Pasting with a different pasteboard while the clipboard restore is pending no longer loses either original content. Quitting Koecho during the restore delay also restores the original clipboard.
- After you confirm, the paste target icon keeps showing the target chosen at confirmation even if another app comes to the front.
- The panel's language menu is disabled while speech stops after confirmation, matching the menu bar and Settings.
- Results from an earlier recognition no longer enter the text after unfinished speech is merged into it or after the prompt is closed. Closing the prompt returns the caret or selection to the text so you can type right away. While the prompt is shown, clicking the text no longer changes its content or selection.
- Speech that arrives while Japanese text is being converted is now inserted after the conversion ends. Built-in actions commit the text being converted before they run.
- An error is now shown when the OS cancels speech recognition setup or when a recognizer restart does not finish. Previously voice input could stay stopped without notice.
- Language model download and release results, and their failure messages, now match the selected language and the actual reservation state. Earlier downloads or stale language lists no longer revert the selected recognition language.
- When lowering the output volume while the panel is shown, devices with separate left and right volume are now lowered and restored per channel. If no output device is available when the panel opens, the volume is lowered once a device connects.
- The input level meter in Settings now follows the input after recognition ends or the device changes.
- Modifier key double taps no longer carry a slow second tap or input from before the hotkey monitor stopped into the next detection.
- Editing the details of a replacement rule in Settings now saves to the selected rule even after reordering or deleting rules.
- When one replacement rule has patterns of different lengths, longer patterns such as 👩‍💻 are matched before shorter ones.
- With Auto-replace, replacement rules that only decompose characters are now applied while typing.
- Scripts now stop at the time limit even if a descendant process keeps their input open without reading it.
- If the script selected for auto-run becomes unavailable because Requires Prompt is turned on, the auto-run selection is cleared.
- The script editor no longer shows icons or built-in action names that disagree with the settings.
- The sample script `examples/echo-env.sh` now shows input containing newlines and backslashes as is.
- If saving history fails, the unsaved entry no longer appears in History. The history entry limit and retention days take effect when you finish editing them. Closing the full text of one history row no longer hides the full text of a newly selected row.

### Internal

- Automatic replacement now runs once per edit, and replacement candidate calculation and previews during Japanese conversion are faster.
- The input panel opens after a short wait even when the frontmost app responds slowly.
- History saves rewrite the whole file less often, and retained script diagnostics are capped in memory.
- All required checks now run from one command and detect missing translations and tests that did not run.

## 2.2.0 — 2026-12-05

### What's New

- The input panel shows the icon of the paste target app to the right of the Confirm button. The icon follows the frontmost app as you switch apps. Click it to pin the paste target, so text is pasted into that app even if another app comes to the front; click again to unpin.
- Added "Paste into the app active when input starts" under Settings > General > Clipboard (off by default). When on, the panel opens with the frontmost app pinned. If Koecho itself is frontmost, the app active just before it is pinned; if none is available, the first app you switch to is pinned.

### Internal

- The history protection UI tests now launch a separately identified app, so permission prompts no longer stall them.

## 2.1.2 — 2026-12-02

### Bug Fixes

- Fixed a crash while converting Japanese text in the input panel. Candidate selection now continues, confirmed characters are entered once, and text from a canceled input no longer mixes into the next one.
- Changing voice input or the recognition language in Settings now takes effect in the open input panel, the same as changing it from the panel.
- If restarting the recognizer fails while you are typing, the panel keeps your text and shows an error. Typing again or turning voice input off and on resumes voice input.
- Voice input is no longer accepted while a manual script is stopping speech or running: toggling voice, switching language, and choosing an automatic script are ignored until it finishes.
- Speech you deleted from the panel, or that was already merged into the text by typing or moving the cursor, no longer comes back when the recognizer delivers its final result.
- Before pasting, Koecho now checks that the paste target app is frontmost. If it is not, the text and an error return to the panel instead of being pasted elsewhere.
- Disabled panel buttons now look disabled. While a manual script runs or a confirmation is in progress, the Run and Confirm buttons show a progress indicator.
- Recognizer restarts and discarded speech results are now recorded in the logs as notices (no spoken text), to help investigate temporary loss of voice input.

## 2.1.1 — 2026-11-30

### Bug Fixes

- Confirming right after switching the recognition language or turning voice input on or off now waits for recognition to stop, so the last words you spoke are included in the pasted text.
- With an automatic script selected, confirming now waits for the final speech result before running the script, so the script receives everything you said.
- After you confirm, the input panel no longer accepts text edits, voice on/off, manual scripts, or a different automatic script until it closes. The text is pasted into the app that was frontmost when you confirmed.
- Pressing Escape while confirmation waits for speech to stop now cancels the input, even when the script prompt field is open.
- Opening the input panel while the previous text is still being pasted now waits until the paste finishes.
- If pasting fails after an automatic script ran, the panel shows the text from before the script, so confirming again runs the script once on that text.
- Speech you deleted from the panel no longer comes back when recognition delivers its final result during confirmation, voice off, or a language switch.
- Turning voice input off or switching languages no longer discards the speech preview when the recognizer returns no final result. Previews the recognizer withdraws are removed before an automatic script runs.
- Speech previews resume when recognition restarts while you are typing.
- Error messages now refer to the "paste target application" when it is missing or has quit.

## 2.1.0 — 2026-11-27

### What's New

- When two or more recognition languages are available, the voice button shows the current language code and a chevron that opens a language menu. The button keeps a fixed width when the language changes.
- Added a "Switch to next language" shortcut that cycles through the available recognition languages. It is unassigned by default; set it in Settings → Shortcuts.
- Changing the language from the menu or the shortcut does not start voice input when it is off. While voice input is on, recognition switches to the selected language.
- Move to the next or previous replacement candidate with Command+G and Command+Shift+G. Movement wraps around the document, so you can step through candidates and apply them with the replacement shortcut. Both shortcuts can be changed in Settings → Shortcuts.

## 2.0.1 — 2026-10-21

### Bug Fixes

- Aligned speech capture with the selected microphone's sample rate and channel count to avoid recognition startup failures caused by mismatched audio formats. Fixed repeated input buffers during audio conversion.
- The input panel now reports audio conversion failures once per recognition session while voice input continues.

### Known Issues

- A report of no transcription with the built-in microphone remains unresolved. After a recognition startup error, close and reopen the panel to retry with the selected microphone.

## 2.0.0 — 2026-10-19

### Compatibility

- Requires macOS 27.0 or later. Version 1.8.0 is the last release supporting macOS 14 and later.
- Uses on-device SpeechAnalyzer recognition exclusively; the system dictation input mode has been removed.

### What's New

- Preview replacement candidates at the caret and apply individual occurrences or candidates fully contained in the selection. A separate action replaces the whole document. Automatic replacement is off by default; saved preferences are preserved.
- Default panel shortcuts are Command+R for local replacement, Command+Shift+R for whole-document replacement, and Control+V for toggling voice input. Existing saved shortcuts, including unassigned shortcuts, are preserved.
- Undo the most recent successful manual script operation in one step, and copy the last panel content from the menu even after cancellation or a failed paste.
- Customize script display names and icons, add built-in operations from the add menu, and see the selected auto-run script in the panel.
- Reorganized audio, history, replacement, and script settings, improved Japanese translations, and removed the app icon selector.
- The panel supports smaller windows and starts at 480 × 240 pt when no saved frame exists.
- Added a voice transcription correction example using Apple Foundation Models via macOS 27's `fm` command.

### Bug Fixes

- Improved speech finalization, repeated phrases, caret preservation, and automatic scrolling to newly dictated text. Voice input pauses while custom scripts run.
- Fixed recognition startup and cancellation races, language switching, and microphone level monitoring after recognition or device reconnection. A notice appears when the selected microphone falls back to the system default.
- Protected IME composition and Unicode boundaries during replacement, and avoided Japanese IME conflicts in the default replacement shortcuts.
- Fixed IME candidates remaining after confirmation and old text returning when the panel reopened.
- Fixed a crash when deleting the last script.
- When automatic replacement is off, confirming input or adding a rule no longer applies pending replacements. Auto-run scripts and pasting receive the text with those candidates unchanged.
- Prevented duplicate confirmation while speech is finalizing, preserved paste targets for retries, and stopped clipboard restoration from overwriting newly copied content.
- Made script timeouts cover output collection, handled early stdin closure, and stopped active scripts when the panel is cancelled.
- Protected unreadable settings and history from unintended overwrites, and preserved history when clearing it cannot be saved.
- Removed recognized speech text from diagnostic logs.

### Internal

- Strengthened regression coverage and isolated hosted test settings and history from regular app data.

## 1.8.0 — 2026-09-20

### Compatibility

- Verified build compatibility with Xcode 27, macOS SDK 27, and Swift compiler 6.4 while retaining support for macOS 14.0 and later.

### Internal

- Consolidated custom and built-in script state into a single model while preserving existing saved scripts and the JSON format.
- Enabled Xcode recommended nonlocalized-string analysis, dead-code stripping, and String Catalog symbol generation.
- Simplified built-in text operations, replacement handling, input-panel service boundaries, and their regression tests.

## 1.7.0 — 2026-07-16

### What's New

- Added built-in Decrease Indent, Increase Indent, and Block Quote operations for selected lines, with configurable indentation width and no external script setup required.
- Added script reordering directly from the input panel on macOS 27 or later.

### Bug Fixes

- Allowed paste retry after granting Accessibility permission without restarting Koecho, while preserving the committed text and original target application.

## 1.6.8 — 2026-07-15

### Distribution

- Signed release artifacts with Developer ID and notarized them with Apple for standard Gatekeeper verification.

### Internal

- Added regression coverage and stronger assertions for output-volume device changes and CoreAudio-dependent components.
- Centralized Speech Analyzer session setup shared by recognition start and transcriber restart.
- Centralized VoiceInputMode defaults and semantic state checks.
- Removed timing-dependent waits from dictation, hotkey, script, input-panel, and voice-input tests.
- Reported unavailable Speech Analyzer tests as disabled instead of silently passing empty test bodies.
- Isolated shared audio-input and speech-model verification state between tests.
- Centralized finalized and in-progress voice-input text editing and input-state writes under clear ownership.
- Extracted and tested replacement-preview tooltip presentation.
- Removed unused voice-input delegate forwarding from the input-panel controller.
- Shared the replacement engine between preview and actual application paths.
- Centralized replacement-shortcut defaults and optional shortcut persistence.
- Removed legacy singular-pattern decoding for replacement rules.
- Named the HistoryStore data directory and documented its migration constraint.
- Extracted and tested shortcut-recorder key event decisions independently of AppKit events.
- Aligned replacement-rule decision records with the implemented confirmation behavior.
- Documented replacement rules at product-scope and detailed-behavior levels.

## 1.6.3 — 2026-07-05

- Improved replacement-rule editing when adding or removing multiple patterns.
- Improved reliability around transcription restarts and audio input handling.
- Added regression coverage for dictation startup, duplicate stripping, and display messages.
- Improved performance for derived settings lists.

## 1.6.2 — 2026-07-04

- Added transcriber restart support.
- Extracted and tested audio-device selection and Speech Analyzer decision rules to improve voice-input reliability.
- Added reusable timeout and speech-model preparation helpers.

## 1.6.1 — 2026-07-04

- Improved audio input level monitoring and added focused tests.
- Moved speech locale modeling into KoechoCore.
- Improved performance by caching derived view collections.

## 1.6.0 — 2026-07-04

- Improved dictation startup handling.
- Added regression coverage for display mapping and duplicate voice-input text.
- Improved clipboard-pasting test isolation.

## 1.5.0 — 2026-06-25

- Refreshed the input panel design and spacing.
- Added app icon switching support.
- Improved script prompts, toolbar states, and dark-mode presentation.
- Updated the README screenshot.

## 1.4.2 — 2026-06-15

- Refresh menu languages after speech locale changes.

## 1.4.1 — 2026-06-11

### Internal

- Refactored input-panel and voice-input state handling, including shared teardown, confirmation phases, insertion-point ownership, replay suppression, locale correction, and speech-model caching.
- Expanded test coverage around the input panel and related platform behavior.

## 1.4.0 — 2026-03-27

### What's New

- **Multi-pattern replacement**: Register multiple source patterns in a single replacement rule (for example, `GitHブ` and `ギットHub` → `GitHub`).
- **Replacement rule UI redesign**: Separate UI for simple replacement and regex modes.

### Bug Fixes

- Fixed a CoreAudio IO thread crash during `restartTranscriber`.
- Fixed text duplication when moving the cursor immediately after voice input.

## 1.3.0 — 2026-03-22

- Added full Japanese localization through a String Catalog.
- Improved Settings window reliability when reopening it from the menu bar.
- Removed non-functional keyboard shortcut indicators from the menu bar.
- Shortened the “Replacement Rules” sidebar label to “Replacement” / “置換”.

## 1.2.0 — 2026-03-20

- **InputPanel toolbar redesign**: Consolidated script and replacement controls into a unified, compact toolbar with consistent button sizing.
- **History popover improvement**: Enlarged the “Show Full Text” popover for better readability without scrolling.
- **Accessibility**: Added text labels to icon-only buttons and changed `HistoryRow` to use a proper Button.

### Internal

- Migrated GCD (`DispatchQueue`, `DispatchWorkItem`) to Swift Concurrency (`Task`, `@MainActor`).
- Modernized legacy APIs.
- Split large views and extracted focused View structs.
- Refactored `InputPanelController` callback wiring.

## 1.1.0 — 2026-03-18

- Added a voice-input **Off** mode. The panel can now open without starting a voice engine for keyboard-only workflows, such as typing Japanese in terminal apps where inline input can be glitchy.

## 1.0.1 — 2026-03-17

- Improved internal code quality and testability across audio devices, script settings, accessibility, speech analysis, and selection handling.

## 1.0.0 — 2026-03-12

Initial release of a lightweight voice input app for macOS.

- Voice input and keyboard editing with real-time recognition.
- Built on macOS Dictation and the Speech framework (macOS 26+).
- Shell script integration for text processing.
- Sample scripts for Claude Code headless mode.
- Supports macOS 14.0 (Sonoma) or later.
