# Claude / Antigravity push-to-talk (AutoHotkey v2)

Hands-free dictation and keyboard scrolling for the Claude desktop app and Antigravity on Windows.

## Keys

| Key | Action |
|---|---|
| Hold **CapsLock** | start dictation, speak |
| Release **CapsLock** | stop dictation and send the message |
| **Esc** while speaking | cancel, nothing is sent |
| **Shift+CapsLock** | toggle the real Caps Lock |
| **Alt+R / Alt+F** | chat up / down |
| **Alt+E / Alt+D** | side pane (artifact, file) up / down |
| **Alt+Q** | put the dictated text back into the text box if the app removed it |
| OneNote: **Alt+W / Alt+S** | up / down |
| OneNote: **Alt+A** | toggle auto-scroll (the page moves up as soon as you write near the bottom) |

CapsLock goes to whichever app window (Claude or Antigravity) was most recently in front.

## Sounds (only when something goes wrong)

- Three low beeps: dictation did not start, or the message was not sent
- Two beeps: the app is not listening right now
- One high beep: listening now

## Setup

1. Install [AutoHotkey v2](https://www.autohotkey.com/) (64-bit).
2. Put both `.ahk` files in the same folder (e.g. `Documents\AutoHotkey`).
3. Double-click `claude-push-to-talk.ahk`. On first run it adds itself to Windows Startup and starts `ptt-watchdog.ahk` by itself.

When the file changes, the script checks it and reloads automatically.

## Files

- `claude-push-to-talk.ahk` – main script (presses the mic / Send buttons through UI Automation)
- `ptt-watchdog.ahk` – watchdog: if the main script hangs for 12 seconds, it kills and restarts it and writes to `debug.log` where it was stuck

## Testing (`cmd.txt`)

Write one word into a file named `cmd.txt` in the script folder; the script reads and deletes it and writes the result to `debug.log`:

| Command | Action |
|---|---|
| `state` | status of both apps |
| `selftest:caps` / `selftest:mark` | do the CapsLock / Esc hotkeys really work? |
| `dry:1,4000` | 4-second push-to-talk without pressing or sending anything |
| `hang:30000` | hang the script for 30s (watchdog test) |
| `front:Claude` | make the next CapsLock go to Claude |
| `scroll:chat,Up` | scroll test |
| `warn` / `cleanup` / `reload` | load warnings / delete temporary files / reload |

## Old code

This repo used to hold a tic-tac-toe app; that code is in `old-tic-tac-toe/`.
