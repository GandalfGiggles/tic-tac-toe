# Claude / Antigravity push-to-talk (AutoHotkey v2)

Windows पर Claude desktop app और Antigravity के लिए hands-free dictation, और keyboard से scroll।

## Keys

| Key | काम |
|---|---|
| **CapsLock** दबाकर रखो | dictation शुरू, बोलो |
| **CapsLock** छोड़ो | dictation बंद और message भेजा जाता है |
| बोलते समय **Esc** | रद्द, कुछ नहीं जाता |
| **Shift+CapsLock** | असली Caps Lock चालू/बंद |
| **Alt+R / Alt+F** | chat ऊपर / नीचे |
| **Alt+E / Alt+D** | बगल वाला हिस्सा (artifact, file) ऊपर / नीचे |
| **Alt+Q** | app ने बोला हुआ text हटा दिया हो तो वापस text box में |
| OneNote: **Alt+W / Alt+S** | ऊपर / नीचे |
| OneNote: **Alt+A** | auto-scroll चालू/बंद (नीचे लिखते ही page ऊपर खिसकता है) |

CapsLock उस app में जाता है जिसकी window सबसे हाल में आगे थी (Claude या Antigravity)।

## आवाज़ें (सिर्फ गड़बड़ होने पर)

- तीन नीची beep: dictation शुरू नहीं हुई, या message नहीं गया
- दो beep: app अभी सुन नहीं रहा
- एक ऊँची beep: अब सुन रहा है

## Setup

1. [AutoHotkey v2](https://www.autohotkey.com/) (64-bit) install करो।
2. दोनों `.ahk` files एक ही folder में रखो (जैसे `Documents\AutoHotkey`)।
3. `claude-push-to-talk.ahk` पर double-click करो। पहली बार चलने पर यह खुद Windows Startup में जुड़ जाती है और `ptt-watchdog.ahk` को खुद चलाती है।

File बदलने पर script खुद जाँचकर reload हो जाती है।

## Files

- `claude-push-to-talk.ahk` – मुख्य script (UI Automation से mic / Send buttons दबाती है)
- `ptt-watchdog.ahk` – निगरानी: मुख्य script 12 सेकंड अटके तो उसे बंद करके दोबारा चालू करती है और `debug.log` में लिखती है कि वह कहाँ अटकी थी

## जाँच (`cmd.txt`)

Script वाले folder में `cmd.txt` नाम की file में एक शब्द लिखो; script उसे पढ़कर मिटा देती है और नतीजा `debug.log` में लिखती है:

| Command | काम |
|---|---|
| `state` | दोनों apps की हालत |
| `selftest:caps` / `selftest:mark` | CapsLock / Esc hotkey सचमुच चलती है? |
| `dry:1,4000` | 4 सेकंड का push-to-talk, बिना कुछ दबाए या भेजे |
| `hang:30000` | script को 30s अटकाओ (watchdog की परीक्षा) |
| `front:Claude` | अगला CapsLock Claude में जाए |
| `scroll:chat,Up` | scroll की जाँच |
| `warn` / `cleanup` / `reload` | load warnings / अस्थायी files मिटाओ / reload |

## पुराना code

पहले यह repo tic-tac-toe का था; वह code `old-tic-tac-toe/` में है।
