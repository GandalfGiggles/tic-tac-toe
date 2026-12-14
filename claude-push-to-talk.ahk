#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut
#Warn LocalSameAsGlobal, Off

; =====================================================================
; Push-to-talk + scroll shortcuts (Claude और Antigravity)
;   CapsLock दबाकर रखो = बोलो, छोड़ो = भेजो   | बोलते समय Esc = रद्द
;   किस app में: Claude / Antigravity में से जिसकी window ऊपर है (जो सबसे हाल में इस्तेमाल हुई)
;   Shift+CapsLock = असली Caps Lock चालू/बंद
;   Alt+R / Alt+F = chat ऊपर / नीचे      | Alt+E / Alt+D = बगल वाला हिस्सा (artifact, file) ऊपर / नीचे
;   Alt+Q = पिछली बार बोला हुआ text वापस text box में (अगर app ने उसे हटा दिया हो)
;   आवाज़ें: तीन नीची beep = शुरू नहीं हुई / नहीं गया | दो beep = अभी सुन नहीं रहा | एक ऊँची beep = अब सुन रहा है
;   OneNote: नीचे लिखते ही auto-scroll (Alt+A से चालू/बंद) | Alt+W / Alt+S = ऊपर / नीचे
;   साथ में ptt-watchdog.ahk चलती है: यह script कभी अटक जाए तो वह इसे बंद करके दोबारा चालू कर देती है
; =====================================================================
VERSION := "v9.1"

; ============ सेटिंग्स ============
FOCUS_APP      := true      ; बोलते समय app की window आगे लाओ
RETURN_TO_PREV := true      ; भेजने के बाद वापस पिछली window (OneNote) पर
MIN_HOLD_MS    := 300       ; इससे छोटा दबाव = गलती से दबा; कुछ नहीं भेजेगा
SETTLE_MS      := 900       ; बोला हुआ text इतनी देर न बदले तो पूरा मानकर भेजो
APP_NOTCHES    := 2         ; Claude / Antigravity: एक बार में कितना scroll
SCROLL_NOTCHES := 4         ; OneNote: एक बार में कितना scroll
AUTO_SCROLL    := true      ; OneNote auto-scroll
BOTTOM_ZONE    := 0.80      ; window के नीचे के 20% हिस्से में stroke खत्म हो तो scroll
LOG_ON         := true      ; debug.log में हर push-to-talk की एक line
ALERT_BEEP     := true      ; गड़बड़ होने पर छोटी beep (सब ठीक हो तो कोई आवाज़ नहीं)
DEAF_RESTART   := false     ; app सुन न रहा हो (आवाज़ आ रही है, शब्द नहीं) तो dictation अपने आप दोबारा चालू करो (false = सिर्फ beep)
SPEECH_PEAK    := 0.05      ; mic का स्तर (0..1) इससे ऊपर हो तो "आवाज़ आ रही है" मानो

; ============ Apps ============
; हर app के लिए: window, buttons के नाम (UI अंग्रेज़ी में), text box का प्रकार, और उसका अपना dictation shortcut
;   idle/rec = mic button का नाम रुके हुए / record करते समय;  keys = shortcut (button न दबे तभी काम आता है)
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
; Antigravity: mic = "Record voice memo" → "Stop recording"; Ctrl+M उसका shortcut है।
; (यहाँ Ctrl+D कभी नहीं भेजना: वह agent का चलता काम रोक देता है। "Start Voice mode" भी कभी नहीं दबाना।)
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
REGKEY  := "HKCU\Software\ClaudePTT"   ; watchdog के साथ साझा जानकारी (आख़िरी कदम, heartbeat, अधूरा push-to-talk)
CUR_CTX := "idle"           ; अभी script कौन-सा काम कर रही है
LAST_LIVE := ""             ; पिछली dictation में box में दिखा आख़िरी text (Alt+Q से वापस)
HB_LAST := 0                ; पिछला heartbeat कब लिखा
TRACE := []                 ; चालू push-to-talk की घटनाएँ (log की "trace" line)
TRACE_T0 := 0
RAW := {ok: false, down: false, press: 0, up: 0, n: 0, caps: 0}   ; keyboard की सीधी (raw) खबर: hook से अलग, दूसरा स्रोत
CAPS_HK_TICK := 0           ; CapsLock hotkey पिछली बार कब चली
HOOK_FIXES := 0             ; कितनी बार keyboard hook बंद मिला और दोबारा लगाया
HOOK_REFRESHES := 0         ; कितनी बार hook एहतियातन ताज़ा किया
PTT_QUEUED := false         ; पिछला message जाते-जाते CapsLock दोबारा दब गया: खत्म होते ही सुनना शुरू करो
PTT_PHASE  := ""            ; "start" / "hold" / "tail" / "wait"
PTT_T0     := 0             ; चालू push-to-talk कब शुरू हुआ
MISSED_UP  := false
DRY_RUN    := 0             ; सिर्फ जाँच के लिए (cmd.txt से): app में कुछ दबाए/भेजे बिना पूरा रास्ता चलाओ
DRY_UNTIL  := 0
SIM_UNTIL  := 0             ; जाँच: इस समय तक CapsLock "दबा" मानो
PTT_ACTIVE := false         ; push-to-talk चल रहा है
PTT_CANCEL := false         ; बोलते समय Esc दबा
PTT_REC    := false         ; dictation हमने शुरू की और बंद होना पक्का नहीं हुआ
PTT_TG     := 0             ; जिस app window में पिछला push-to-talk गया: {app, hwnd}
KEYS_HELD  := ""            ; dictation shortcut दबाकर रखा हो तो उसे छोड़ने वाली keys
PENDING    := 0
SetWinDelay(-1)             ; window आगे लाने के बाद AutoHotkey की 100ms की default देरी नहीं चाहिए

; =====================================================================
; बुनियादी चीज़ें: log, error, सूचना, startup, अपने आप reload
; =====================================================================
try {
    if FileGetSize(LOGFILE) > 200000
        FileMove(LOGFILE, A_ScriptDir "\debug.old.log", 1)
}

Log(msg, force := false) {
    if LOG_ON || force
        try FileAppend(FormatTime(, "MM-dd HH:mm:ss") "." A_MSec " | " msg "`n", LOGFILE, "UTF-8")
}

; कोई भी अनदेखी error dialog नहीं दिखाती, log में जाती है
OnError(LogError)
LogError(e, mode) {
    try {
        Log("ERROR (" mode "): " e.Message " | what=" e.What " | extra=" e.Extra " | line=" e.Line, true)
    } catch {
        Log("ERROR (" mode ")", true)
    }
    return 1
}

