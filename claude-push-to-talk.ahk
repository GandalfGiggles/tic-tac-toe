#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut
#Warn LocalSameAsGlobal, Off

; =====================================================================
; Push-to-talk + scroll shortcuts (Claude and Antigravity)
;   Hold CapsLock = speak, release = send   | Esc while speaking = cancel
;   Which app: whichever of Claude / Antigravity has its window on top (the most recently used)
;   Shift+CapsLock = toggle the real Caps Lock
;   Alt+R / Alt+F = chat up / down      | Alt+E / Alt+D = side pane (artifact, file) up / down
;   Alt+Q = put the last dictated text back into the text box (if the app removed it)
;   Sounds: three low beeps = did not start / not sent | two beeps = not listening right now | one high beep = listening now
;   OneNote: auto-scroll as soon as you write near the bottom (toggle with Alt+A) | Alt+W / Alt+S = up / down
;   ptt-watchdog.ahk runs alongside: if this script ever hangs, it kills and restarts it
; =====================================================================
VERSION := "v9.1"

; ============ Settings ============
FOCUS_APP      := true      ; bring the app window to the front while speaking
RETURN_TO_PREV := true      ; after sending, go back to the previous window (OneNote)
MIN_HOLD_MS    := 300       ; shorter press = accidental; sends nothing
SETTLE_MS      := 900       ; send once the dictated text has not changed for this long
APP_NOTCHES    := 2         ; Claude / Antigravity: scroll amount per press
SCROLL_NOTCHES := 4         ; OneNote: scroll amount per press
AUTO_SCROLL    := true      ; OneNote auto-scroll
BOTTOM_ZONE    := 0.90      ; scroll when a stroke ends in the bottom 10% of the window
LOG_ON         := true      ; one line per push-to-talk in debug.log
ALERT_BEEP     := true      ; short beep when something goes wrong (silent when all is well)
DEAF_RESTART   := false     ; if the app is not listening (sound is coming in, no words), restart dictation automatically (false = beep only)
SPEECH_PEAK    := 0.05      ; mic level (0..1) above which we count it as "sound is coming in"

