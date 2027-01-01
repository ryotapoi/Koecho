# Koecho

[日本語](README.ja.md) · [Changelog](CHANGELOG.md) · [変更履歴（日本語）](CHANGELOG.ja.md)

A lightweight voice input app for macOS.
Invoke with a hotkey, edit text by voice and keyboard, process it with shell scripts, and paste it into the foreground app.

<img src="derived/demo.gif" alt="Koecho demo: dictate text, jump between replacement candidates with Command+G, replace with Command+R, then switch to English">

## Features

- Voice + keyboard: dictate and edit with the keyboard at the same time. Recognition results update in real time
- On-device speech recognition with spoken punctuation and line breaks
- Manual replacement: preview candidates at the caret and replace individual occurrences, selected text, or the whole document
- Built-in text operations: increase or decrease indentation and add block quotes to selected lines without configuring external scripts
- Script integration: transform text with shell scripts
- Japanese (Haas) is available for on-device recognition after downloading it in Manage Languages → Other.

## Requirements

- macOS 27.0 or later

## Installation

Download the latest zip from [Releases](https://github.com/ryotapoi/Koecho/releases), move `Koecho.app` to `/Applications`, and open it.

To build from source, open `Koecho.xcodeproj` in Xcode 27.3 or later.

## Permissions

Koecho requires these permissions:

- Pasting text and reading selected text from the foreground app require permission in Accessibility on macOS 27.0–27.2 or in System & App Protection Override under Privacy & Security on macOS 27.3 and later. Koecho shows the steps in the app.
- Input Monitoring: required for detecting global hotkeys
- Microphone: required for on-device speech recognition

## Usage

### Basic flow

1. Press the hotkey (default: Fn key) to show the floating panel
2. Dictate or type your text
3. Press the hotkey again to confirm and paste into the paste target app
4. Press Escape to cancel

### Paste target

The icon to the right of the Confirm button shows the paste target app. Text is pasted into the frontmost app at that moment. Click the icon to keep the current target.

### Replacement

Words that match the rules registered in Settings → Replacement are underlined. Press Command+G to move the caret to the next candidate and Command+R to replace it.

You can also replace all candidates at once, or turn on automatic replacement in the settings.

### Shortcuts

| Action | Default shortcut |
|--------|------------------|
| Replace at the caret or in the selection | Command+R |
| Replace throughout the document | Command+Shift+R |
| Move to the next replacement candidate | Command+G |
| Move to the previous replacement candidate | Command+Shift+G |
| Toggle voice input | Control+V |
| Switch to the next recognition language | Unassigned |

Customize these in Settings → Shortcuts.

### Script integration

Register shell scripts in the settings. Scripts run via `/bin/sh -c`, receive the full text on stdin, and return the processed result on stdout. Register `examples/echo-env.sh` to see what a script receives. See the [script interface](docs/script-interface.md) for environment variables, auto-run on confirm, and cancellation.

## License

[MIT License](LICENSE)