; screen के ऊपर बीच में छोटी सूचना (cursor के पास नहीं, ताकि लिखने में आड़े न आए); खाली msg = हटाओ
Status(msg := "", ms := 0) {
    static gen := 0
    gen += 1
    CoordMode("ToolTip", "Screen")
    ToolTip(msg, A_ScreenWidth // 2 - 120, 30, 2)
    if ms {                                 ; ms बाद हटाओ, पर तभी जब बीच में कोई नई सूचना न आई हो
        g := gen
        SetTimer(() => ((g = gen) ? ToolTip(, , , 2) : 0), -ms)
    }
}

; watchdog के लिए: बताते रहो कि script चल रही है (हर सेकंड, और हर UI Automation call से पहले)
Heartbeat() {
    global HB_LAST := A_TickCount
    try RegWrite(String(HB_LAST), "REG_SZ", REGKEY, "hb")
}
; breadcrumb: script का आख़िरी कदम registry में; script अटक जाए तो watchdog इसे log में लिख देता है
BC(s) {
    static last := ""
    if (A_TickCount - HB_LAST >= 500)
        Heartbeat()
    if (s == last)
        return
    last := s
    try RegWrite(FormatTime(, "HH:mm:ss") "." A_MSec " " s, "REG_SZ", REGKEY, "step")
}
; अभी कौन-सा काम चल रहा है; पिछला लौटाता है ताकि काम खत्म होने पर वापस रखा जा सके ("" = खाली/idle)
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
; अधूरे push-to-talk का निशान (phase "" = कोई नहीं): script बीच में अटके तो दोबारा चालू होकर इसी से काम पूरा करती है
Marker(phase, tg := 0, baseLen := 0) {
    v := (phase = "") ? "0" : ("1|" A_TickCount "|" (tg ? tg.app.name : "") "|" (tg ? tg.hwnd : 0) "|" phase "|" baseLen)
    try RegWrite(v, "REG_SZ", REGKEY, "ptt")
}
; गड़बड़ की सूचना headphone में: "warn" = दो beep, "fail" = तीन नीची beep, बाकी = एक ऊँची beep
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
; चालू push-to-talk की घटना दर्ज करो (गड़बड़ होने पर log की "trace" line में दिखती है)
Ev(what) {
    if PTT_ACTIVE && (TRACE.Length < 80)
        TRACE.Push("+" Round((A_TickCount - TRACE_T0) / 1000, 1) " " what)
}
; app को keys "Event" तरीके से भेजो। (SendInput के दौरान AutoHotkey अपना keyboard hook कुछ पल के लिए हटा देता है;
; उसी पल CapsLock छूटे तो script को पता नहीं चलता और dictation चलती रह जाती है।)
KeySend(keys) {
    SendEvent(keys)
}
; CapsLock अभी दबा है? hook के हिसाब से; पर raw input ने इसी push-to-talk के दौरान key का छूटना देखा हो
; (और hook से वह छूट गया हो) तो छूटा मानो
KeyHeld() {
    global MISSED_UP
    if SIM_UNTIL
        return A_TickCount < SIM_UNTIL
    if !GetKeyState("CapsLock", "P")
        return false
    if RAW.ok && !RAW.down && (RAW.up > PTT_T0) && (A_TickCount - RAW.up > 250) {
        if !MISSED_UP {
            MISSED_UP := true
            Log("CapsLock का छूटना keyboard hook से छूट गया (raw input से पकड़ा)", true)
        }
        return false
    }
    return true
}
; text में असली अक्षर कितने हैं (खाली जगह और "…" जैसे बिंदु छोड़कर)
RealLen(str) => StrLen(RegExReplace(str, "[\s\.…]+"))

Log("script शुरू हुई (" VERSION ")")
BC("idle")
try RegWrite(String(DllCall("GetCurrentProcessId", "uint")), "REG_SZ", REGKEY, "pid")
SetTimer(Heartbeat, 1000)
Heartbeat()

; निगरानी वाली script (ptt-watchdog.ahk): यह script अटके तो वही इसे बंद करके दोबारा चलाती है।
; पहले जाँच लो कि वह load होगी; हर मिनट देखो कि वह चल रही है।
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
    if (sig = badSig) || ((sig = runSig) && WdAlive())       ; यही file चल रही है (या load नहीं होती): कुछ नहीं करना
        return
    errFile := A_ScriptDir "\watchdog-error.txt"
    rc := -999
    try rc := RunWait(A_ComSpec ' /c ""' A_AhkPath '" /ErrorStdOut=UTF-8 /validate "' wd '" > "' errFile '" 2>&1"', , "Hide")
    if (rc != 0) && (rc != -999) {
        badSig := sig
        Log("watchdog load नहीं हो सकती (rc=" rc "): watchdog-error.txt देखो", true)
        return
    }
    try FileDelete(errFile)
    try {
        Run('"' A_AhkPath '" "' wd '"')                       ; (पहले से चल रही हो तो नई उसकी जगह ले लेती है)
        runSig := sig
    }
}
SetTimer(() => StartWatchdog(), -400)
SetTimer(StartWatchdog, 60000)

; keyboard की सीधी (raw) खबर: Windows से हर key के दबने/छूटने की सूचना, keyboard hook से अलग रास्ते से।
; काम: (1) hook से CapsLock का छूटना छूट जाए तो भी पता चले, (2) CapsLock दबे पर hotkey न चले (hook बंद) तो hook दोबारा लगाना,
; (3) पिछला message जाते समय CapsLock दोबारा दबे तो उसे याद रखना। यह न चले तो बाकी सब पहले जैसा चलता है।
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
        if !NumGet(buf, 8, "ptr")                                                ; किसी program की भेजी हुई key (असली keyboard नहीं): छोड़ो
            return
        RAW.n += 1
        if (NumGet(buf, 30, "ushort") != 0x14)                                   ; CapsLock के अलावा कुछ नहीं देखना
            return
        t := A_EventInfo ? A_EventInfo : A_TickCount                             ; घटना का समय
        if (NumGet(buf, 26, "ushort") & 1) {                                     ; छूटा
            RAW.down := false
            RAW.up := t
        } else if !RAW.down {                                                    ; नया दबाव (auto-repeat नहीं)
            RAW.down := true
            RAW.press := t
            RAW.caps += 1
            SetTimer(RawPressCheck, -300)
        }
    }
}
; CapsLock दबे 0.3s हो गए: hotkey चली?
RawPressCheck() {
    global PTT_QUEUED, HOOK_FIXES
    if A_IsSuspended || (CAPS_HK_TICK >= RAW.press - 150)
        return
    if PTT_ACTIVE {
        if (PTT_PHASE = "tail") && RAW.down && !PTT_QUEUED {      ; पिछला message अभी जा रहा है
            PTT_QUEUED := true
            Status("⏳ पिछला message जा रहा है — दबाए रखो, उसके बाद सुनूँगा")
            Beep("warn")
        }
        return
    }
    HOOK_FIXES += 1
    Log("CapsLock दबा पर hotkey नहीं चली (keyboard hook बंद मिला): hook दोबारा लगाया", true)
    try InstallKeybdHook(true, true)
    SetCapsLockState("AlwaysOff")
}
InitRawInput()

; watchdog ने दोबारा चालू किया है? तो जो push-to-talk बीच में रह गया था उसे सँभालो
RESTARTED := false
for arg_ in A_Args
    if (arg_ = "/restarted")
        RESTARTED := true
if RESTARTED
    SetTimer(AfterRestart, -1500)
else
    Marker("")

; Windows keyboard hook को चुपचाप हटा सकता है (तब CapsLock दबाने पर कुछ नहीं होता): खाली समय में उसे ताज़ा करते रहो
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

; पहली बार चलने पर खुद को Windows Startup में डाल दो
try {
    if !FileExist(A_Startup "\claude-push-to-talk.lnk")
        FileCreateShortcut(A_ScriptFullPath, A_Startup "\claude-push-to-talk.lnk", A_ScriptDir)
}