; ============ Apps ============
; For each app: window, button names (UI is in English), text box type, and its own dictation shortcut
;   idle/rec = mic button name when stopped / while recording;  keys = shortcut (used only if the button can't be pressed)
APPS := []
APPS.Push({name: "Claude", win: "Claude ahk_exe claude.exe"
    , idle: ["Dictate", "Press and hold to record"]
    , rec: ["Finish dictation", "Stop dictation"]
    , cancel: ["Cancel dictation"]
    , send: ["Send message", "Send"]
    , busy: ["Stop response"]
    , boxId: "", editTypes: [50004]
    , keys: "^d", holdName: "Press and hold to record"
    , holdDown: "{Ctrl down}{d down}", holdUp: "{d up}{Ctrl up}", holdRep: "{d down}"
    , startWait: 900, stopWait: 1800, clearWait: 2000
    , escCancel: false, enterSends: true, finalizes: false, sendProxy: false, micMustBeOn: false
    , scroll: "gap", fracChat: 0.85, fracArt: 0.50})
; Antigravity: mic = "Record voice memo" → "Stop recording"; Ctrl+M is its shortcut.
; (Never send Ctrl+D here: it stops the agent's running task. Never press "Start Voice mode" either.)
APPS.Push({name: "Antigravity", win: "ahk_exe Antigravity.exe ahk_class Chrome_WidgetWin_1"
    , idle: ["Record voice memo"]
    , rec: ["Stop recording"]
    , cancel: []
    , send: ["Send message"]
    , busy: []
    , boxId: "antigravity.agentSidePanelInputBox", editTypes: [50003, 50004]
    , keys: "^m", holdName: ""
    , holdDown: "", holdUp: "", holdRep: ""
    , startWait: 2500, stopWait: 6000, clearWait: 5000
    , escCancel: true, enterSends: false, finalizes: true, sendProxy: true, micMustBeOn: true
    , scroll: "gap", fracChat: 0.50, fracArt: 0.50})
for app_ in APPS {
    app_.any := []
    app_.any.Push(app_.idle*)
    app_.any.Push(app_.rec*)
}

LOGFILE := A_ScriptDir "\debug.log"
REGKEY  := "HKCU\Software\ClaudePTT"   ; shared with the watchdog (last step, heartbeat, unfinished push-to-talk)
CUR_CTX := "idle"           ; what the script is doing right now
LAST_LIVE := ""             ; last text seen in the box during the previous dictation (restored with Alt+Q)
HB_LAST := 0                ; when the last heartbeat was written
TRACE := []                 ; events of the current push-to-talk (the log's "trace" line)
TRACE_T0 := 0
RAW := {ok: false, down: false, press: 0, up: 0, n: 0, caps: 0}   ; direct (raw) keyboard input: a second source, independent of the hook
CAPS_HK_TICK := 0           ; when the CapsLock hotkey last ran
HOOK_FIXES := 0             ; how many times the keyboard hook was found dead and reinstalled
HOOK_REFRESHES := 0         ; how many times the hook was refreshed as a precaution
PTT_QUEUED := false         ; CapsLock was pressed again while the previous message was being sent: start listening as soon as it finishes
PTT_PHASE  := ""            ; "start" / "hold" / "tail" / "wait"
PTT_T0     := 0             ; when the current push-to-talk started
MISSED_UP  := false
DRY_RUN    := 0             ; testing only (via cmd.txt): run the whole flow without pressing/sending anything in the app
DRY_UNTIL  := 0
SIM_UNTIL  := 0             ; test: treat CapsLock as "held" until this time
PTT_ACTIVE := false         ; push-to-talk is running
PTT_CANCEL := false         ; Esc pressed while speaking
PTT_REC    := false         ; we started dictation and haven't confirmed it stopped
PTT_TG     := 0             ; app window the last push-to-talk went to: {app, hwnd}
KEYS_HELD  := ""            ; keys that release the dictation shortcut if it is being held down
PENDING    := 0
SetWinDelay(-1)             ; no need for AutoHotkey's default 100ms delay after activating a window

; =====================================================================
; Basics: log, errors, notices, startup, automatic reload
; =====================================================================
try {
    if FileGetSize(LOGFILE) > 200000
        FileMove(LOGFILE, A_ScriptDir "\debug.old.log", 1)
}

Log(msg, force := false) {
    if LOG_ON || force
        try FileAppend(FormatTime(, "MM-dd HH:mm:ss") "." A_MSec " | " msg "`n", LOGFILE, "UTF-8")
}

; No unhandled error shows a dialog; it goes to the log instead
OnError(LogError)
LogError(e, mode) {
    try {
        Log("ERROR (" mode "): " e.Message " | what=" e.What " | extra=" e.Extra " | line=" e.Line, true)
    } catch {
        Log("ERROR (" mode ")", true)
    }
    return 1
}

; small notice at the top centre of the screen (not near the cursor, so it doesn't get in the way of writing); empty msg = hide
Status(msg := "", ms := 0) {
    static gen := 0
    gen += 1
    CoordMode("ToolTip", "Screen")
    ToolTip(msg, A_ScreenWidth // 2 - 120, 30, 2)
    if ms {                                 ; hide after ms, but only if no newer notice appeared in between
        g := gen
        SetTimer(() => ((g = gen) ? ToolTip(, , , 2) : 0), -ms)
    }
}

; for the watchdog: keep reporting that the script is alive (every second, and before every UI Automation call)
Heartbeat() {
    global HB_LAST := A_TickCount
    try RegWrite(String(HB_LAST), "REG_SZ", REGKEY, "hb")
}
; breadcrumb: the script's last step in the registry; if the script hangs, the watchdog writes it to the log
BC(s) {
    static last := ""
    if (A_TickCount - HB_LAST >= 500)
        Heartbeat()
    if (s == last)
        return
    last := s
    try RegWrite(FormatTime(, "HH:mm:ss") "." A_MSec " " s, "REG_SZ", REGKEY, "step")
}
; what is running right now; returns the previous value so it can be restored when the task ends ("" = empty/idle)
Ctx(s) {
    global CUR_CTX
    prev := CUR_CTX
    CUR_CTX := (s = "") ? "idle" : s
    BC(CUR_CTX)
    return prev
}
RegGet(name) {
    try {
        return RegRead(REGKEY, name)
    } catch {
        return ""
    }
}
; marker for an unfinished push-to-talk (phase "" = none): if the script hangs midway, it finishes the job from this after restarting
Marker(phase, tg := 0, baseLen := 0) {
    v := (phase = "") ? "0" : ("1|" A_TickCount "|" (tg ? tg.app.name : "") "|" (tg ? tg.hwnd : 0) "|" phase "|" baseLen)
    try RegWrite(v, "REG_SZ", REGKEY, "ptt")
}
; problem alert in the headphones: "warn" = two beeps, "fail" = three low beeps, anything else = one high beep
Beep(kind) {
    if !ALERT_BEEP || DRY_RUN
        return
    try {
        if (kind = "warn") {
            SoundBeep(440, 110)
            SoundBeep(440, 110)
        } else if (kind = "fail") {
            SoundBeep(330, 110)
            SoundBeep(330, 110)
            SoundBeep(330, 160)
        } else {
            SoundBeep(880, 90)
        }
    }
}
Join(arr, sep) {
    out := ""
    for i, v in arr
        out .= ((i > 1) ? sep : "") v
    return out
}
; record an event of the current push-to-talk (shown in the log's "trace" line when something goes wrong)
Ev(what) {
    if PTT_ACTIVE && (TRACE.Length < 80)
        TRACE.Push("+" Round((A_TickCount - TRACE_T0) / 1000, 1) " " what)
}
; send keys to the app in "Event" mode. (During SendInput, AutoHotkey briefly removes its keyboard hook;
; if CapsLock is released at that moment the script never notices, and dictation keeps running.)
KeySend(keys) {
    SendEvent(keys)
}
; Is CapsLock held right now? per the hook; but if raw input saw the key released during this push-to-talk
; (and the hook missed it), treat it as released
KeyHeld() {
    global MISSED_UP
    if SIM_UNTIL
        return A_TickCount < SIM_UNTIL
    if !GetKeyState("CapsLock", "P")
        return false
    if RAW.ok && !RAW.down && (RAW.up > PTT_T0) && (A_TickCount - RAW.up > 250) {
        if !MISSED_UP {
            MISSED_UP := true
            Log("CapsLock release was missed by the keyboard hook (caught via raw input)", true)
        }
        return false
    }
    return true
}
; how many real characters the text has (ignoring whitespace and dots such as "…")
RealLen(str) => StrLen(RegExReplace(str, "[\s\.…]+"))

Log("script started (" VERSION ")")
BC("idle")
try RegWrite(String(DllCall("GetCurrentProcessId", "uint")), "REG_SZ", REGKEY, "pid")
SetTimer(Heartbeat, 1000)
Heartbeat()

; Watchdog script (ptt-watchdog.ahk): if this script hangs, the watchdog kills and restarts it.
; Check first that it will load; check every minute that it is running.
WdAlive() {
    prev := A_DetectHiddenWindows
    DetectHiddenWindows(true)
    r := WinExist("ptt-watchdog.ahk ahk_class AutoHotkey") ? true : false
    DetectHiddenWindows(prev)
    return r
}
StartWatchdog() {
    static badSig := "", runSig := ""
    wd := A_ScriptDir "\ptt-watchdog.ahk"
    if PTT_ACTIVE || !FileExist(wd)
        return
    sig := ""
    try sig := FileGetTime(wd, "M") "|" FileGetSize(wd)
    if (sig = badSig) || ((sig = runSig) && WdAlive())       ; this same file is already running (or doesn't load): nothing to do
        return
    errFile := A_ScriptDir "\watchdog-error.txt"
    rc := -999
    try rc := RunWait(A_ComSpec ' /c ""' A_AhkPath '" /ErrorStdOut=UTF-8 /validate "' wd '" > "' errFile '" 2>&1"', , "Hide")
    if (rc != 0) && (rc != -999) {
        badSig := sig
        Log("watchdog cannot load (rc=" rc "): see watchdog-error.txt", true)
        return
    }
    try FileDelete(errFile)
    try {
        Run('"' A_AhkPath '" "' wd '"')                       ; (if one is already running, the new one replaces it)
        runSig := sig
    }
}
SetTimer(() => StartWatchdog(), -400)
SetTimer(StartWatchdog, 60000)

; Direct (raw) keyboard input: Windows reports every key press/release, via a path separate from the keyboard hook.
; Purpose: (1) notice a CapsLock release even if the hook misses it, (2) reinstall the hook if CapsLock is pressed but the hotkey doesn't run (hook dead),
; (3) remember a CapsLock press made while the previous message is still being sent. If this fails, everything else works as before.
InitRawInput() {
    try {
        rid := Buffer(16, 0)
        NumPut("ushort", 1, "ushort", 6, "uint", 0x100, "ptr", A_ScriptHwnd, rid)   ; keyboard, RIDEV_INPUTSINK
        if DllCall("RegisterRawInputDevices", "ptr", rid, "uint", 1, "uint", 16) {
            RAW.ok := true
            OnMessage(0x00FF, RawInputMsg)
        }
    }
}
RawInputMsg(wParam, lParam, msg, hwnd) {
    static buf := Buffer(64, 0)
    try {
        n := DllCall("GetRawInputData", "ptr", lParam, "uint", 0x10000003, "ptr", buf, "uint*", &sz := 64, "uint", 24, "uint")
        if (n = 0xFFFFFFFF) || (n < 40) || (NumGet(buf, 0, "uint") != 1)        ; 1 = keyboard
            return
        if !NumGet(buf, 8, "ptr")                                                ; key sent by a program (not a real keyboard): ignore
            return
        RAW.n += 1
        if (NumGet(buf, 30, "ushort") != 0x14)                                   ; ignore everything except CapsLock
            return
        t := A_EventInfo ? A_EventInfo : A_TickCount                             ; time of the event
        if (NumGet(buf, 26, "ushort") & 1) {                                     ; released
            RAW.down := false
            RAW.up := t
        } else if !RAW.down {                                                    ; new press (not auto-repeat)
            RAW.down := true
            RAW.press := t
            RAW.caps += 1
            SetTimer(RawPressCheck, -300)
        }
    }
}
; CapsLock has been down for 0.3s: did the hotkey run?
RawPressCheck() {
    global PTT_QUEUED, HOOK_FIXES
    if A_IsSuspended || (CAPS_HK_TICK >= RAW.press - 150)
        return
    if PTT_ACTIVE {
        if (PTT_PHASE = "tail") && RAW.down && !PTT_QUEUED {      ; previous message is still being sent
            PTT_QUEUED := true
            Status("⏳ previous message is being sent — keep holding, I'll listen right after")
            Beep("warn")
        }
        return
    }
    HOOK_FIXES += 1
    Log("CapsLock pressed but the hotkey didn't run (keyboard hook was dead): hook reinstalled", true)
    try InstallKeybdHook(true, true)
    SetCapsLockState("AlwaysOff")
}
InitRawInput()

; Restarted by the watchdog? Then deal with the push-to-talk that was left unfinished
RESTARTED := false
for arg_ in A_Args
    if (arg_ = "/restarted")
        RESTARTED := true
if RESTARTED
    SetTimer(AfterRestart, -1500)
else
    Marker("")

; Windows can silently remove the keyboard hook (then pressing CapsLock does nothing): keep refreshing it while idle
SetTimer(RefreshHook, 30000)
RefreshHook() {
    global HOOK_REFRESHES
    if PTT_ACTIVE || (A_TimeIdlePhysical < 1500)
        return
    try {
        InstallKeybdHook(true, true)
        HOOK_REFRESHES += 1
    }
}

; On first run, add itself to Windows Startup
try {
    if !FileExist(A_Startup "\claude-push-to-talk.lnk")
        FileCreateShortcut(A_ScriptFullPath, A_Startup "\claude-push-to-talk.lnk", A_ScriptDir)
}

; When the script file changes, first check that it loads, then reload (a broken file doesn't take down the old version)
SelfSig() {
    try {
        return FileGetTime(A_ScriptFullPath, "M") "|" FileGetSize(A_ScriptFullPath)
    } catch {
        return ""
    }
}
LOADED_SIG := SelfSig()
SetTimer(CheckSelfUpdate, 2000)
CheckSelfUpdate() {
    static pending := "", failed := ""
    if PTT_ACTIVE
        return
    sig := SelfSig()
    if (sig = "" || sig = LOADED_SIG || sig = failed) {
        pending := ""
        return
    }
    if (sig != pending) {          ; the file may still be being written: wait until next time
        pending := sig
        return
    }
    errFile := A_ScriptDir "\load-error.txt"
    rc := -999
    try rc := RunWait(A_ComSpec ' /c ""' A_AhkPath '" /ErrorStdOut=UTF-8 /validate "' A_ScriptFullPath '" > "' errFile '" 2>&1"', , "Hide")
    if PTT_ACTIVE                  ; push-to-talk started during the check: don't reload now
        return
    if (rc = 0 || rc = -999) {
        try FileDelete(errFile)
        Log("new version found, reloading")
        Reload()
        Sleep(3000)
        return
    }
    failed := sig
    pending := ""
    Log("new version cannot load (rc=" rc "): see load-error.txt; the old one keeps running", true)
}

; =====================================================================
; UI Automation: direct access to the buttons and text box of the app window
; (Windows' own COM interface; no external library)
; =====================================================================
class UIA {
    static obj := 0
    static walker := 0
    static guids := Map()
    static timeout := 0
    static IID_INVOKE := "{fb377fbe-8ea6-46d5-9c73-6499642d3059}"
    static IID_VALUE  := "{a94cd8b1-0844-4cd6-9d2d-640537ab39e9}"
    static IID_TOGGLE := "{94cf8058-9b8d-4ab9-8bfd-4cd0a33c8c70}"
    static IID_EXPAND := "{619be086-1f4e-4ee4-bafa-210128738730}"
    static IID_LEGACY := "{828055ad-355b-4435-86d5-3b51c14a9b1b}"

    static Init() {
        if this.obj
            return
        if (A_PtrSize != 8)
            throw Error("64-bit AutoHotkey required")
        try {                                            ; newer UIA: a time limit per call, so the script doesn't hang when the app is busy
            o := ComObject("{e22ad333-b25f-460c-83d0-0581107395c9}", "{34723aff-0c9d-49d0-9896-7ab52df8cd8a}")
            ComCall(61, o, "uint", 1500)                 ; ConnectionTimeout (ms)
            ComCall(63, o, "uint", 2500)                 ; TransactionTimeout (ms)
            ComCall(62, o, "uint*", &tt := 0)
            this.timeout := tt
            this.obj := o
        } catch {
            this.obj := ComObject("{ff48dba4-60ef-4201-aa87-54103eef594e}", "{30cbe57d-d9d0-452a-ab13-7ac5ac4825ee}")
        }
        this.walker := this.Get(16, this.obj)           ; RawViewWalker
    }
    ; COM call whose last (out) parameter is an interface: wrap and return it (0 if none)
    static Get(idx, obj, args*) {
        BC(CUR_CTX "|G" idx)
        args.Push("ptr*", &p := 0)
        ComCall(idx, obj, args*)
        return p ? ComValue(13, p) : 0
    }
    static FromHandle(hwnd) {
        this.Init()
        return this.Get(6, this.obj, "ptr", hwnd)
    }
    static Parent(el)                      => this.Get(3, this.walker, "ptr", el)
    static FindFirst(el, cond, scope := 4) => this.Get(5, el, "int", scope, "ptr", cond)
    static CondAnd(c1, c2)                 => this.Get(25, this.obj, "ptr", c1, "ptr", c2)
    static CondOr(c1, c2)                  => this.Get(28, this.obj, "ptr", c1, "ptr", c2)
    static FindAll(el, cond, scope := 4) {
        out := []
        arr := this.Get(6, el, "int", scope, "ptr", cond)
        if !arr
            return out
        ComCall(3, arr, "int*", &n := 0)
        Loop n {
            p := this.Get(4, arr, "int", A_Index - 1)
            if p
                out.Push(p)
        }
        return out
    }

    ; condition: numeric property (e.g. control type) = val
    static CondInt(propId, val) {
        this.Init()
        v := Buffer(24, 0)
        NumPut("ushort", 3, v, 0)                        ; VT_I4
        NumPut("int", val, v, 8)
        return this.Get(23, this.obj, "int", propId, "ptr", v)
    }
    ; condition: text property (e.g. name) = str
    static CondStr(propId, str) {
        this.Init()
        v := Buffer(24, 0)
        b := DllCall("oleaut32\SysAllocString", "wstr", str, "ptr")
        NumPut("ushort", 8, v, 0)                        ; VT_BSTR
        NumPut("ptr", b, v, 8)
        try {
            return this.Get(23, this.obj, "int", propId, "ptr", v)
        } finally {
            DllCall("oleaut32\SysFreeString", "ptr", b)
        }
    }

    ; ----- element properties -----
    static Str(el, idx) {
        BC(CUR_CTX "|S" idx)
        ComCall(idx, el, "ptr*", &b := 0)
        if !b
            return ""
        s := StrGet(b, "UTF-16")
        DllCall("oleaut32\SysFreeString", "ptr", b)
        return s
    }
    static Int(el, idx) {
        BC(CUR_CTX "|I" idx)
        ComCall(idx, el, "int*", &v := 0)
        return v
    }
    static CType(el)    => this.Int(el, 21)
    static GetName(el)  => this.Str(el, 23)
    static HasFocus(el) => this.Int(el, 26)
    static Enabled(el)  => this.Int(el, 28)
    static SetFocus(el) {
        BC(CUR_CTX "|focus")
        ComCall(3, el)
    }
    static Rect(el) {
        BC(CUR_CTX "|R")
        r := Buffer(16, 0)
        ComCall(43, el, "ptr", r)
        return {l: NumGet(r, 0, "int"), t: NumGet(r, 4, "int"), r: NumGet(r, 8, "int"), b: NumGet(r, 12, "int")}
    }

    ; ----- patterns (pressing buttons, reading text) -----
    static Pattern(el, patternId, iid) {
        if !this.guids.Has(iid) {
            g := Buffer(16, 0)
            DllCall("ole32\CLSIDFromString", "wstr", iid, "ptr", g, "hresult")
            this.guids[iid] := g
        }
        p := 0
        BC(CUR_CTX "|P" patternId)
        try {
            ComCall(14, el, "int", patternId, "ptr", this.guids[iid], "ptr*", &p)
        } catch {
            p := 0
            ComCall(16, el, "int", patternId, "ptr*", &p)
        }
        return p ? ComValue(13, p) : 0
    }
    ; "press" a button: Chromium exposes only one of these patterns per button, so use whichever exists
    static Press(el) {
        p := this.Pattern(el, 10000, this.IID_INVOKE)
        if p {
            BC(CUR_CTX "|invoke")
            ComCall(3, p)
            BC(CUR_CTX "|invoked")
            return "invoke"
        }
        p := this.Pattern(el, 10015, this.IID_TOGGLE)
        if p {
            BC(CUR_CTX "|toggle")
            ComCall(3, p)
            BC(CUR_CTX "|toggled")
            return "toggle"
        }
        p := this.Pattern(el, 10005, this.IID_EXPAND)
        if p {
            BC(CUR_CTX "|expand")
            ComCall(5, p, "int*", &st := 0)
            ComCall((st = 0) ? 3 : 4, p)
            BC(CUR_CTX "|expanded")
            return "expand"
        }
        p := this.Pattern(el, 10018, this.IID_LEGACY)
        if p {
            BC(CUR_CTX "|legacy")
            ComCall(4, p)
            BC(CUR_CTX "|legacydone")
            return "legacy"
        }
        return ""
    }
    static Value(el) {
        p := this.Pattern(el, 10002, this.IID_VALUE)
        return p ? this.Str(p, 4) : ""
    }
}

; =====================================================================
; Microphone level (only how loud the sound is; the audio itself is never read or stored)
; This shows when someone is speaking but the app isn't showing any words
; =====================================================================
class Mic {
    static meters := 0
    static defMeter := 0
    static Init() {
        this.meters := []
        this.defMeter := 0
        try {
            en := ComObject("{BCDE0395-E52F-467C-8E3D-C4579291692E}", "{A95664D2-9614-4F35-A746-DE8DB63617E6}")
            iid := Buffer(16, 0)
            DllCall("ole32\CLSIDFromString", "wstr", "{C02216F6-8C67-4B5B-9D00-D008E73E0064}", "ptr", iid, "hresult")
            try {                                                         ; Windows' default microphone
                ComCall(4, en, "int", 1, "int", 0, "ptr*", &pdef := 0)    ; GetDefaultAudioEndpoint(capture, console)
                if pdef {
                    ddev := ComValue(13, pdef)
                    ComCall(3, ddev, "ptr", iid, "uint", 23, "ptr", 0, "ptr*", &pm0 := 0)
                    if pm0
                        this.defMeter := ComValue(13, pm0)
                }
            }
            ComCall(3, en, "int", 1, "uint", 1, "ptr*", &pc := 0)         ; EnumAudioEndpoints(capture, active)
            if !pc
                return
            coll := ComValue(13, pc)
            ComCall(3, coll, "uint*", &cnt := 0)
            Loop cnt {
                try {
                    ComCall(4, coll, "uint", A_Index - 1, "ptr*", &pd := 0)
                    if !pd
                        continue
                    dev := ComValue(13, pd)
                    ComCall(3, dev, "ptr", iid, "uint", 23, "ptr", 0, "ptr*", &pm := 0)   ; Activate(IAudioMeterInformation)
                    if pm
                        this.meters.Push(ComValue(13, pm))
                }
            }
        }
    }
    static Count() => IsObject(this.meters) ? this.meters.Length : 0
    ; highest level across all microphones (0..1); -1 if no meter
    static Peak() {
        if !IsObject(this.meters)
            this.Init()
        if !this.meters.Length
            return -1
        mx := 0.0
        for m in this.meters {
            try {
                ComCall(3, m, "float*", &pk := 0.0)
                if (pk > mx)
                    mx := pk
            }
        }
        return mx
    }
    ; level of the default microphone only; -1 if none
    static DefPeak() {
        if !this.defMeter
            return -1
        try {
            ComCall(3, this.defMeter, "float*", &pk := 0.0)
            return pk
        }
        return -1
    }
}

; =====================================================================
; Picking the app window, and finding its composer (text box + buttons)
; Everywhere: tg = {app: an app from the list above, hwnd: its window}
; =====================================================================
InList(arr, v) {
    for x in arr
        if (x = v)
            return true
    return false
}

; wait until fn() returns something (at most timeout ms)
WaitFor(fn, timeout, interval := 40) {
    t0 := A_TickCount
    Loop {
        try {
            r := fn()
            if r
                return r
        }
        if (A_TickCount - t0 >= timeout)
            return 0
        Sleep(interval)
    }
}

; the app's main window (topmost), 0 if none
AppWin(app) {
    try {
        for h in WinGetList(app.win)
            if (WinGetTitle(h) != "")
                return h
    }
    return 0
}

; which app push-to-talk / scroll goes to: the one whose window is highest in z-order (minimized ones last)
PickTarget(fresh := false) {
    static last := 0, lastT := 0
    if !fresh && last && (A_TickCount - lastT < 300) && WinExist(last.hwnd)
        return last
    order := Map()
    try {
        for i, h in WinGetList()                         ; all windows, top to bottom
            order[h] := i
    }
    best := 0
    bestRank := 0x7FFFFFFF
    for app in APPS {
        h := AppWin(app)
        if !h
            continue
        rank := order.Has(h) ? order[h] : 50000
        try {
            if (WinGetMinMax(h) = -1)
                rank += 100000
        }
        if (rank < bestRank) {
            bestRank := rank
            best := {app: app, hwnd: h}
        }
    }
    last := best
    lastT := A_TickCount
    return best
}

; wake up the Chromium/Electron accessibility tree
ActivateA11y(hwnd) {
    try PostMessage(0x3D, 0, 1, , hwnd)
    try {
        for c in WinGetControlsHwnd(hwnd)
            try PostMessage(0x3D, 0, 1, , c)
    }
}

; condition: a Button whose name is any of these (built once, then cached)
ButtonCond(names) {
    static cache := Map()
    key := ""
    for nm in names
        key .= nm "|"
    if !cache.Has(key) {
        c := 0
        for nm in names {
            n := UIA.CondStr(30005, nm)
            c := c ? UIA.CondOr(c, n) : n
        }
        cache[key] := UIA.CondAnd(UIA.CondInt(30003, 50000), c)
    }
    return cache[key]
}
; first Button with any of the given names: {el, name} or 0
FindButton(root, names) {
    if !names.Length
        return 0
    el := UIA.FindFirst(root, ButtonCond(names))
    return el ? {el: el, name: UIA.GetName(el)} : 0
}
; same, across the whole window; 0 if the app is busy or not responding (no error)
Btn(tg, names) {
    try {
        return FindButton(UIA.FromHandle(tg.hwnd), names)
    } catch {
        return 0
    }
}

; condition: the app's text box (by control type)
EditCond(app) {
    static cache := Map()
    if !cache.Has(app.name) {
        c := 0
        for t in app.editTypes {
            n := UIA.CondInt(30003, t)
            c := c ? UIA.CondOr(c, n) : n
        }
        cache[app.name] := c
    }
    return cache[app.name]
}

; Claude: climb up from the mic button to the container that also holds the text box
ComposerByMic(tg) {
    app := tg.app
    d := FindButton(UIA.FromHandle(tg.hwnd), app.any)
    if !d
        return 0
    p := d.el
    Loop 6 {
        p := UIA.Parent(p)
        if !p
            return 0
        ed := UIA.FindFirst(p, EditCond(app))
        if ed
            return {dEl: d.el, dname: d.name, box: p, edit: ed}
    }
    return 0
}

; Antigravity: climb up from the text box to the container whose id is app.boxId (works even when the mic is hidden).
; (Searching for that container by id directly makes FindAll return nothing, so we climb up from the text box)
; If several chats are open: the one recording > the one whose text box has the cursor > the first
ComposerByBox(tg) {
    app := tg.app
    best := 0
    bestRank := 0
    for ed in UIA.FindAll(UIA.FromHandle(tg.hwnd), EditCond(app)) {
        try {
            box := 0
            p := ed
            Loop 8 {
                p := UIA.Parent(p)
                if !p
                    break
                if (UIA.Str(p, 29) = app.boxId) {        ; AutomationId
                    box := p
                    break
                }
            }
            if !box
                continue                                 ; some other text box (search, comment…)
            r := UIA.Rect(box)
            if (r.r - r.l < 100) || (r.b - r.t < 20)
                continue                                 ; hidden
            d := FindButton(box, app.any)
            rank := (d && InList(app.rec, d.name)) ? 3 : (UIA.HasFocus(ed) ? 2 : 1)
            if (rank > bestRank) {
                bestRank := rank
                best := {dEl: d ? d.el : 0, dname: d ? d.name : "", box: box, edit: ed}
            }
        }
    }
    return best
}

; {dEl, dname, box, edit} or 0 (dEl = mic button, 0 if not visible); if wait > 0, wake the tree and retry
GetComposer(tg, wait := 0) {
    t0 := A_TickCount
    Loop {
        try {
            c := (tg.app.boxId != "") ? ComposerByBox(tg) : ComposerByMic(tg)
            if c
                return c
        }
        if (A_TickCount - t0 >= wait)
            return 0
        ActivateA11y(tg.hwnd)
        Sleep(150)
    }
}

; the same composer again: in Antigravity, look inside the same container first (so we don't grab a different chat)
Reget(tg, ui, wait := 0) {
    if ui && (tg.app.boxId != "") {
        try {
            ed := UIA.FindFirst(ui.box, EditCond(tg.app))
            if ed {
                d := FindButton(ui.box, tg.app.any)
                return {dEl: d ? d.el : 0, dname: d ? d.name : "", box: ui.box, edit: ed}
            }
        }
    }
    return GetComposer(tg, wait)
}

; text in the text box (throws if the element has gone stale)
EditText(edit) => Trim(UIA.Value(edit), " `t`r`n")

EnabledSend(app, box) {
    d := FindButton(box, app.send)
    return (d && UIA.Enabled(d.el)) ? d.el : 0
}

; what's in the composer. If Antigravity's text can't be read but the app itself shows Send enabled, return "?" (i.e. not empty)
Content(tg, ui) {
    txt := EditText(ui.edit)
    if (txt = "") && tg.app.sendProxy && FindButton(ui.box, tg.app.idle) && EnabledSend(tg.app, ui.box)
        return "?"
    return txt
}

EnsureActive(hwnd) {
    Loop 3 {
        if WinActive(hwnd)
            return true
        try WinActivate(hwnd)
        WinWaitActive(hwnd, , 0.4)
    }
    return WinActive(hwnd) ? true : false
}

RestoreWin(prevWin, hwnd) {
    if !RETURN_TO_PREV || !prevWin || (prevWin = hwnd)
        return
    try {
        if WinActive(hwnd) && WinExist(prevWin)
            WinActivate(prevWin)
    }
}

; bring the app forward and put the cursor in its text box; true only once confirmed (only then is it safe to send keys to the app)
FocusEdit(tg, ui) {
    try {
        if !EnsureActive(tg.hwnd)
            return false
        if UIA.HasFocus(ui.edit)
            return true
        UIA.SetFocus(ui.edit)
        return WaitFor(() => UIA.HasFocus(ui.edit), 400) ? true : false
    }
    return false
}

; pressing a button: first bring the app window forward. (Pressing a button in a background window made the UI Automation call
; not return until the foreground window changed: the script hung for 37 minutes.) If it can't be brought forward, don't press at all.
PressOn(tg, el) {
    if !EnsureActive(tg.hwnd)
        return ""
    return UIA.Press(el)
}

; current state of the mic button: "rec" (recording) / "idle" (stopped) / "" (mic button not visible at all)
; trust the remembered button only if it says "recording"; otherwise search the composer container afresh, finally the whole window
MicState(tg, ui) {
    app := tg.app
    if ui {
        if ui.dEl {
            try {
                if InList(app.rec, UIA.GetName(ui.dEl))
                    return "rec"
            }
        }
        try {
            d := FindButton(ui.box, app.any)
            if d {
                ui.dEl := d.el
                ui.dname := d.name
                return InList(app.rec, d.name) ? "rec" : "idle"
            }
        }
    }
    d := Btn(tg, app.any)
    return d ? (InList(app.rec, d.name) ? "rec" : "idle") : ""
}

; what's visible around the composer when something goes wrong (buttons and short notices): goes to the log to help find the cause
Snapshot(tg, ui) {
    static cond := 0
    out := ""
    try {
        if !ui
            return ""
        if !cond
            cond := UIA.CondOr(UIA.CondInt(30003, 50000), UIA.CondOr(UIA.CondInt(30003, 50020), UIA.CondInt(30003, 50017)))
        top := ui.box
        br := UIA.Rect(ui.box)
        Loop 3 {                                         ; up to 3 levels above the composer, until the container gets too big
            p := UIA.Parent(top)
            if !p
                break
            r := UIA.Rect(p)
            if (r.b - r.t > (br.b - br.t) * 2 + 400)
                break
            top := p
        }
        cnt := 0
        for el in UIA.FindAll(top, cond) {
            try {
                nm := UIA.GetName(el)
                if (nm = "")
                    continue
                cnt += 1
                if (cnt > 30)
                    break
                isBtn := (UIA.CType(el) = 50000)
                out .= (isBtn ? "[" : "<") SubStr(StrReplace(nm, "`n", " "), 1, 70) (isBtn ? (UIA.Enabled(el) ? "]" : "](off)") : ">") " "
            }
        }
    }
    return (out = "") ? "" : (" | nearby: " out)
}

; Per-text-box memory (in the registry): n = how many times text was seen arriving while speaking,
; d = longest delay from sound to text appearing (ms), p = typical peak mic level while speaking (x1000)
CalGet(surf) {
    try {
        p := StrSplit(RegGet("cal:" surf), "|")
        if (p.Length = 3)
            return {n: Integer(p[1]), d: Integer(p[2]), p: Integer(p[3]) / 1000}
    }
    return {n: 0, d: 0, p: 0.0}
}
CalAdd(surf, delay, peak) {
    if (delay < 0) || (delay > 60000)
        return
    c := CalGet(surf)
    pk := c.n ? (c.p * 0.7 + peak * 0.3) : peak
    try RegWrite(Min(c.n + 1, 99) "|" Max(delay, Round(c.d * 0.9)) "|" Round(pk * 1000), "REG_SZ", REGKEY, "cal:" surf)
}

; keep the accessibility tree awake so CapsLock works instantly
SetTimer(KeepWarm, 20000)
KeepWarm() {
    if PTT_ACTIVE
        return
    prev := Ctx("keepwarm")
    try {
        for app in APPS {
            try {
                hwnd := AppWin(app)
                if hwnd && !Btn({app: app, hwnd: hwnd}, app.any)
                    ActivateA11y(hwnd)
            }
        }
    } finally {
        Ctx(prev)
    }
}

; =====================================================================
; Push-to-talk
; =====================================================================
SetCapsLockState("AlwaysOff")
SetKeyDelay(10, 5)                      ; speed of KeySend (SendEvent)

*CapsLock:: {
    global CAPS_HK_TICK := A_TickCount
    if GetKeyState("Shift", "P")
        SetCapsLockState(GetKeyState("CapsLock", "T") ? "AlwaysOff" : "AlwaysOn")
    else
        PushToTalk()
}

; Hotkey conditions are window-based, not expressions (#HotIf …). An expression condition is evaluated by the script's
; main thread every time; if that thread is busy, the keyboard hook stalls, and when that happens Windows
; silently removes the hook: then no hotkey works, CapsLock included. A window condition is checked by the hook itself, instantly.
; While push-to-talk is running, a marker window (placed off-screen) exists; that is the Esc condition.
; (The condition uses that window's handle, not its title: looking up a title would also make the hook wait for the main thread.)
PTT_MARK := Gui("+ToolWindow -Caption +Disabled", "PTT-ACTIVE-MARK")
PttMark(on) {
    try {
        if on
            PTT_MARK.Show("NA x-32000 y-32000 w1 h1")
        else
            PTT_MARK.Hide()
    }
}
MarkShown() => WinExist("ahk_id " PTT_MARK.Hwnd) ? 1 : 0
HotIfWinExist("ahk_id " PTT_MARK.Hwnd)
Hotkey("*Esc", EscCancel)               ; Esc while speaking / sending = cancel
HotIf()
EscCancel(*) {
    global PTT_CANCEL := true
}

PushToTalk() {
    global PTT_ACTIVE, PTT_CANCEL, PTT_REC, PTT_QUEUED, PTT_PHASE, PTT_T0
    if PTT_ACTIVE
        return
    if DRY_RUN && (A_TickCount > DRY_UNTIL)
        SetDry(0)
    PTT_ACTIVE := true
    try {
        Loop {
            PTT_CANCEL := false
            PTT_REC := false
            queued := PTT_QUEUED
            PTT_QUEUED := false
            PTT_T0 := A_TickCount
            PTT_PHASE := "start"
            PttMark(true)
            try {
                DoPushToTalk(queued)
            } catch as e {
                Log("PTT error: " e.Message " | what=" e.What " | extra=" e.Extra " | line=" e.Line, true)
                Status("✗ push-to-talk error (see debug.log)", 2500)
                Beep("fail")
            }
            ReleaseHeldKeys()
            Marker("")
            if !(PTT_QUEUED && KeyHeld())           ; CapsLock pressed and held again? then start the next one immediately
                break
            Log("PTT: next one started right after the previous (CapsLock was already held)")
        }
        PTT_PHASE := "wait"
        Ctx("ptt:keywait")
        WaitCapsUp()
    } finally {
        PttMark(false)
        PTT_ACTIVE := false
        PTT_QUEUED := false
        PTT_PHASE := ""
        Ctx("")
        if PTT_REC
            SetTimer(SafetyStop, -1500)
    }
}

; If CapsLock is still held (cancelled with Esc, or the 5 minutes ran out), wait for release; otherwise the held key's auto-repeat
; would start a new push-to-talk. If the hook missed the release, raw input tells us; then refresh the hook and move on.
WaitCapsUp() {
    if SIM_UNTIL
        return
    Loop 1200 {                                      ; at most 10 minutes
        if KeyWait("CapsLock", "T0.5")
            return
        if RAW.ok && !RAW.down && (RAW.up > PTT_T0) && (A_TickCount - RAW.up > 250)
            break
    }
    Log("hook didn't report the CapsLock release: hook refreshed", true)
    try InstallKeybdHook(true, true)
}

; if the dictation shortcut is still held down, release it (so Ctrl doesn't stay stuck)
ReleaseHeldKeys(*) {
    global KEYS_HELD
    if (KEYS_HELD != "") {
        up := KEYS_HELD
        KEYS_HELD := ""
        KeySend(up)
        try RegWrite("", "REG_SZ", REGKEY, "held")
    }
}
OnExit(ReleaseHeldKeys)

; if dictation we started was not confirmed stopped, stop it (so the mic doesn't stay open);
; if the app's tree isn't visible, keep retrying for 20 seconds
SafetyStop() {
    global PTT_REC
    static tries := 0
    if PTT_ACTIVE {
        tries := 0
        return
    }
    done := true
    prev := Ctx("safety")
    try {
        tg := PTT_TG
        if tg && WinExist(tg.hwnd) {
            sb := Btn(tg, tg.app.rec)
            if sb {
                prevWin := WinExist("A")
                Log("safety[" tg.app.name "]: dictation was left running, stopped it [" sb.name "]: " PressOn(tg, sb.el), true)
                RestoreWin(prevWin, tg.hwnd)
            } else if !Btn(tg, tg.app.idle) && !tg.app.finalizes && (tries < 10) {
                done := false                            ; shows neither running nor stopped: the tree isn't visible yet
            }
        }
    }
    Ctx(prev)
    if done {
        tries := 0
        PTT_REC := false
    } else {
        tries += 1
        SetTimer(SafetyStop, -2000)
    }
}

; wait until the mic button shows "recording". 1 = started, 0 = didn't (button still shows stopped),
; -1 = unknown (button not visible: then don't press anything again on a guess, or a running recording might get stopped)
WaitRec(tg, box, timeout) {
    app := tg.app
    t0 := A_TickCount
    st := -1
    Loop {
        st := -1
        try {
            d := FindButton(box, app.any)
            if d
                st := InList(app.rec, d.name) ? 1 : 0
        }
        if (st = -1) && Btn(tg, app.rec)                 ; the container may have changed: look in the whole window
            st := 1
        if (st = 1)
            return 1
        el := A_TickCount - t0
        if (el >= timeout) && ((st = 0) || (el >= timeout + 1500))
            break
        Sleep(40)
    }
    return st
}

; the stopped (idle) mic button: in that composer if box is given, otherwise in the whole window
IdleBtn(tg, box := 0) {
    if box {
        try {
            return FindButton(box, tg.app.idle)
        }
    }
    return Btn(tg, tg.app.idle)
}
; did recording stop? idle mic is visible; or (in an app like Antigravity, which "finalizes" for a while after stopping) the stop button is gone
Stopped(tg, box := 0) {
    if IdleBtn(tg, box)
        return true
    return (tg.app.finalizes && !Btn(tg, tg.app.rec)) ? true : false
}
WaitIdle(tg, timeout, box := 0) => WaitFor(() => Stopped(tg, box), timeout)

; wait until the composer is empty (i.e. the message was sent)
WaitCleared(tg, ui, timeout) {
    t0 := A_TickCount
    Loop {
        txt := "?"
        try {
            txt := Content(tg, ui)
        } catch {
            ui2 := GetComposer(tg)
            if ui2
                try txt := Content(tg, ui2)
        }
        if (txt = "")
            return true
        if (A_TickCount - t0 >= timeout)
            return false
        Sleep(50)
    }
}

; returns how it started: "uia" (button), "keys" (shortcut tap), "hold" (shortcut held), "already", or ""
; holding the key makes Claude cut long dictations short, so that is only the last resort
StartDictation(tg, ui) {
    global KEYS_HELD
    app := tg.app
    if InList(app.rec, ui.dname)
        return "already"
    if DRY_RUN
        return "dry"
    if !ui.dEl
        return ""
    if app.micMustBeOn {
        try {
            if !UIA.Enabled(ui.dEl)
                return ""
        }
    }
    holdStyle := (app.holdName != "") && (ui.dname = app.holdName)
    Loop 2 {
        ; usually button first, then shortcut tap; reverse order in the "Press and hold…" chat
        r := 0
        if ((A_Index = 1) = holdStyle) {
            if FocusEdit(tg, ui) {                       ; shortcut only when the cursor is definitely in this text box
                KeySend(app.keys)
                r := WaitRec(tg, ui.box, app.startWait)
                if (r = 1)
                    return "keys"
            }
        } else {
            try PressOn(tg, ui.dEl)
            r := WaitRec(tg, ui.box, app.startWait)
            if (r = 1)
                return "uia"
        }
        if (r < 0)                                       ; mic button vanished: state unknown, don't press anything again
            return ""
    }
    if holdStyle && FocusEdit(tg, ui) {
        KeySend(app.holdDown)
        KEYS_HELD := app.holdUp
        try RegWrite(app.holdUp, "REG_SZ", REGKEY, "held")
        if (WaitRec(tg, ui.box, 1200) = 1)
            return "hold"
        ReleaseHeldKeys()
    }
    return ""
}

; returns true if dictation is confirmed stopped
; preferKeys: if it was started with a shortcut tap, stop it the same way first
StopDictation(tg, preferKeys := false, ui := 0) {
    app := tg.app
    if DRY_RUN
        return true
    box := (ui && app.boxId != "") ? ui.box : 0
    if (KEYS_HELD != "") {
        ReleaseHeldKeys()
        if WaitIdle(tg, 2500, box)
            return true
    }
    sb := WaitFor(() => Btn(tg, app.rec), 500)
    Loop 2 {
        if !sb                                           ; not showing as running: fine if stopped, otherwise don't press anything else
            return Stopped(tg, box)
        if ((A_Index = 1) = preferKeys) && ui && FocusEdit(tg, ui) {
            KeySend(app.keys)
        } else {
            try PressOn(tg, sb.el)
        }
        if WaitIdle(tg, app.stopWait, box)
            return true
        sb := Btn(tg, app.rec)
    }
    Log("PTT: could not confirm that dictation stopped", true)
    return false
}

; cancel, the app's own way (then the dictated text never reaches the box):
; Claude: the "Cancel dictation" button; Antigravity: Esc in the text box
CancelDictation(tg, ui) {
    app := tg.app
    if DRY_RUN
        return true
    if (KEYS_HELD != "")
        return false
    try {
        cb := Btn(tg, app.cancel)
        if cb {
            PressOn(tg, cb.el)
            return WaitFor(() => IdleBtn(tg), 2000) ? true : false
        }
        if app.escCancel && ui && Btn(tg, app.rec) && FocusEdit(tg, ui) {
            KeySend("{Esc}")
            return WaitFor(() => IdleBtn(tg, ui.box), 2500) ? true : false
        }
    }
    return false
}

; clear the text that came into the box (only once focus on the text box is confirmed)
ClearComposer(tg, ui) {
    try {
        if DRY_RUN || (EditText(ui.edit) = "")
            return
        if FocusEdit(tg, ui)
            KeySend("^a{Delete}")
    }
}

; returns "uia" (Send button), "enter", or ""
SendComposer(tg, ui) {
    app := tg.app
    if DRY_RUN
        return ""
    focused := FocusEdit(tg, ui)                         ; app in front, cursor in the text box
    busyNow := Btn(tg, app.busy) ? true : false          ; app is replying: Stop replaces the Send button, so waiting long for Send is pointless
    b := WaitFor(() => EnabledSend(app, ui.box), busyNow ? 500 : 2500, 80)
    if b {
        try {
            PressOn(tg, b)
        } catch as e {
            Log("Press(Send) error: " e.Message, true)
        }
        if WaitCleared(tg, ui, app.clearWait)
            return "uia"
    }
    if app.enterSends && focused {                       ; fallback: Enter (only if the cursor is definitely in the text box)
        try {
            if UIA.HasFocus(ui.edit) {
                KeySend("{Enter}")
                if WaitCleared(tg, ui, 2000)
                    return "enter"
            }
        }
    }
    return ""
}

; if the app is replying and sending fails, send automatically as soon as it finishes
StartPending(tg) {
    global PENDING := {tg: tg, t0: A_TickCount}
    SetTimer(PendingTick, 800)
}
CancelPending() {
    global PENDING
    if PENDING {
        PENDING := 0
        SetTimer(PendingTick, 0)
    }
}
PendingTick() {
    if !PENDING || PTT_ACTIVE
        return
    prev := Ctx("pending")
    try {
        tg := PENDING.tg
        ui := GetComposer(tg)
        if ui {
            if (A_TickCount - PENDING.t0 > 300000) || (EditText(ui.edit) = "") {
                CancelPending()                          ; too long, or the user sent/cleared it themselves
            } else if EnabledSend(tg.app, ui.box) {
                prevWin := WinExist("A")
                if SendComposer(tg, ui) {
                    Log("pending: sent")
                    Status("✓ sent", 1200)
                    CancelPending()
                }
                RestoreWin(prevWin, tg.hwnd)
            }
        }
    }
    Ctx(prev)
}

; for the log when starting fails: the state at that moment
StartWhy(tg, ui, textBefore) {
    s := " | act=" (WinActive(tg.hwnd) ? 1 : 0)
    if ui {
        s .= " mic=[" ui.dname "] textBefore=" StrLen(textBefore)
        try s .= " micOn=" (ui.dEl ? UIA.Enabled(ui.dEl) : "-") " editFoc=" UIA.HasFocus(ui.edit)
    }
    return s
}

; Has this text just been sent as a message to the chat? (In Claude's project chat every sent message has
; a button named "Show message actions for You said: …")
SentCheck(tg, text) {
    if (tg.app.name != "Claude")
        return false
    key := SubStr(RegExReplace(Trim(text, " `t`r`n"), "\s+", " "), 1, 12)
    if (StrLen(key) < 6)
        return false
    n := 0
    for el in UIA.FindAll(UIA.FromHandle(tg.hwnd), UIA.CondInt(30003, 50000)) {
        n += 1
        if (n > 2000)
            break
        try {
            nm := UIA.GetName(el)
            p := InStr(nm, "You said: ")
            if p && InStr(SubStr(nm, p + 10, 60), key)
                return true
        }
    }
    return false
}

DoPushToTalk(queued := false) {
    global PTT_REC, PTT_TG, LAST_LIVE, TRACE, TRACE_T0, PTT_PHASE, MISSED_UP
    t0 := A_TickCount
    TRACE := []
    TRACE_T0 := t0
    MISSED_UP := false
    dry := DRY_RUN
    tag := dry ? "(test) " : ""
    Ctx("ptt:pick")
    tg := PickTarget(true)
    if !tg {
        Status("Claude / Antigravity window not found", 2000)
        return
    }
    app := tg.app
    PTT_TG := tg
    CancelPending()
    prevWin := WinExist("A")
    Status(tag "… " app.name)
    Marker("start", tg)
    Ctx("ptt:activate")
    if FOCUS_APP
        EnsureActive(tg.hwnd)

    ; ---------- start ----------
    Ctx("ptt:start")
    how := ""                                            ; for the log: how it was started (all attempts)
    textBefore := ""
    ui := GetComposer(tg)
    if !ui && !Btn(tg, app.rec) {                        ; the app's tree may be asleep: keep waking it while CapsLock is held
        Status(tag "… " app.name " getting ready")
        tw := A_TickCount
        while !ui && KeyHeld() && (A_TickCount - tw < 15000)
            ui := GetComposer(tg, 400)
    }
    tries := 0
    told := false
    startName := ""                                      ; mic button name at start (tells which kind of text box this is)
    Loop {
        tries += 1
        if ui {
            startName := ui.dname
            try textBefore := Content(tg, ui)
            how := StartDictation(tg, ui)
        } else if Btn(tg, app.rec) {
            how := "already"
        }
        if (how != "") || !KeyHeld() || (A_TickCount - t0 > 30000)
            break
        ; didn't start and CapsLock is still held: beep to say so (so the user doesn't keep talking into thin air) and retry
        Ev("did not start #" tries (ui ? (" mic=[" ui.dname "]") : " (mic not found)"))
        if !told {
            told := true
            Status("✗ " app.name ": dictation did not start — keep holding, retrying…")
            Beep("fail")
            Log("PTT[" app.name "]: did not start on the first try" StartWhy(tg, ui, textBefore) Snapshot(tg, ui), true)
        }
        tw := A_TickCount
        while KeyHeld() && (A_TickCount - tw < 3000)
            Sleep(50)
        if !KeyHeld()
            break
        ui := GetComposer(tg, 400)
    }
    msStart := A_TickCount - t0
    if (how = "") {                                      ; never send keys on a guess: something else may be open in the app
        Log("PTT[" app.name "]: " (ui ? "dictation did not start" : "mic button not found") " tries=" tries StartWhy(tg, ui, textBefore) " (+" msStart "ms)" (told ? "" : Snapshot(tg, ui)), true)
        Status(ui ? ("✗ " app.name ": dictation did not start") : ("✗ " app.name ": mic button not found"), 2500)
        if !told
            Beep("fail")
        Marker("")
        RestoreWin(prevWin, tg.hwnd)
        return
    }
    if told || queued
        Beep("ok")                                       ; started late: signal that it is listening now
    Ev("started " how)
    method := how                                        ; how it was started the last time
    if ui && (how != "already") && !dry {                ; grab the mic button as it is after starting (its name has changed)
        ui2 := Reget(tg, ui)
        if ui2
            ui := ui2
    }

    ; ---------- speaking ----------
    PTT_REC := true
    PTT_PHASE := "hold"
    baseLen := StrLen(textBefore)
    Marker("hold", tg, baseLen)
    Ctx("ptt:hold")
    Status(tag "● " app.name ": speak…")
    Mic.Init()
    for i, nm in app.rec                                 ; already running: map the recording name back to the stopped name
        if (nm = startName) && (i <= app.idle.Length)
            startName := app.idle[i]
    surf := app.name "/" ((startName = "") ? "?" : startName)   ; which kind of text box (each one's behaviour is remembered separately)
    cal := CalGet(surf)
    if (dry = 3)
        cal := {n: 3, d: 500, p: 0.0}
    speechLevel := Max(SPEECH_PEAK, cal.p * 0.5)
    tRec := A_TickCount
    nextRep := tRec + 250
    nextCheck := tRec + 600
    lastCheck := tRec
    misses := 0                                          ; how many times in a row the mic showed "stopped"
    blind := 0                                           ; how many times in a row the mic button wasn't visible at all
    blindWarned := false
    drops := 0                                           ; how many times recording stopped on its own
    deaf := 0                                            ; how many times "sound but no words" was seen
    restartFails := 0
    nextRestart := 0
    nextRefresh := 0
    textFails := 0
    live := 0                                            ; new characters seen in the box while speaking (maximum)
    liveText := ""
    lastLen := -1
    tLastText := 0
    shown := 0
    sessLen := RealLen(textBefore)                       ; how much text was in the box when this recording started
    tText := 0                                           ; when new text first appeared in this recording
    tSpeech := 0                                         ; when sound was first detected in this recording
    speechMs := 0
    spTotal := 0
    wPeak := 0.0
    maxPeak := 0.0
    defPeak := -1.0
    lastAct := WinActive(tg.hwnd) ? 1 : 0
    lastFoc := -1
    warned := false
    while KeyHeld() && !PTT_CANCEL && (A_TickCount - tRec < 300000) {
        Sleep(20)
        now := A_TickCount
        pk := (dry = 3) ? 0.9 : Mic.Peak()
        if (pk > wPeak)
            wPeak := pk
        pd := Mic.DefPeak()
        if (pd > defPeak)
            defPeak := pd
        if (KEYS_HELD != "") && (now >= nextRep) {
            KeySend(app.holdRep)
            nextRep := now + 35
        }
        if (now < nextCheck)
            continue
        dt := Min(now - lastCheck, 1000)
        lastCheck := now
        nextCheck := now + 300
        ; --- sound ---
        if (wPeak > maxPeak)
            maxPeak := wPeak
        if (wPeak >= speechLevel) {
            speechMs += dt
            spTotal += dt
            if !tSpeech
                tSpeech := now
        }
        wPeak := 0.0
        ; --- foreground window / cursor changed? ---
        act := WinActive(tg.hwnd) ? 1 : 0
        if (act != lastAct) {
            lastAct := act
            Ev(act ? "app in front" : "another window in front")
        }
        if act && ui {
            foc := -1
            try foc := UIA.HasFocus(ui.edit) ? 1 : 0
            if (foc != -1) {
                if (lastFoc != -1) && (foc != lastFoc)
                    Ev(foc ? "cursor back in text box" : "cursor left text box")
                lastFoc := foc
            }
        }
        ; --- is recording running? ---
        st := MicState(tg, ui)
        if dry && (dry != 2) && (st = "idle")
            st := "rec"
        if (st = "rec") {
            misses := 0
            if blind && blindWarned {
                Ev("mic button visible again")
                Status(tag "● " app.name ": speak…")
            }
            blind := 0
        } else if (st = "idle") {
            misses += 1
            blind := 0
        } else {
            blind += 1
            if (blind = 7) {                             ; mic button not visible for about 2 seconds
                blindWarned := true
                Ev("mic button not visible")
                Status("⚠ " app.name ": mic button not visible — recording may have stopped")
                Beep("warn")
                ActivateA11y(tg.hwnd)
            }
        }
        if (misses >= 2) && (now >= nextRestart) {       ; seen stopped twice in a row: start it again
            misses := 0
            ReleaseHeldKeys()
            curLen := -1
            if ui
                try curLen := StrLen(EditText(ui.edit))
            Ctx("ptt:restart")
            ui2 := GetComposer(tg, 300)
            h2 := ""
            if ui2 && ui2.dEl {
                ui := ui2
                h2 := StartDictation(tg, ui)
            }
            Ctx("ptt:hold")
            if (h2 != "already") {                       ; ("already" = it was running all along, only the button changed)
                drops += 1
                Ev("recording stopped len=" curLen)
                if (h2 != "") {
                    method := h2
                    how .= "+" h2
                    restartFails := 0
                    Ev("restarted " h2)
                    Status(tag "● " app.name ": speak… (recording had stopped, restarted it)")
                    Beep("ok")
                    tText := 0, tSpeech := 0, speechMs := 0, sessLen := 0
                    if !dry {
                        ui2 := Reget(tg, ui)
                        if ui2
                            ui := ui2
                    }
                    try sessLen := RealLen(EditText(ui.edit))
                } else {
                    restartFails += 1
                    nextRestart := A_TickCount + ((restartFails >= 3) ? 600000 : 4000)
                    Ev("restart failed")
                    if (restartFails = 1) {
                        Status("■ " app.name " stopped the recording — release and I'll send what came through")
                        Beep("warn")
                    }
                }
            }
            lastCheck := A_TickCount
            nextCheck := lastCheck + 600
            continue
        }
        ; --- text in the box ---
        cur := ""
        ok := false
        if ui {
            try {
                cur := EditText(ui.edit)
                ok := true
            }
        }
        if ok {
            textFails := 0
            if (cur != "") && (cur !== textBefore)
                liveText := cur
            n := StrLen(cur) - baseLen
            if (n > live)
                live := n
            if (StrLen(cur) != lastLen) {
                lastLen := StrLen(cur)
                tLastText := now
            }
            if (n > 0) && (n != shown) {                 ; once dictated text starts appearing in the box, show its count
                shown := n
                if !blindWarned && !warned
                    Status(tag "● " app.name ": speak… " n)
            }
            if !tText && (RealLen(cur) > sessLen) {
                tText := now
                Ev("text started arriving")
                if tSpeech && (drops = 0) && (deaf = 0) && !dry
                    CalAdd(surf, now - tSpeech, maxPeak)
            }
        } else {
            textFails += 1
            if (textFails >= 2) && (now >= nextRefresh) { ; the text box reference went stale: look it up again
                nextRefresh := now + 1500
                ui2 := GetComposer(tg)
                if ui2 {
                    ui := ui2
                    textFails := 0
                }
            }
        }
        ; --- is the app listening? sound is coming in but not a single word in this recording ---
        ; (only in text boxes where text has been seen arriving while speaking several times before)
        if !tText && tSpeech && (cal.n >= 3) && (deaf < 3) && (st = "rec") {
            if (speechMs >= 5000) && (now - tSpeech >= Max(8000, cal.d * 2 + 2000)) {
                deaf += 1
                Ev("not listening: sound " Round(speechMs / 1000, 1) "s, words 0")
                if DEAF_RESTART && (deaf <= 2) && !dry {
                    Status("⟳ " app.name " was not listening — restarting dictation; repeat your last sentence")
                    Beep("warn")
                    Ctx("ptt:deaf")
                    StopDictation(tg, method = "keys", ui)
                    Sleep(250)
                    ui2 := GetComposer(tg, 400)
                    h2 := (ui2 && ui2.dEl) ? StartDictation(tg, ui2) : ""
                    Ctx("ptt:hold")
                    if (h2 != "") {
                        ui := ui2
                        method := h2
                        how .= "~" h2
                        Ev("restarted " h2)
                        Status("● " app.name ": speak…")
                    } else {
                        Ev("restart failed")
                    }
                } else if !warned {
                    warned := true
                    Status("⚠ " app.name " is not listening (sound is coming in, no words) — release and press again")
                    Beep("warn")
                }
                tText := 0, tSpeech := 0, speechMs := 0, sessLen := 0
                if ui
                    try sessLen := RealLen(EditText(ui.edit))
                lastCheck := A_TickCount
                nextCheck := lastCheck + 600
            }
        }
    }
    PTT_PHASE := "tail"
    held := A_TickCount - tRec
    cancel := PTT_CANCEL || (held < MIN_HOLD_MS)
    Status(tag (cancel ? "cancelled…" : "… sending"))
    Marker(cancel ? "cancel" : "released", tg, baseLen)
    Ctx("ptt:stop")
    stRel := MicState(tg, ui)
    if dry && (dry != 2) && (stRel = "idle")
        stRel := "rec"
    Ev((cancel ? "cancelled" : "released") " mic=" ((stRel = "") ? "?" : stRel) " live=" live ((lastLen >= 0) ? (" text=" lastLen "@-" Round((A_TickCount - tLastText) / 1000, 1) "s") : ""))
    info := "PTT[" app.name "]" (dry ? ("(test" dry " mark=" MarkShown() ")") : "") " how=" how " start=+" msStart "ms held=" held "ms" (drops ? (" drops=" drops) : "") (deaf ? (" deaf=" deaf) : "") (MISSED_UP ? " missedUp=1" : "")
    info .= " live=" live " pk=" (Mic.Count() ? (Round(maxPeak, 2) "/" Round(Max(defPeak, 0), 2)) : "-") " sp=" Round(spTotal / 1000) "s act=" (WinActive(tg.hwnd) ? 1 : 0)

    ; ---------- stop ----------
    tStop := A_TickCount
    if cancel && CancelDictation(tg, ui) {
        PTT_REC := false
        Marker("")
        Log(info " → cancelled (app's cancel)")
        Status(tag "cancelled: nothing sent", 1500)
        RestoreWin(prevWin, tg.hwnd)
        return
    }
    if StopDictation(tg, method = "keys", ui)
        PTT_REC := false
    info .= " stop=+" (A_TickCount - tStop) "ms"
    Ctx("ptt:reget")
    ui := Reget(tg, ui, 1500)
    if !ui {
        Marker("")
        Log(info " → text box not found after stopping; nothing sent", true)
        Log("  trace: " Join(TRACE, " | "), true)
        Status("✗ text box not found: nothing sent", 3000)
        Beep("fail")
        RestoreWin(prevWin, tg.hwnd)
        return
    }
    if cancel {
        Sleep(700)
        if (textBefore = "")
            ClearComposer(tg, ui)
        Marker("")
        Log(info " → cancelled")
        Status(tag "cancelled: nothing sent", 1500)
        RestoreWin(prevWin, tg.hwnd)
        return
    }

    ; ---------- wait until the dictated text is complete ----------
    ; Claude: treat it as complete once the text hasn't changed for SETTLE_MS.
    ; Antigravity: after stopping it spends a while finishing the transcription, with the mic button hidden meanwhile;
    ;   treat it as complete only when the mic is back and the text has settled (so half the text isn't sent).
    ; If nothing arrives: a short grace period after the mic shows "stopped" again. In text boxes that don't show text while speaking
    ;   (Claude's normal chat), a long recording's text arrives late: the grace period scales with the recording length.
    Ctx("ptt:settle")
    if app.finalizes {
        maxWait := Min(45000, 15000 + held // 5)
        emptyGrace := 1500
    } else {
        maxWait := Min(40000, 10000 + held // 10)
        emptyGrace := ((cal.n >= 3) || (live > 0)) ? 2500 : Min(12000, 3000 + held // 4)
    }
    last := ""
    lastChange := A_TickCount
    tIdle := 0
    first := true
    lateCancel := false
    Loop {
        if !first
            Sleep(50)
        first := false
        if PTT_CANCEL {                                  ; Esc pressed before sending
            lateCancel := true
            break
        }
        txt := ""
        ok := false
        try {
            txt := Content(tg, ui)
            ok := true
        } catch {
            ui2 := Reget(tg, ui, 300)
            if ui2
                ui := ui2
        }
        now := A_TickCount
        if ok {
            if (txt !== last) {
                last := txt
                lastChange := now
            }
            idle := false
            try {
                d := FindButton(ui.box, app.idle)
                idle := (d && UIA.Enabled(d.el)) ? true : false
            }
            tIdle := idle ? (tIdle ? tIdle : now) : 0
            stable := now - lastChange
            fresh := (txt != "") && (txt !== textBefore)
            if fresh {
                if app.finalizes {
                    if tIdle && (now - tIdle >= 350) && (stable >= 350)
                        break
                } else if (stable >= SETTLE_MS) {
                    break
                }
            } else if tIdle && (now - tIdle >= emptyGrace) {
                break
            }
        }
        if (now - tStop >= maxWait)
            break
    }
    info .= " ready=+" (A_TickCount - tStop) "ms len=" StrLen(last)
    if (liveText != "")
        LAST_LIVE := liveText
    if lateCancel {
        Marker("")
        Log(info " → Esc: not sent (left in the text box)", true)
        Status("cancelled: not sent — what came through is left in the text box", 3000)
        RestoreWin(prevWin, tg.hwnd)
        return
    }
    if (last = "") || (last == textBefore) {
        Marker("")
        if (live > 0) {                                  ; text was visible while speaking, now it isn't in the box
            wasSent := false
            try wasSent := SentCheck(tg, liveText)
            if wasSent {
                Log(info " → box empty: this message was already sent to the chat (by something else)", true)
                Status("✓ message had already been sent", 2500)
            } else {
                Log(info " → text was visible but is no longer in the box (" ((stRel = "rec") ? "vanished on stop" : "recording had already stopped") ")" Snapshot(tg, ui), true)
                Status("✗ " app.name ": dictated text was lost — press Alt+Q to bring it back", 7000)
                Beep("fail")
            }
        } else {
            why := "nothing new was transcribed"
            msg := "✗ nothing was transcribed"
            if Mic.Count() && (held >= 4000) {
                if (spTotal >= 3000) {
                    why .= " (sound was coming in: the app didn't hear it)"
                    msg := "✗ " app.name " didn't hear you (sound was coming in) — press again and speak"
                } else if (maxPeak < SPEECH_PEAK / 2) {
                    why .= " (no sound from the mic at all)"
                    msg := "✗ no sound from the mic at all — check the mic"
                }
            }
            Log(info " → " why Snapshot(tg, ui), true)
            Status(msg, 4000)
            if (held >= 4000)
                Beep("fail")
        }
        Log("  trace: " Join(TRACE, " | "), true)
        RestoreWin(prevWin, tg.hwnd)
        return
    }

    ; ---------- send ----------
    Ctx("ptt:send")
    sent := SendComposer(tg, ui)
    if sent {
        Status("✓ sent", 1200)
    } else if dry {
        Status("(test) skipped sending", 1500)
    } else if Btn(tg, app.busy) {
        sent := "pending"
        StartPending(tg)
        Status(app.name " is replying: will send as soon as it finishes", 3000)
    } else {
        Status("✗ couldn't send: left in the text box", 4000)
        Beep("fail")
    }
    Marker("")
    Log(info " sent=" (sent ? sent : "no") " total=" (A_TickCount - t0) "ms" (sent ? "" : Snapshot(tg, ui)), !sent)
    if !sent || drops || deaf || told || MISSED_UP || (TRACE.Length > 4)
        Log("  trace: " Join(TRACE, " | "), true)
    Ctx("ptt:restore")
    RestoreWin(prevWin, tg.hwnd)
}

; the watchdog restarted the script: deal with the push-to-talk that was left unfinished
AfterRestart() {
    prev := Ctx("afterRestart")
    try {
        m := RegGet("ptt")
        hang := RegGet("hangStep")
        forced := InStr(hang, "force-restart") ? true : false
        Log((forced ? "on request" : "after a hang") " restarted | reason and last step: " hang " | unfinished push-to-talk: " m, true)
        heldKeys := RegGet("held")
        if (heldKeys != "") {                            ; the dictation shortcut was left held down: release it (so Ctrl doesn't stay stuck)
            KeySend(heldKeys)
            try RegWrite("", "REG_SZ", REGKEY, "held")
        }
        if !forced
            Beep("restart")
        p := StrSplit(m, "|")
        tg := 0
        if !PTT_ACTIVE && (p.Length >= 6) && (p[1] = "1") {
            h := Integer(p[4])
            for app in APPS
                if (app.name = p[3]) && WinExist(h)
                    tg := {app: app, hwnd: h}
        }
        msg := forced ? "⟳ push-to-talk script was restarted" : "⟳ push-to-talk script had hung — it has been restarted"
        if !PTT_ACTIVE
            Marker("")
        if tg {
            if Btn(tg, tg.app.rec) {                     ; recording was left running: stop it (so the mic doesn't stay open)
                StopDictation(tg)
                msg := "⟳ script had hung — restarted and stopped the recording; check the text box"
            }
            if (p[5] = "released") {                     ; CapsLock had already been released, only sending was left: send it
                ui := GetComposer(tg, 2000)
                if ui {
                    Sleep(1200)
                    txt := Content(tg, ui)
                    if (StrLen(txt) > Integer(p[6])) {
                        prevWin := WinExist("A")
                        sent := SendComposer(tg, ui)
                        RestoreWin(prevWin, tg.hwnd)
                        Log("after the hang: leftover message " (sent ? ("sent (" sent ")") : "could not be sent"), true)
                        msg := sent ? "⟳ script had hung — restarted and sent the message" : "⟳ script had hung — the message is in the text box, send it yourself"
                    }
                }
            }
        }
        Status(msg, 5000)
    } finally {
        Ctx(prev)
    }
}

; =====================================================================
; Scrolling the Claude / Antigravity window: wheel messages go straight to the window (without touching cursor/pen)
; =====================================================================
PostWheel(hwnd, sx, sy, notches) {          ; notches > 0 = up, < 0 = down
    wParam := (((notches > 0) ? 120 : -120) & 0xFFFF) << 16
    lParam := ((sy & 0xFFFF) << 16) | (sx & 0xFFFF)
    Loop Abs(notches) {
        PostMessage(0x020A, wParam, lParam, , hwnd)
        Sleep(15)
    }
}

; Claude: centre of the widest space beside the chat area (excluding the sidebar); 0 if none
GapTarget(hwnd, edit, e, wx, ww, midY) {
    static sbCond := 0
    if !sbCond
        sbCond := UIA.CondAnd(UIA.CondInt(30003, 50026), UIA.CondStr(30005, "Sidebar"))
    sbRight := wx
    sb := UIA.FindFirst(UIA.FromHandle(hwnd), sbCond)
    if sb {
        sr := UIA.Rect(sb)
        if (sr.r > sr.l) && (sr.r - sr.l < ww * 0.45)
            sbRight := sr.r
    }
    minGap := Round(300 * A_ScreenDPI / 96)
    prev := e
    p := edit
    Loop 30 {
        p := UIA.Parent(p)
        if !p
            break
        r := UIA.Rect(p)
        w := r.r - r.l
        if (w >= (prev.r - prev.l) + 250) {              ; suddenly wider: this contains something besides the chat
            leftEdge := Max(r.l, sbRight)
            leftGap := prev.l - leftEdge
            rightGap := r.r - prev.r
            if (leftGap >= minGap) || (rightGap >= minGap)
                return {x: (leftGap >= rightGap) ? (leftEdge + leftGap // 2) : (prev.r + rightGap // 2), y: midY}
        }
        if (w > prev.r - prev.l)
            prev := r
        if (UIA.CType(p) = 50030)                        ; reached the Document
            break
    }
    return 0
}

; find the chat and side-pane points automatically (even if the layout changes); cache for 2 seconds
ScrollTargets(tg) {
    static cache := Map()
    hwnd := tg.hwnd
    app := tg.app
    WinGetPos(&wx, &wy, &ww, &wh, hwnd)
    key := wx "|" wy "|" ww "|" wh
    c := cache.Get(hwnd, 0)
    if c && (c.key = key) && (A_TickCount - c.t < ((c.how = "fraction") ? 6000 : 2000))
        return c
    midY := wy + wh // 2
    chat := {x: Round(wx + ww * app.fracChat), y: midY}  ; estimated positions if the text box isn't found
    art := {x: Round(wx + ww * app.fracArt), y: midY}
    how := "fraction"
    try {
        ui := GetComposer(tg)
        e := ui ? UIA.Rect(ui.edit) : 0
        if e && (e.r - e.l > 100) {
            ; chat: the area just above the text box
            chat := {x: (e.l + e.r) // 2, y: Max(e.t - Round(240 * A_ScreenDPI / 192), wy + wh // 4)}
            art := chat
            how := "chat-only"
            p := GapTarget(hwnd, ui.edit, e, wx, ww, midY)
            if p {
                art := p
                how := "gap"
            }
        }
    }
    c := {chat: chat, art: art, how: how, key: key, t: A_TickCount}
    cache[hwnd] := c
    return c
}

ScrollApp(which, dir, *) {
    static lastEv := 0
    prev := Ctx("scroll")
    try {
        tg := PickTarget()
        if tg {
            if PTT_ACTIVE && (A_TickCount - lastEv > 2000) {     ; scrolled while speaking: record it in the trace
                lastEv := A_TickCount
                Ev("scroll (" (WinActive(tg.hwnd) ? "app in front" : "app behind") ")")
            }
            t := ScrollTargets(tg)
            pt := (which = "chat") ? t.chat : t.art
            PostWheel(tg.hwnd, pt.x, pt.y, (dir = "Up") ? APP_NOTCHES : -APP_NOTCHES)
        }
    } finally {
        Ctx(prev)
    }
}

; =====================================================================
; OneNote scroll
; =====================================================================
GroupAdd("OneNoteGrp", "ahk_exe ONENOTE.EXE")
GroupAdd("OneNoteGrp", "OneNote ahk_exe ApplicationFrameHost.exe")
ONENOTE_WIN := "ahk_group OneNoteGrp"
; window groups for the hotkeys (by program name; the keyboard hook checks these itself)
for crit_ in ["ahk_exe claude.exe", "ahk_exe Antigravity.exe ahk_class Chrome_WidgetWin_1"] {
    GroupAdd("PttApps", crit_)                   ; Claude, Antigravity
    GroupAdd("PttScroll", crit_)                 ; Claude, Antigravity, OneNote
}
GroupAdd("PttScroll", "ahk_exe ONENOTE.EXE")
GroupAdd("PttScroll", "OneNote ahk_exe ApplicationFrameHost.exe")

; when a pen/mouse stroke ends near the bottom, move the page up
penWasDown := false
SetTimer(CheckPen, 30)
CheckPen() {
    global penWasDown
    down := (DllCall("GetAsyncKeyState", "int", 0x01, "short") & 0x8000) ? true : false
    if (down = penWasDown)
        return
    penWasDown := down
    if down || !AUTO_SCROLL || !WinActive(ONENOTE_WIN)
        return
    CoordMode("Mouse", "Window")
    MouseGetPos(, &y)
    WinGetPos(, , , &h, "A")
    if (y > h * BOTTOM_ZONE) && (y < h - 40)
        Send("{WheelDown " SCROLL_NOTCHES "}")
}

; (conditions are window groups: see the note above "*Esc" for why)
HotIfWinActive("ahk_group OneNoteGrp")
Hotkey("!s", (*) => Send("{WheelDown " SCROLL_NOTCHES "}"))     ; Alt+S = down
Hotkey("!w", (*) => Send("{WheelUp " SCROLL_NOTCHES "}"))       ; Alt+W = up
Hotkey("!a", ToggleAutoScroll)                                  ; Alt+A = toggle auto-scroll
HotIfWinActive("ahk_group PttScroll")
Hotkey("!e", ScrollApp.Bind("art", "Up"))       ; Alt+E = side pane up
Hotkey("!d", ScrollApp.Bind("art", "Down"))     ; Alt+D = side pane down
Hotkey("!r", ScrollApp.Bind("chat", "Up"))      ; Alt+R = chat up
Hotkey("!f", ScrollApp.Bind("chat", "Down"))    ; Alt+F = chat down
HotIfWinActive("ahk_group PttApps")
Hotkey("!q", RestoreLast)                       ; Alt+Q = put the last dictated text back into the text box
HotIf()

ToggleAutoScroll(*) {
    global AUTO_SCROLL := !AUTO_SCROLL
    Status("Auto-scroll: " (AUTO_SCROLL ? "on" : "off"), 1200)
}

; if the app removed the dictated text, type the same text (as seen in the box while speaking) back in; does not send
RestoreLast(*) {
    prev := Ctx("restoreLast")
    try {
        if (LAST_LIVE = "") {
            Status("nothing to restore", 1500)
            return
        }
        tg := PickTarget(true)
        ui := tg ? GetComposer(tg, 400) : 0
        if !ui || !FocusEdit(tg, ui) {
            Status("✗ click in the text box first, then Alt+Q", 2500)
            return
        }
        KeyWait("Alt", "T1")                             ; wait for Alt to be released, or the letters would become shortcuts
        SendInput("{Text}" RegExReplace(LAST_LIVE, "\R+", " "))
        Status("✓ text restored — check it, then send", 2500)
    } finally {
        Ctx(prev)
    }
}

; =====================================================================
; Quick test channel: put one word in a file named cmd.txt in this folder →
;   state (status to the log) | selftest (do hotkeys work?) | dry:1,4000 (4s push-to-talk without pressing/sending anything) |
;   hang:30000 (watchdog test) | front:Claude | scroll:chat,Up | warn | cleanup | reload
; =====================================================================
SetTimer(CheckCmdFile, 1000)
CheckCmdFile() {
    global SIM_UNTIL
    static stuck := ""
    f := A_ScriptDir "\cmd.txt"
    if PTT_ACTIVE || !FileExist(f)
        return
    prev := Ctx("cmd")
    try {
        sig := FileGetTime(f, "M") "|" FileGetSize(f)
        if (sig = stuck)
            return
        cmd := Trim(FileRead(f, "UTF-8"), " `t`r`n")
        try {
            FileDelete(f)
        } catch {
            stuck := sig
        }
        if (cmd = "state") {
            LogState()
        } else if (SubStr(cmd, 1, 7) = "scroll:") {
            a := StrSplit(SubStr(cmd, 8), ",")
            ScrollApp((a[1] = "chat") ? "chat" : "art", a[2])
            Sleep(600)
            LogState()
        } else if (cmd = "cleanup") {
            for name in ["claude-scroll-points.ini", "load-error.txt", "debug.old.log", "diag.txt", "uia-dump.txt", "probe.tmp", "validate-result.txt", "warnings.txt", "watchdog-error.txt", "force-restart.txt", "validate.txt", "hook-report.txt"]
                try FileDelete(A_ScriptDir "\" name)
        } else if (cmd = "reload") {
            Reload()
        } else if (SubStr(cmd, 1, 6) = "front:") {       ; front:<app> = bring that app's window forward for a moment and back (so the next CapsLock goes there)
            for app in APPS {
                if (app.name = SubStr(cmd, 7)) && (h := AppWin(app)) {
                    prevWin := WinExist("A")
                    EnsureActive(h)
                    Sleep(200)
                    RestoreWin(prevWin, h)
                }
            }
        } else if (SubStr(cmd, 1, 5) = "hang:") {        ; test: really hang the script for N ms (watchdog test)
            Log("test: " SubStr(cmd, 6) "ms hang starting", true)
            BC("cmd|test-hang")
            DllCall("Sleep", "uint", Integer(SubStr(cmd, 6)))
            Log("test: hang over (watchdog didn't intervene)", true)
        } else if (SubStr(cmd, 1, 4) = "dry:") {         ; test: dry:<0-3>[,<ms>] = the whole push-to-talk flow without pressing/sending anything
            a := StrSplit(SubStr(cmd, 5), ",")
            SetDry(Integer(a[1]))
            if DRY_RUN && (a.Length >= 2) {
                SIM_UNTIL := A_TickCount + Integer(a[2])
                try {
                    PushToTalk()
                } finally {
                    SIM_UNTIL := 0
                    SetDry(0)
                }
            }
        } else if (SubStr(cmd, 1, 8) = "selftest") {     ; test: do hotkeys really work? selftest:caps / selftest:mark
            SelfTest((StrLen(cmd) > 9) ? SubStr(cmd, 10) : "caps")
        } else if (cmd = "warn") {                       ; test: load-time warnings to warnings.txt
            RunWait(A_ComSpec ' /c ""' A_AhkPath '" /ErrorStdOut=UTF-8 /validate "' A_ScriptFullPath '" > "' A_ScriptDir '\warnings.txt" 2>&1"', , "Hide")
            Log("warn: wrote warnings.txt", true)
        }
    } catch as e {
        Log("cmd error: " e.Message, true)
    } finally {
        Ctx(prev)
    }
}

; Test: do hotkeys really work? The script triggers its own CapsLock and Esc hotkeys with keys it sends itself.
; (In "dry" mode: nothing is pressed/sent in the app, the microphone is not turned on.)
; The time taken to send each key is logged too: it grows a lot when the keyboard hook stalls.
SelfTest(what := "caps") {
    global PTT_CANCEL
    res := "selftest(" what "):"
    HookReport("before")
    SendLevel(1)                                         ; so keys we send can trigger our own hotkeys
    try {
        if InStr(what, "caps") {                         ; CapsLock: if the hotkey runs, the (dry) push-to-talk returns immediately as "cancelled"
            SetDry(1)
            t := A_TickCount
            SendEvent("{CapsLock down}")
            d1 := A_TickCount - t
            Sleep(150)
            t2 := A_TickCount
            SendEvent("{CapsLock up}")
            d2 := A_TickCount - t2
            Sleep(400)
            res .= " caps=" ((CAPS_HK_TICK >= t) ? 1 : 0) " (" d1 "ms/" d2 "ms)"
            SetDry(0)
        }
        if InStr(what, "esc") {
            PTT_CANCEL := false                          ; Esc without the marker window: hotkey must not run (Esc goes to the foreground window)
            t := A_TickCount
            SendEvent("{Esc}")
            d1 := A_TickCount - t
            Sleep(250)
            res .= " esc(no marker)=" (PTT_CANCEL ? 1 : 0) " (" d1 "ms)"
        }
        if InStr(what, "mark") {
            PttMark(true)                                ; with the marker: must run (and Esc goes to no window)
            Sleep(150)
            PTT_CANCEL := false
            t := A_TickCount
            SendEvent("{Esc}")
            d1 := A_TickCount - t
            Sleep(250)
            res .= " esc(with marker)=" (PTT_CANCEL ? 1 : 0) " (" d1 "ms) mark=" MarkShown()
            PttMark(false)
            PTT_CANCEL := false
        }
    } finally {
        SetDry(0)
        SendLevel(0)
        SetCapsLockState("AlwaysOff")
    }
    Log(res " mark=" MarkShown(), true)
    HookReport("after")
}

; Test: hotkeys and keyboard hook state from AutoHotkey's own lists, into hook-report.txt.
; (Privacy: from the key history only the header and CapsLock/Escape lines are kept, no other keys pressed)
HookReport(label := "") {
    out := "`n===== " label " " FormatTime(, "HH:mm:ss") " =====`n"
    prevWin := WinExist("A")
    try {
        ListHotkeys()
        Sleep(150)
        out .= ControlGetText("Edit1", "ahk_id " A_ScriptHwnd) "`n----`n"
        KeyHistory()
        Sleep(150)
        kh := ControlGetText("Edit1", "ahk_id " A_ScriptHwnd)
        for line in StrSplit(kh, "`n", "`r") {
            if (A_Index <= 14) || InStr(line, "CapsLock") || InStr(line, "Escape") {
                out .= line "`n"
            } else {                                     ; other keys: for counting only, with name and window hidden
                c := StrSplit(line, "`t")
                if (c.Length >= 5)
                    out .= c[1] " (hidden)`t" c[3] "`t" c[4] "`t" c[5] "`n"
            }
        }
    } catch as e {
        out .= "error: " e.Message
    }
    try WinHide("ahk_id " A_ScriptHwnd)
    try {
        if prevWin && WinExist(prevWin)
            WinActivate(prevWin)
    }
    try FileAppend(out, A_ScriptDir "\hook-report.txt", "UTF-8")
}

; turn test mode on/off (switches itself off after 2 minutes)
SetDry(n) {
    global DRY_RUN := n, DRY_UNTIL := A_TickCount + 120000
    Log("dry=" n, true)
}

LogState() {
    for app in APPS {
        hwnd := AppWin(app)
        if !hwnd {
            Log("state[" app.name "]: no window", true)
            continue
        }
        tg := {app: app, hwnd: hwnd}
        t := A_TickCount
        ui := GetComposer(tg, 1500)
        if !ui {
            s := "state[" app.name "]: composer not found"
            try {                                        ; to understand what is open
                root := UIA.FromHandle(hwnd)
                d := FindButton(root, app.any)
                s .= " | mic=[" (d ? d.name : "") "] buttons=" (UIA.FindFirst(root, UIA.CondInt(30003, 50000)) ? 1 : 0) " uiaTimeout=" UIA.timeout " (" (A_TickCount - t) "ms) minimized=" WinGetMinMax(hwnd)
                WinGetPos(&wx, &wy, &ww, &wh, hwnd)
                top := DllCall("GetAncestor", "ptr", DllCall("WindowFromPoint", "int64", ((wy + wh // 2) << 32) | ((wx + ww // 2) & 0xFFFFFFFF), "ptr"), "uint", 2, "ptr")
                s .= " rect=" wx "," wy " " ww "x" wh " active=[" WinGetProcessName("A") "] onTopAtCenter=[" WinGetProcessName(top) "]"
            }
            Log(s, true)
            continue
        }
        s := "state[" app.name "]: mic=[" ui.dname "] (" (A_TickCount - t) "ms)"
        try s .= " micOn=" (ui.dEl ? UIA.Enabled(ui.dEl) : "-")
        try s .= " textLen=" StrLen(EditText(ui.edit)) " content=" StrLen(Content(tg, ui)) " editFoc=" UIA.HasFocus(ui.edit) " editType=" UIA.CType(ui.edit) " editName=[" UIA.GetName(ui.edit) "]"
        try {
            d := FindButton(ui.box, app.send)
            s .= " send=" (d ? "[" d.name "]" (UIA.Enabled(d.el) ? "" : "(off)") : "none")
        }
        try {
            st := ScrollTargets(tg)
            s .= " scroll=" st.how " chat=" st.chat.x "," st.chat.y " art=" st.art.x "," st.art.y
        }
        try {
            c := CalGet(app.name "/" ui.dname)
            s .= " cal=" c.n "/" c.d "ms/" Round(c.p, 2)
        }
        try {
            WinGetPos(&wx, &wy, &ww, &wh, hwnd)
            s .= " win=" wx "," wy " " ww "x" wh " max=" WinGetMinMax(hwnd)
            e := UIA.Rect(ui.edit)
            s .= " edit=" e.l "," e.t "-" e.r "," e.b
        }
        Log(s " active=" (WinActive(hwnd) ? 1 : 0), true)
    }
    mons := ""
    Loop MonitorGetCount() {
        MonitorGet(A_Index, &ml, &mt, &mr, &mb)
        mons .= " #" A_Index "=" ml "," mt "-" mr "," mb
    }
    try {
        WinGetPos(&ox, &oy, &ow, &oh, "ahk_group OneNoteGrp")
        mons .= " | OneNote=" ox "," oy " " ow "x" oh
    }
    Log("state: monitors(primary #" MonitorGetPrimary() "):" mons, true)
    tg := PickTarget(true)
    Mic.Init()
    Log("state: CapsLock goes here now → " (tg ? tg.app.name : "nowhere") " | mics=" Mic.Count() " peak=" Round(Mic.Peak(), 3) " def=" Round(Mic.DefPeak(), 3)
        . " | watchdog=" (WdAlive() ? 1 : 0) " raw=" (RAW.ok ? 1 : 0) "/" RAW.n "/caps" RAW.caps " hookFixes=" HOOK_FIXES " hookRefresh=" HOOK_REFRESHES " dry=" DRY_RUN " mark=" MarkShown() " | " VERSION, true)
}