; script file बदले तो पहले जाँचो कि load होगी, फिर reload (गलत file पुराने version को नहीं गिराती)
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
    if (sig != pending) {          ; file अभी लिखी जा रही हो सकती है: अगली बार तक रुको
        pending := sig
        return
    }
    errFile := A_ScriptDir "\load-error.txt"
    rc := -999
    try rc := RunWait(A_ComSpec ' /c ""' A_AhkPath '" /ErrorStdOut=UTF-8 /validate "' A_ScriptFullPath '" > "' errFile '" 2>&1"', , "Hide")
    if PTT_ACTIVE                  ; जाँच के बीच push-to-talk शुरू हो गया: अभी reload नहीं
        return
    if (rc = 0 || rc = -999) {
        try FileDelete(errFile)
        Log("नया version मिला, reload")
        Reload()
        Sleep(3000)
        return
    }
    failed := sig
    pending := ""
    Log("नया version load नहीं हो सकता (rc=" rc "): load-error.txt देखो; पुराना चलता रहेगा", true)
}

; =====================================================================
; UI Automation: app की window के buttons और text box तक सीधी पहुँच
; (Windows का अपना COM interface; कोई बाहरी library नहीं)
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
            throw Error("64-bit AutoHotkey चाहिए")
        try {                                            ; नया UIA: हर call की समय-सीमा, ताकि app व्यस्त हो तो script न अटके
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
    ; COM call जिसका आख़िरी (out) parameter एक interface है: उसे लपेटकर लौटाओ (न मिले तो 0)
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

    ; शर्त: संख्या वाला गुण (जैसे control का प्रकार) = val
    static CondInt(propId, val) {
        this.Init()
        v := Buffer(24, 0)
        NumPut("ushort", 3, v, 0)                        ; VT_I4
        NumPut("int", val, v, 8)
        return this.Get(23, this.obj, "int", propId, "ptr", v)
    }
    ; शर्त: text वाला गुण (जैसे नाम) = str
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

    ; ----- element के गुण -----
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

    ; ----- patterns (button दबाना, text पढ़ना) -----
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
    ; button "दबाओ": Chromium हर button पर इनमें से एक ही pattern देता है, इसलिए जो मिले वही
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
; Microphone का स्तर (सिर्फ कितनी ज़ोर की आवाज़ है; आवाज़ खुद न पढ़ी जाती है, न रखी जाती है)
; इससे पता चलता है कि बोला जा रहा है पर app शब्द नहीं दिखा रहा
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
            try {                                                         ; Windows का default microphone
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
    ; सभी microphones में सबसे ऊँचा स्तर (0..1); meter न हो तो -1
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
    ; सिर्फ default microphone का स्तर; न हो तो -1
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
; app की window चुनना, और उसमें composer (text box + buttons) ढूँढना
; हर जगह tg = {app: ऊपर की सूची वाला app, hwnd: उसकी window}
; =====================================================================
InList(arr, v) {
    for x in arr
        if (x = v)
            return true
    return false
}

; fn() कुछ लौटाए तब तक रुको (ज़्यादा से ज़्यादा timeout ms)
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

; app की main window (सबसे ऊपर वाली), न हो तो 0
AppWin(app) {
    try {
        for h in WinGetList(app.win)
            if (WinGetTitle(h) != "")
                return h
    }
    return 0
}

; push-to-talk / scroll किस app में जाए: जिसकी window सबसे ऊपर है (minimize की हुई सबसे बाद में)
PickTarget(fresh := false) {
    static last := 0, lastT := 0
    if !fresh && last && (A_TickCount - lastT < 300) && WinExist(last.hwnd)
        return last
    order := Map()
    try {
        for i, h in WinGetList()                         ; सारी windows, ऊपर से नीचे के क्रम में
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

; Chromium/Electron की accessibility tree जगाओ
ActivateA11y(hwnd) {
    try PostMessage(0x3D, 0, 1, , hwnd)
    try {
        for c in WinGetControlsHwnd(hwnd)
            try PostMessage(0x3D, 0, 1, , c)
    }
}

; शर्त: Button जिसका नाम इनमें से कोई हो (एक बार बनकर याद रहती है)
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
; दिए गए नामों में से किसी भी नाम का पहला Button: {el, name} या 0
FindButton(root, names) {
    if !names.Length
        return 0
    el := UIA.FindFirst(root, ButtonCond(names))
    return el ? {el: el, name: UIA.GetName(el)} : 0
}
; वही, पूरी window में; app व्यस्त हो या जवाब न दे तो 0 (error नहीं)
Btn(tg, names) {
    try {
        return FindButton(UIA.FromHandle(tg.hwnd), names)
    } catch {
        return 0
    }
}

; शर्त: app का text box (control के प्रकार से)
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

; Claude: mic button से ऊपर चढ़कर वह डिब्बा जिसमें text box भी है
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

; Antigravity: text box से ऊपर चढ़कर वह डिब्बा जिसका id app.boxId है (mic छुपा हो तब भी मिलता है)।
; (उस डिब्बे को सीधे id से खोजने पर FindAll कुछ नहीं लौटाता, इसलिए text box से ऊपर चढ़ते हैं)
; कई chat खुले हों तो: जो record कर रहा है > जिसके text box में cursor है > पहला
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
                continue                                 ; कोई और text box (search, comment…)
            r := UIA.Rect(box)
            if (r.r - r.l < 100) || (r.b - r.t < 20)
                continue                                 ; छुपा हुआ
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

; {dEl, dname, box, edit} या 0 (dEl = mic button, न दिखे तो 0); wait > 0 हो तो tree जगाकर दोबारा कोशिश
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

; वही composer दोबारा: Antigravity में पहले उसी डिब्बे के अंदर (ताकि बीच में दूसरा chat न पकड़ ले)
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

; text box में लिखा हुआ (element पुराना पड़ गया हो तो error फेंकता है)
EditText(edit) => Trim(UIA.Value(edit), " `t`r`n")

EnabledSend(app, box) {
    d := FindButton(box, app.send)
    return (d && UIA.Enabled(d.el)) ? d.el : 0
}

; composer में क्या है। Antigravity में text न पढ़ा जाए पर app खुद Send चालू दिखाए, तो "?" (यानी खाली नहीं)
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

; app आगे लाओ और cursor उसके text box में रखो; पक्का हो जाए तभी true (तभी उस app को keys भेजना सुरक्षित है)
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

; button दबाना: पहले app की window आगे लाओ। (पीछे पड़ी window का button दबाने पर UI Automation का call
; तब तक नहीं लौटा जब तक आगे वाली window नहीं बदली: script 37 मिनट अटकी रही थी।) आगे न आ पाए तो दबाओ ही मत।
PressOn(tg, el) {
    if !EnsureActive(tg.hwnd)
        return ""
    return UIA.Press(el)
}

; mic button की अभी की हालत: "rec" (record हो रहा है) / "idle" (रुका है) / "" (mic button दिख ही नहीं रहा)
; याद रखे हुए button पर तभी भरोसा जब वह "record हो रहा है" कहे; वरना composer के डिब्बे में ताज़ा ढूँढो, आख़िर में पूरी window में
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

; गड़बड़ के समय composer के आसपास क्या दिख रहा है (buttons और छोटी सूचनाएँ): वजह समझने के लिए log में जाता है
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
        Loop 3 {                                         ; composer से 3 स्तर ऊपर तक, जब तक डिब्बा बहुत बड़ा न हो जाए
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
    return (out = "") ? "" : (" | आसपास: " out)
}

; हर तरह के text box के लिए याद (registry में): n = कितनी बार बोलते-बोलते text आता दिखा,
; d = आवाज़ से text दिखने तक की सबसे लंबी देरी (ms), p = बोलते समय mic का सामान्य ऊँचा स्तर (x1000)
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

; accessibility tree को जगाए रखो ताकि CapsLock दबाते ही तुरंत चले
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
SetKeyDelay(10, 5)                      ; KeySend (SendEvent) की चाल

*CapsLock:: {
    global CAPS_HK_TICK := A_TickCount
    if GetKeyState("Shift", "P")
        SetCapsLockState(GetKeyState("CapsLock", "T") ? "AlwaysOff" : "AlwaysOn")
    else
        PushToTalk()
}

; Hotkeys की शर्तें window से रखी हैं, expression (#HotIf …) से नहीं। Expression वाली शर्त हर बार script के
; main हिस्से से पुछवाई जाती है; वह व्यस्त हो तो keyboard hook अटकता है, और ऐसा होने पर Windows hook को
; चुपचाप हटा देता है: तब CapsLock समेत कोई hotkey नहीं चलती। window वाली शर्त hook खुद तुरंत जाँच लेता है।
; push-to-talk चलते समय एक (screen से बाहर रखी) निशान-window दिखती रहती है; Esc की शर्त वही है।
; (शर्त उस window के नंबर से है, नाम से नहीं: नाम पूछने के लिए भी hook को main हिस्से का इंतज़ार करना पड़ता।)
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
Hotkey("*Esc", EscCancel)               ; बोलते / भेजते समय Esc = रद्द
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
                Status("✗ push-to-talk में error (debug.log)", 2500)
                Beep("fail")
            }
            ReleaseHeldKeys()
            Marker("")
            if !(PTT_QUEUED && KeyHeld())           ; CapsLock दोबारा दबाकर रखा है? तो तुरंत अगला
                break
            Log("PTT: पिछला खत्म होते ही अगला शुरू (CapsLock पहले से दबा था)")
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

; CapsLock अब भी दबा है (Esc से रद्द किया, या 5 मिनट पूरे हुए) तो छूटने तक रुको, वरना दबी key का auto-repeat नया
; push-to-talk शुरू कर देगा। key का छूटना hook से छूट गया हो तो raw input से पता चलता है; तब hook ताज़ा करके आगे बढ़ो।
WaitCapsUp() {
    if SIM_UNTIL
        return
    Loop 1200 {                                      ; ज़्यादा से ज़्यादा 10 मिनट
        if KeyWait("CapsLock", "T0.5")
            return
        if RAW.ok && !RAW.down && (RAW.up > PTT_T0) && (A_TickCount - RAW.up > 250)
            break
    }
    Log("CapsLock छूटने का पता hook से नहीं चला: hook ताज़ा किया", true)
    try InstallKeybdHook(true, true)
}

; dictation shortcut दबा रह गया हो तो छोड़ो (Ctrl अटका न रहे)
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

; हमारी शुरू की हुई dictation का बंद होना पक्का न हुआ हो तो बंद करो (mic खुला न रहे);
; app की tree न दिखे तो 20 सेकंड तक दोबारा कोशिश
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
                Log("safety[" tg.app.name "]: dictation चालू रह गई थी, बंद की [" sb.name "]: " PressOn(tg, sb.el), true)
                RestoreWin(prevWin, tg.hwnd)
            } else if !Btn(tg, tg.app.idle) && !tg.app.finalizes && (tries < 10) {
                done := false                            ; न चालू दिखी, न बंद: tree अभी नहीं दिख रही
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

; mic button "record हो रहा है" दिखाए तब तक रुको। 1 = शुरू हो गई, 0 = नहीं हुई (button अब भी रुका हुआ दिख रहा है),
; -1 = पता नहीं (button दिख ही नहीं रहा: तब अंदाज़े से दोबारा कुछ नहीं दबाना, वरना चालू recording बंद हो सकती है)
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
        if (st = -1) && Btn(tg, app.rec)                 ; डिब्बा बदल गया हो सकता है: पूरी window में देखो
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

; रुका हुआ (idle) mic button: box दिया हो तो उसी composer में, वरना पूरी window में
IdleBtn(tg, box := 0) {
    if box {
        try {
            return FindButton(box, tg.app.idle)
        }
    }
    return Btn(tg, tg.app.idle)
}
; recording रुक गई? idle mic दिख रहा है; या (Antigravity जैसे app में, जो रुकने के बाद कुछ देर "finalize" करता है) रुकने वाला button हट गया है
Stopped(tg, box := 0) {
    if IdleBtn(tg, box)
        return true
    return (tg.app.finalizes && !Btn(tg, tg.app.rec)) ? true : false
}
WaitIdle(tg, timeout, box := 0) => WaitFor(() => Stopped(tg, box), timeout)

; composer खाली हो जाए (यानी message चला गया) तब तक रुको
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

; लौटाता है कैसे शुरू हुई: "uia" (button), "keys" (shortcut की tap), "hold" (shortcut दबाकर), "already", या ""
; key दबाकर रखने पर Claude लंबी dictation बीच में बंद कर देता है, इसलिए वह सिर्फ आख़िरी रास्ता है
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
        ; आम तौर पर पहले button, फिर shortcut की tap; "Press and hold…" वाले chat में उल्टा क्रम
        r := 0
        if ((A_Index = 1) = holdStyle) {
            if FocusEdit(tg, ui) {                       ; shortcut तभी, जब cursor पक्का इसी text box में हो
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
        if (r < 0)                                       ; mic button गायब: हालत पता नहीं, दोबारा कुछ मत दबाओ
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

; लौटाता है true अगर dictation का बंद होना पक्का हो गया
; preferKeys: shortcut की tap से शुरू हुई थी तो पहले उसी से बंद करो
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
        if !sb                                           ; चालू नहीं दिख रही: बंद है तो ठीक, वरना और कुछ मत दबाओ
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
    Log("PTT: dictation बंद होना पक्का नहीं हुआ", true)
    return false
}

; रद्द, app के अपने तरीके से (तब बोला हुआ box में आता ही नहीं):
; Claude में "Cancel dictation" button; Antigravity में text box पर Esc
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

; box में आया text मिटाओ (text box पर focus पक्का होने पर ही)
ClearComposer(tg, ui) {
    try {
        if DRY_RUN || (EditText(ui.edit) = "")
            return
        if FocusEdit(tg, ui)
            KeySend("^a{Delete}")
    }
}

; लौटाता है "uia" (Send button), "enter", या ""
SendComposer(tg, ui) {
    app := tg.app
    if DRY_RUN
        return ""
    focused := FocusEdit(tg, ui)                         ; app आगे, cursor text box में
    busyNow := Btn(tg, app.busy) ? true : false          ; app जवाब दे रहा है: Send button की जगह Stop होता है, उसका ज़्यादा इंतज़ार बेकार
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
    if app.enterSends && focused {                       ; दूसरा तरीका: Enter (cursor text box में पक्का हो तभी)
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

; app जवाब दे रहा हो और भेजना न हो पाए, तो खत्म होते ही अपने आप भेजो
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
                CancelPending()                          ; बहुत देर हो गई, या user ने खुद भेज/मिटा दिया
            } else if EnabledSend(tg.app, ui.box) {
                prevWin := WinExist("A")
                if SendComposer(tg, ui) {
                    Log("pending: भेज दिया")
                    Status("✓ भेज दिया", 1200)
                    CancelPending()
                }
                RestoreWin(prevWin, tg.hwnd)
            }
        }
    }
    Ctx(prev)
}

; शुरू न होने पर log के लिए: उस पल की हालत
StartWhy(tg, ui, textBefore) {
    s := " | act=" (WinActive(tg.hwnd) ? 1 : 0)
    if ui {
        s .= " mic=[" ui.dname "] textBefore=" StrLen(textBefore)
        try s .= " micOn=" (ui.dEl ? UIA.Enabled(ui.dEl) : "-") " editFoc=" UIA.HasFocus(ui.edit)
    }
    return s
}

; क्या यह text अभी-अभी message बनकर chat में जा चुका है? (Claude के project chat में भेजे हुए हर message के पास
; "Show message actions for You said: …" नाम का button होता है)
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
    tag := dry ? "(जाँच) " : ""
    Ctx("ptt:pick")
    tg := PickTarget(true)
    if !tg {
        Status("Claude / Antigravity की window नहीं मिली", 2000)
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

    ; ---------- शुरू ----------
    Ctx("ptt:start")
    how := ""                                            ; log के लिए: कैसे-कैसे शुरू हुई
    textBefore := ""
    ui := GetComposer(tg)
    if !ui && !Btn(tg, app.rec) {                        ; app की tree सोई हो सकती है: CapsLock दबा रहने तक जगाते रहो
        Status(tag "… " app.name " तैयार हो रहा है")
        tw := A_TickCount
        while !ui && KeyHeld() && (A_TickCount - tw < 15000)
            ui := GetComposer(tg, 400)
    }
    tries := 0
    told := false
    startName := ""                                      ; शुरू करते समय mic button का नाम (किस तरह का text box है)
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
        ; शुरू नहीं हुई और CapsLock अब भी दबा है: beep से बताओ (ताकि user खाली हवा में न बोलता रहे) और दोबारा कोशिश करो
        Ev("शुरू नहीं हुई #" tries (ui ? (" mic=[" ui.dname "]") : " (mic नहीं मिला)"))
        if !told {
            told := true
            Status("✗ " app.name ": dictation शुरू नहीं हुई — दबाए रखो, दोबारा कोशिश कर रहा हूँ…")
            Beep("fail")
            Log("PTT[" app.name "]: पहली कोशिश में शुरू नहीं हुई" StartWhy(tg, ui, textBefore) Snapshot(tg, ui), true)
        }
        tw := A_TickCount
        while KeyHeld() && (A_TickCount - tw < 3000)
            Sleep(50)
        if !KeyHeld()
            break
        ui := GetComposer(tg, 400)
    }
    msStart := A_TickCount - t0
    if (how = "") {                                      ; अंदाज़े से कोई key नहीं भेजनी: app में कुछ और खुला हो सकता है
        Log("PTT[" app.name "]: " (ui ? "dictation शुरू नहीं हुई" : "mic button नहीं मिला") " tries=" tries StartWhy(tg, ui, textBefore) " (+" msStart "ms)" (told ? "" : Snapshot(tg, ui)), true)
        Status(ui ? ("✗ " app.name ": dictation शुरू नहीं हुई") : ("✗ " app.name " में mic button नहीं मिला"), 2500)
        if !told
            Beep("fail")
        Marker("")
        RestoreWin(prevWin, tg.hwnd)
        return
    }
    if told || queued
        Beep("ok")                                       ; देर से शुरू हुई: बता दो कि अब सुन रहा है
    Ev("शुरू " how)
    method := how                                        ; आख़िरी बार कैसे शुरू हुई
    if ui && (how != "already") && !dry {                ; शुरू होने के बाद का mic button (नाम बदल चुका है) पकड़ लो
        ui2 := Reget(tg, ui)
        if ui2
            ui := ui2
    }

    ; ---------- बोलना ----------
    PTT_REC := true
    PTT_PHASE := "hold"
    baseLen := StrLen(textBefore)
    Marker("hold", tg, baseLen)
    Ctx("ptt:hold")
    Status(tag "● " app.name ": बोलो…")
    Mic.Init()
    for i, nm in app.rec                                 ; पहले से चल रही थी: record वाले नाम से रुके हुए वाला नाम
        if (nm = startName) && (i <= app.idle.Length)
            startName := app.idle[i]
    surf := app.name "/" ((startName = "") ? "?" : startName)   ; किस तरह का text box (हर एक का व्यवहार अलग याद रखा जाता है)
    cal := CalGet(surf)
    if (dry = 3)
        cal := {n: 3, d: 500, p: 0.0}
    speechLevel := Max(SPEECH_PEAK, cal.p * 0.5)
    tRec := A_TickCount
    nextRep := tRec + 250
    nextCheck := tRec + 600
    lastCheck := tRec
    misses := 0                                          ; लगातार कितनी बार mic "रुका हुआ" दिखा
    blind := 0                                           ; लगातार कितनी बार mic button दिखा ही नहीं
    blindWarned := false
    drops := 0                                           ; कितनी बार recording अपने आप रुकी
    deaf := 0                                            ; कितनी बार "आवाज़ है पर शब्द नहीं" दिखा
    restartFails := 0
    nextRestart := 0
    nextRefresh := 0
    textFails := 0
    live := 0                                            ; बोलते समय box में दिखे नए अक्षर (सबसे ज़्यादा)
    liveText := ""
    lastLen := -1
    tLastText := 0
    shown := 0
    sessLen := RealLen(textBefore)                       ; इस recording की शुरुआत में box में कितना text था
    tText := 0                                           ; इस recording में पहली बार नया text कब दिखा
    tSpeech := 0                                         ; इस recording में पहली बार आवाज़ कब दिखी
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
        ; --- आवाज़ ---
        if (wPeak > maxPeak)
            maxPeak := wPeak
        if (wPeak >= speechLevel) {
            speechMs += dt
            spTotal += dt
            if !tSpeech
                tSpeech := now
        }
        wPeak := 0.0
        ; --- आगे वाली window / cursor बदला? ---
        act := WinActive(tg.hwnd) ? 1 : 0
        if (act != lastAct) {
            lastAct := act
            Ev(act ? "app आगे" : "दूसरी window आगे")
        }
        if act && ui {
            foc := -1
            try foc := UIA.HasFocus(ui.edit) ? 1 : 0
            if (foc != -1) {
                if (lastFoc != -1) && (foc != lastFoc)
                    Ev(foc ? "cursor text box में वापस" : "cursor text box से हटा")
                lastFoc := foc
            }
        }
        ; --- recording चल रही है? ---
        st := MicState(tg, ui)
        if dry && (dry != 2) && (st = "idle")
            st := "rec"
        if (st = "rec") {
            misses := 0
            if blind && blindWarned {
                Ev("mic button फिर दिखा")
                Status(tag "● " app.name ": बोलो…")
            }
            blind := 0
        } else if (st = "idle") {
            misses += 1
            blind := 0
        } else {
            blind += 1
            if (blind = 7) {                             ; करीब 2 सेकंड से mic button दिख ही नहीं रहा
                blindWarned := true
                Ev("mic button नहीं दिख रहा")
                Status("⚠ " app.name ": mic button नहीं दिख रहा — recording शायद रुक गई है")
                Beep("warn")
                ActivateA11y(tg.hwnd)
            }
        }
        if (misses >= 2) && (now >= nextRestart) {       ; दो बार लगातार रुकी दिखी: फिर से चालू करो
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
            if (h2 != "already") {                       ; ("already" = चल ही रही थी, बस button बदला था)
                drops += 1
                Ev("recording रुकी len=" curLen)
                if (h2 != "") {
                    method := h2
                    how .= "+" h2
                    restartFails := 0
                    Ev("फिर चालू " h2)
                    Status(tag "● " app.name ": बोलो… (recording रुक गई थी, फिर चालू की)")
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
                    Ev("फिर चालू नहीं हुई")
                    if (restartFails = 1) {
                        Status("■ " app.name " ने recording रोक दी — छोड़ो तो जो आया है वह भेज दूँगा")
                        Beep("warn")
                    }
                }
            }
            lastCheck := A_TickCount
            nextCheck := lastCheck + 600
            continue
        }
        ; --- box में text ---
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
            if (n > 0) && (n != shown) {                 ; बोला हुआ box में आता दिखे तो उसकी गिनती दिखाओ
                shown := n
                if !blindWarned && !warned
                    Status(tag "● " app.name ": बोलो… " n)
            }
            if !tText && (RealLen(cur) > sessLen) {
                tText := now
                Ev("text आने लगा")
                if tSpeech && (drops = 0) && (deaf = 0) && !dry
                    CalAdd(surf, now - tSpeech, maxPeak)
            }
        } else {
            textFails += 1
            if (textFails >= 2) && (now >= nextRefresh) { ; text box का पता पुराना पड़ गया: दोबारा ढूँढो
                nextRefresh := now + 1500
                ui2 := GetComposer(tg)
                if ui2 {
                    ui := ui2
                    textFails := 0
                }
            }
        }
        ; --- app सुन रहा है? आवाज़ आ रही है पर इस recording में एक भी शब्द नहीं आया ---
        ; (सिर्फ उन text boxes में जहाँ पहले कई बार बोलते-बोलते text आता दिख चुका है)
        if !tText && tSpeech && (cal.n >= 3) && (deaf < 3) && (st = "rec") {
            if (speechMs >= 5000) && (now - tSpeech >= Max(8000, cal.d * 2 + 2000)) {
                deaf += 1
                Ev("सुन नहीं रहा: आवाज़ " Round(speechMs / 1000, 1) "s, शब्द 0")
                if DEAF_RESTART && (deaf <= 2) && !dry {
                    Status("⟳ " app.name " सुन नहीं रहा था — dictation दोबारा चालू कर रहा हूँ; आख़िरी बात दोहराओ")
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
                        Ev("दोबारा चालू " h2)
                        Status("● " app.name ": बोलो…")
                    } else {
                        Ev("दोबारा चालू नहीं हुई")
                    }
                } else if !warned {
                    warned := true
                    Status("⚠ " app.name " सुन नहीं रहा (आवाज़ आ रही है, शब्द नहीं आ रहे) — छोड़कर दोबारा दबाओ")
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
    Status(tag (cancel ? "रद्द…" : "… भेज रहा हूँ"))
    Marker(cancel ? "cancel" : "released", tg, baseLen)
    Ctx("ptt:stop")
    stRel := MicState(tg, ui)
    if dry && (dry != 2) && (stRel = "idle")
        stRel := "rec"
    Ev((cancel ? "रद्द" : "छोड़ा") " mic=" ((stRel = "") ? "?" : stRel) " live=" live ((lastLen >= 0) ? (" text=" lastLen "@-" Round((A_TickCount - tLastText) / 1000, 1) "s") : ""))
    info := "PTT[" app.name "]" (dry ? ("(जाँच" dry " mark=" MarkShown() ")") : "") " how=" how " start=+" msStart "ms held=" held "ms" (drops ? (" drops=" drops) : "") (deaf ? (" deaf=" deaf) : "") (MISSED_UP ? " missedUp=1" : "")
    info .= " live=" live " pk=" (Mic.Count() ? (Round(maxPeak, 2) "/" Round(Max(defPeak, 0), 2)) : "-") " sp=" Round(spTotal / 1000) "s act=" (WinActive(tg.hwnd) ? 1 : 0)

    ; ---------- बंद ----------
    tStop := A_TickCount
    if cancel && CancelDictation(tg, ui) {
        PTT_REC := false
        Marker("")
        Log(info " → रद्द (app का cancel)")
        Status(tag "रद्द: कुछ नहीं भेजा", 1500)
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
        Log(info " → बंद करने के बाद text box नहीं मिला; कुछ नहीं भेजा", true)
        Log("  trace: " Join(TRACE, " | "), true)
        Status("✗ text box नहीं मिला: कुछ नहीं भेजा", 3000)
        Beep("fail")
        RestoreWin(prevWin, tg.hwnd)
        return
    }
    if cancel {
        Sleep(700)
        if (textBefore = "")
            ClearComposer(tg, ui)
        Marker("")
        Log(info " → रद्द")
        Status(tag "रद्द: कुछ नहीं भेजा", 1500)
        RestoreWin(prevWin, tg.hwnd)
        return
    }

    ; ---------- बोला हुआ text पूरा होने तक रुको ----------
    ; Claude: text SETTLE_MS तक न बदले तो पूरा मानो।
    ; Antigravity: रुकने के बाद वह कुछ देर transcription पूरी करता है और तब तक mic button हटा रहता है;
    ;   mic वापस दिखे और text ठहर जाए, तभी पूरा मानो (अधूरा text न चला जाए)।
    ; कुछ न आए तो: mic वापस "रुका हुआ" दिखने के बाद थोड़ी मोहलत। जिस text box में बोलते-बोलते text नहीं दिखता
    ;   (Claude का साधारण chat), वहाँ लंबी recording का text देर से आता है: मोहलत recording की लंबाई के हिसाब से।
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
        if PTT_CANCEL {                                  ; भेजने से पहले Esc दबा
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
        Log(info " → Esc: भेजा नहीं (text box में रखा है)", true)
        Status("रद्द: भेजा नहीं — जो आया है वह text box में रखा है", 3000)
        RestoreWin(prevWin, tg.hwnd)
        return
    }
    if (last = "") || (last == textBefore) {
        Marker("")
        if (live > 0) {                                  ; बोलते समय text दिख रहा था, अब box में नहीं है
            wasSent := false
            try wasSent := SentCheck(tg, liveText)
            if wasSent {
                Log(info " → box खाली: यह message पहले ही chat में जा चुका है (किसी और ने भेज दिया)", true)
                Status("✓ message पहले ही जा चुका था", 2500)
            } else {
                Log(info " → text दिख रहा था पर अब box में नहीं है (" ((stRel = "rec") ? "बंद करते ही गायब" : "recording पहले ही रुक चुकी थी") ")" Snapshot(tg, ui), true)
                Status("✗ " app.name " में बोला हुआ text नहीं बचा — Alt+Q दबाओ तो वापस आ जाएगा", 7000)
                Beep("fail")
            }
        } else {
            why := "कुछ नया transcribe नहीं हुआ"
            msg := "✗ कुछ transcribe नहीं हुआ"
            if Mic.Count() && (held >= 4000) {
                if (spTotal >= 3000) {
                    why .= " (आवाज़ आ रही थी: app ने सुना नहीं)"
                    msg := "✗ " app.name " ने सुना नहीं (आवाज़ आ रही थी) — दोबारा दबाकर बोलो"
                } else if (maxPeak < SPEECH_PEAK / 2) {
                    why .= " (mic से आवाज़ ही नहीं आई)"
                    msg := "✗ mic से आवाज़ ही नहीं आई — mic जाँचो"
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

    ; ---------- भेजो ----------
    Ctx("ptt:send")
    sent := SendComposer(tg, ui)
    if sent {
        Status("✓ भेज दिया", 1200)
    } else if dry {
        Status("(जाँच) भेजना छोड़ा", 1500)
    } else if Btn(tg, app.busy) {
        sent := "pending"
        StartPending(tg)
        Status(app.name " जवाब दे रहा है: खत्म होते ही भेज दूँगा", 3000)
    } else {
        Status("✗ भेज नहीं पाया: text box में रखा है", 4000)
        Beep("fail")
    }
    Marker("")
    Log(info " sent=" (sent ? sent : "नहीं") " कुल=" (A_TickCount - t0) "ms" (sent ? "" : Snapshot(tg, ui)), !sent)
    if !sent || drops || deaf || told || MISSED_UP || (TRACE.Length > 4)
        Log("  trace: " Join(TRACE, " | "), true)
    Ctx("ptt:restore")
    RestoreWin(prevWin, tg.hwnd)
}

; watchdog ने script को दोबारा चालू किया है: जो push-to-talk बीच में रह गया था उसे सँभालो
AfterRestart() {
    prev := Ctx("afterRestart")
    try {
        m := RegGet("ptt")
        hang := RegGet("hangStep")
        forced := InStr(hang, "force-restart") ? true : false
        Log((forced ? "कहने पर" : "अटकने के बाद") " दोबारा चालू | वजह और आख़िरी कदम: " hang " | अधूरा push-to-talk: " m, true)
        heldKeys := RegGet("held")
        if (heldKeys != "") {                            ; dictation का shortcut दबा रह गया था: छोड़ो (Ctrl अटका न रहे)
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
        msg := forced ? "⟳ push-to-talk script दोबारा चालू की गई" : "⟳ push-to-talk script अटक गई थी — दोबारा चालू हो गई है"
        if !PTT_ACTIVE
            Marker("")
        if tg {
            if Btn(tg, tg.app.rec) {                     ; recording चालू रह गई थी: बंद करो (mic खुला न रहे)
                StopDictation(tg)
                msg := "⟳ script अटक गई थी — दोबारा चालू हुई और recording रोक दी; text box में देख लो"
            }
            if (p[5] = "released") {                     ; CapsLock छोड़ा जा चुका था, बस भेजना बाकी था: भेज दो
                ui := GetComposer(tg, 2000)
                if ui {
                    Sleep(1200)
                    txt := Content(tg, ui)
                    if (StrLen(txt) > Integer(p[6])) {
                        prevWin := WinExist("A")
                        sent := SendComposer(tg, ui)
                        RestoreWin(prevWin, tg.hwnd)
                        Log("अटकने के बाद: बचा हुआ message " (sent ? ("भेज दिया (" sent ")") : "नहीं भेज पाया"), true)
                        msg := sent ? "⟳ script अटक गई थी — दोबारा चालू हुई और message भेज दिया" : "⟳ script अटक गई थी — message text box में रखा है, खुद भेज दो"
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
; Claude / Antigravity की window scroll: wheel संदेश सीधे window को (cursor/pen को छुए बिना)
; =====================================================================
PostWheel(hwnd, sx, sy, notches) {          ; notches > 0 = ऊपर, < 0 = नीचे
    wParam := (((notches > 0) ? 120 : -120) & 0xFFFF) << 16
    lParam := ((sy & 0xFFFF) << 16) | (sx & 0xFFFF)
    Loop Abs(notches) {
        PostMessage(0x020A, wParam, lParam, , hwnd)
        Sleep(15)
    }
}

; Claude: chat वाले हिस्से के बगल की सबसे चौड़ी जगह (sidebar छोड़कर) का बीच; न मिले तो 0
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
        if (w >= (prev.r - prev.l) + 250) {              ; अचानक चौड़ा: इसमें chat के अलावा कुछ और भी है
            leftEdge := Max(r.l, sbRight)
            leftGap := prev.l - leftEdge
            rightGap := r.r - prev.r
            if (leftGap >= minGap) || (rightGap >= minGap)
                return {x: (leftGap >= rightGap) ? (leftEdge + leftGap // 2) : (prev.r + rightGap // 2), y: midY}
        }
        if (w > prev.r - prev.l)
            prev := r
        if (UIA.CType(p) = 50030)                        ; Document तक पहुँच गए
            break
    }
    return 0
}

; chat और बगल वाले हिस्से के बीच के points खुद ढूँढो (layout बदले तो भी); 2 सेकंड याद रखो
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
    chat := {x: Round(wx + ww * app.fracChat), y: midY}  ; text box न मिले तो अंदाज़े वाली जगहें
    art := {x: Round(wx + ww * app.fracArt), y: midY}
    how := "fraction"
    try {
        ui := GetComposer(tg)
        e := ui ? UIA.Rect(ui.edit) : 0
        if e && (e.r - e.l > 100) {
            ; chat: text box के ठीक ऊपर का हिस्सा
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
            if PTT_ACTIVE && (A_TickCount - lastEv > 2000) {     ; बोलते समय scroll किया: trace में दर्ज
                lastEv := A_TickCount
                Ev("scroll (" (WinActive(tg.hwnd) ? "app आगे" : "app पीछे") ")")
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
; hotkeys के लिए window-समूह (program के नाम से; keyboard hook इन्हें खुद जाँचता है)
for crit_ in ["ahk_exe claude.exe", "ahk_exe Antigravity.exe ahk_class Chrome_WidgetWin_1"] {
    GroupAdd("PttApps", crit_)                   ; Claude, Antigravity
    GroupAdd("PttScroll", crit_)                 ; Claude, Antigravity, OneNote
}
GroupAdd("PttScroll", "ahk_exe ONENOTE.EXE")
GroupAdd("PttScroll", "OneNote ahk_exe ApplicationFrameHost.exe")

; pen/mouse का stroke नीचे वाले हिस्से में खत्म हो तो page ऊपर खिसकाओ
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

; (शर्तें window के समूह से: ऊपर "*Esc" के पास वजह लिखी है)
HotIfWinActive("ahk_group OneNoteGrp")
Hotkey("!s", (*) => Send("{WheelDown " SCROLL_NOTCHES "}"))     ; Alt+S = नीचे
Hotkey("!w", (*) => Send("{WheelUp " SCROLL_NOTCHES "}"))       ; Alt+W = ऊपर
Hotkey("!a", ToggleAutoScroll)                                  ; Alt+A = auto-scroll चालू/बंद
HotIfWinActive("ahk_group PttScroll")
Hotkey("!e", ScrollApp.Bind("art", "Up"))       ; Alt+E = बगल वाला हिस्सा ऊपर
Hotkey("!d", ScrollApp.Bind("art", "Down"))     ; Alt+D = बगल वाला हिस्सा नीचे
Hotkey("!r", ScrollApp.Bind("chat", "Up"))      ; Alt+R = chat ऊपर
Hotkey("!f", ScrollApp.Bind("chat", "Down"))    ; Alt+F = chat नीचे
HotIfWinActive("ahk_group PttApps")
Hotkey("!q", RestoreLast)                       ; Alt+Q = पिछली बार बोला हुआ text वापस text box में
HotIf()

ToggleAutoScroll(*) {
    global AUTO_SCROLL := !AUTO_SCROLL
    Status("Auto-scroll: " (AUTO_SCROLL ? "चालू" : "बंद"), 1200)
}

; app ने बोला हुआ text हटा दिया हो तो वही text (जो बोलते समय box में दिखा था) वापस लिख दो; भेजता नहीं
RestoreLast(*) {
    prev := Ctx("restoreLast")
    try {
        if (LAST_LIVE = "") {
            Status("वापस लाने को कुछ नहीं है", 1500)
            return
        }
        tg := PickTarget(true)
        ui := tg ? GetComposer(tg, 400) : 0
        if !ui || !FocusEdit(tg, ui) {
            Status("✗ पहले text box में click करो, फिर Alt+Q", 2500)
            return
        }
        KeyWait("Alt", "T1")                             ; Alt छूटने तक रुको, वरना अक्षर shortcut बन जाएँगे
        SendInput("{Text}" RegExReplace(LAST_LIVE, "\R+", " "))
        Status("✓ text वापस रख दिया — देखकर भेजो", 2500)
    } finally {
        Ctx(prev)
    }
}

; =====================================================================
; जाँच का छोटा रास्ता: इसी folder में cmd.txt नाम की file में एक शब्द लिखो →
;   state (हालत log में) | selftest (hotkeys चलती हैं?) | dry:1,4000 (बिना कुछ दबाए/भेजे 4s का push-to-talk) |
;   hang:30000 (watchdog की परीक्षा) | front:Claude | scroll:chat,Up | warn | cleanup | reload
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
        } else if (SubStr(cmd, 1, 6) = "front:") {       ; front:<app> = उस app की window को एक पल के लिए आगे लाकर वापस (अगला CapsLock उसी में जाए)
            for app in APPS {
                if (app.name = SubStr(cmd, 7)) && (h := AppWin(app)) {
                    prevWin := WinExist("A")
                    EnsureActive(h)
                    Sleep(200)
                    RestoreWin(prevWin, h)
                }
            }
        } else if (SubStr(cmd, 1, 5) = "hang:") {        ; जाँच: script को N ms के लिए सचमुच अटका दो (watchdog की परीक्षा)
            Log("test: " SubStr(cmd, 6) "ms के लिए अटक रहा हूँ", true)
            BC("cmd|test-hang")
            DllCall("Sleep", "uint", Integer(SubStr(cmd, 6)))
            Log("test: अटकना खत्म (watchdog ने नहीं छेड़ा)", true)
        } else if (SubStr(cmd, 1, 4) = "dry:") {         ; जाँच: dry:<0-3>[,<ms>] = बिना कुछ दबाए/भेजे push-to-talk का पूरा रास्ता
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
        } else if (SubStr(cmd, 1, 8) = "selftest") {     ; जाँच: hotkeys सचमुच चलती हैं? selftest:caps / selftest:mark
            SelfTest((StrLen(cmd) > 9) ? SubStr(cmd, 10) : "caps")
        } else if (cmd = "warn") {                       ; जाँच: load के समय की चेतावनियाँ warnings.txt में
            RunWait(A_ComSpec ' /c ""' A_AhkPath '" /ErrorStdOut=UTF-8 /validate "' A_ScriptFullPath '" > "' A_ScriptDir '\warnings.txt" 2>&1"', , "Hide")
            Log("warn: warnings.txt लिखी", true)
        }
    } catch as e {
        Log("cmd error: " e.Message, true)
    } finally {
        Ctx(prev)
    }
}

; जाँच: hotkeys सचमुच चलती हैं? Script अपनी ही भेजी keys से CapsLock और Esc की hotkey चलाकर देखती है।
; ("dry" तरीके में: app में कुछ दबाया/भेजा नहीं जाता, microphone चालू नहीं होता।)
; हर key भेजने में लगा समय भी लिखा जाता है: keyboard hook अटके तो वह समय बहुत बढ़ जाता है।
SelfTest(what := "caps") {
    global PTT_CANCEL
    res := "selftest(" what "):"
    HookReport("before")
    SendLevel(1)                                         ; ताकि अपनी भेजी keys से अपनी hotkeys चल सकें
    try {
        if InStr(what, "caps") {                         ; CapsLock: hotkey चले तो (dry) push-to-talk तुरंत "रद्द" होकर लौटेगा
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
            PTT_CANCEL := false                          ; निशान-window के बिना Esc: hotkey नहीं चलनी चाहिए (Esc आगे वाली window को जाती है)
            t := A_TickCount
            SendEvent("{Esc}")
            d1 := A_TickCount - t
            Sleep(250)
            res .= " esc(बिना निशान)=" (PTT_CANCEL ? 1 : 0) " (" d1 "ms)"
        }
        if InStr(what, "mark") {
            PttMark(true)                                ; निशान के साथ: चलनी चाहिए (और Esc किसी window को नहीं जाती)
            Sleep(150)
            PTT_CANCEL := false
            t := A_TickCount
            SendEvent("{Esc}")
            d1 := A_TickCount - t
            Sleep(250)
            res .= " esc(निशान के साथ)=" (PTT_CANCEL ? 1 : 0) " (" d1 "ms) mark=" MarkShown()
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

; जाँच: AutoHotkey की अपनी सूची से hotkeys और keyboard hook की हालत hook-report.txt में।
; (निजता: key history में से सिर्फ ऊपर की जानकारी और CapsLock/Escape वाली lines रखी जाती हैं, बाकी दबाई गई keys नहीं)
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
            } else {                                     ; बाकी keys: सिर्फ गिनती के लिए, नाम और window छुपाकर
                c := StrSplit(line, "`t")
                if (c.Length >= 5)
                    out .= c[1] " (छुपाया)`t" c[3] "`t" c[4] "`t" c[5] "`n"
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

; जाँच का तरीका चालू/बंद (अपने आप 2 मिनट में बंद)
SetDry(n) {
    global DRY_RUN := n, DRY_UNTIL := A_TickCount + 120000
    Log("dry=" n, true)
}

LogState() {
    for app in APPS {
        hwnd := AppWin(app)
        if !hwnd {
            Log("state[" app.name "]: window नहीं", true)
            continue
        }
        tg := {app: app, hwnd: hwnd}
        t := A_TickCount
        ui := GetComposer(tg, 1500)
        if !ui {
            s := "state[" app.name "]: composer नहीं मिला"
            try {                                        ; क्या खुला है, यह समझने के लिए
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
            s .= " send=" (d ? "[" d.name "]" (UIA.Enabled(d.el) ? "" : "(off)") : "नहीं")
        }
        try {
            st := ScrollTargets(tg)
            s .= " scroll=" st.how " chat=" st.chat.x "," st.chat.y " art=" st.art.x "," st.art.y
        }
        try {
            c := CalGet(app.name "/" ui.dname)
            s .= " cal=" c.n "/" c.d "ms/" Round(c.p, 2)
        }
        Log(s " active=" (WinActive(hwnd) ? 1 : 0), true)
    }
    tg := PickTarget(true)
    Mic.Init()
    Log("state: CapsLock अभी यहाँ जाएगा → " (tg ? tg.app.name : "कहीं नहीं") " | mics=" Mic.Count() " peak=" Round(Mic.Peak(), 3) " def=" Round(Mic.DefPeak(), 3)
        . " | watchdog=" (WdAlive() ? 1 : 0) " raw=" (RAW.ok ? 1 : 0) "/" RAW.n "/caps" RAW.caps " hookFixes=" HOOK_FIXES " hookRefresh=" HOOK_REFRESHES " dry=" DRY_RUN " mark=" MarkShown() " | " VERSION, true)
}
