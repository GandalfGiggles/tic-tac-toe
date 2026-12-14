#Requires AutoHotkey v2.0
#SingleInstance Force
#NoTrayIcon
Persistent

; =====================================================================
; Push-to-talk script की निगरानी (watchdog)
;   main script (claude-push-to-talk.ahk) अटक जाए तो उसे बंद करके दोबारा चालू करता है,
;   और debug.log में लिख देता है कि वह किस कदम पर अटकी थी।
;   main script इसे खुद चालू करती है; main बंद हो तो यह भी 10 सेकंड में बंद हो जाता है।
;   इसी folder में ये files रखने पर:
;     force-restart.txt = main script को तुरंत बंद करके दोबारा चालू करो
;     validate.txt      = सिर्फ जाँचो कि main script load होगी या नहीं (नतीजा validate-result.txt में)
; =====================================================================
MAIN    := A_ScriptDir "\claude-push-to-talk.ahk"
REGKEY  := "HKCU\Software\ClaudePTT"
LOGFILE := A_ScriptDir "\debug.log"
HANG_MS    := 12000         ; main script इतनी देर एक ही कदम पर रुकी रहे तो अटकी मानो
PTT_MAX_MS := 480000        ; कोई push-to-talk इतनी देर एक ही हालत में दिखे तो अटका मानो

DetectHiddenWindows(true)
lastCheck := A_TickCount
pingBad := 0                ; कब से window जवाब नहीं दे रही
gone := 0                   ; कितनी बार लगातार main चलती नहीं मिली
launched := 0               ; हमने main कब चालू की (उसे शुरू होने का समय देना है)
hbSeen := ""                ; main का heartbeat: पिछली बार देखा गया मान
hbSince := A_TickCount      ; वह मान हमें कब से वैसा ही दिख रहा है (हमारी अपनी घड़ी से)
pttSeen := ""
pttSince := A_TickCount
WLog("चालू")
SetTimer(Check, 2000)

WLog(msg) {
    try FileAppend(FormatTime(, "MM-dd HH:mm:ss") "." A_MSec " | watchdog: " msg "`n", LOGFILE, "UTF-8")
}

; main script की (छुपी हुई) window, न चल रही हो तो 0
MainWin() {
    try {
        for h in WinGetList("ahk_class AutoHotkey")
            if InStr(WinGetTitle(h), MAIN)
                return h
    }
    return 0
}

RegStr(name) {
    try {
        return RegRead(REGKEY, name)
    } catch {
        return ""
    }
}

; main script की file load होगी? (गलत file हो तो उसे चालू करने का कोई फ़ायदा नहीं)
ValidMain() {
    errFile := A_ScriptDir "\load-error.txt"
    rc := -999
    try rc := RunWait(A_ComSpec ' /c ""' A_AhkPath '" /ErrorStdOut=UTF-8 /validate "' MAIN '" > "' errFile '" 2>&1"', , "Hide")
    if (rc = 0) {
        try FileDelete(errFile)
        return true
    }
    WLog("main script load नहीं होगी (rc=" rc "): load-error.txt देखो")
    return false
}

Restart(hwnd, why, step) {
    global pingBad, launched, hbSince, pttSince
    if !ValidMain() {
        hbSince := A_TickCount              ; थोड़ी देर बाद फिर देखेंगे
        pttSince := A_TickCount
        pingBad := 0
        return
    }
    pid := 0
    if hwnd
        try pid := WinGetPID(hwnd)
    WLog("main script दोबारा चालू कर रहा हूँ | वजह: " why " | आख़िरी कदम: " step)
    try RegWrite(why " | " step, "REG_SZ", REGKEY, "hangStep")
    if pid {
        try ProcessClose(pid)
        try ProcessWaitClose(pid, 3)
    }
    pingBad := 0
    launched := A_TickCount
    hbSince := launched
    pttSince := launched
    try Run('"' A_AhkPath '" "' MAIN '" /restarted')
}

Check() {
    global lastCheck, pingBad, gone, launched, hbSeen, hbSince, pttSeen, pttSince
    now := A_TickCount
    slept := (now - lastCheck > 10000)      ; हम खुद रुके रहे (PC सो रहा था): पुरानी गिनती पर भरोसा नहीं
    lastCheck := now
    hwnd := MainWin()

    ; (क) सिर्फ जाँच
    f := A_ScriptDir "\validate.txt"
    if FileExist(f) {
        ok := false
        try {
            FileDelete(f)
            ok := true
        }
        if ok {
            res := ValidMain() ? "OK" : "ERROR"
            try FileDelete(A_ScriptDir "\validate-result.txt")
            try FileAppend(res " " FormatTime(, "HH:mm:ss"), A_ScriptDir "\validate-result.txt", "UTF-8")
        }
        return
    }
    ; (ख) ज़बरदस्ती दोबारा चालू
    f := A_ScriptDir "\force-restart.txt"
    if FileExist(f) {
        ok := false
        try {
            FileDelete(f)
            ok := true
        }
        if ok {
            gone := 0
            Restart(hwnd, "force-restart.txt", RegStr("step"))
        }
        return
    }

    if !hwnd {
        if launched && (now - launched < 15000)
            return
        gone += 1
        if (gone >= 5) {                    ; main बंद है (user ने बंद की होगी): हम भी बंद
            WLog("main script नहीं चल रही: बंद")
            ExitApp()
        }
        return
    }
    gone := 0
    ; main के heartbeat और push-to-talk के निशान: जब से नहीं बदले, वह समय हम अपनी घड़ी से गिनते हैं
    hb := RegStr("hb")
    if (hb != hbSeen) || slept {
        hbSeen := hb
        hbSince := now
    }
    ptt := RegStr("ptt")
    if (ptt != pttSeen) || slept {
        pttSeen := ptt
        pttSince := now
    }
    if slept || (launched && (now - launched < 15000)) {
        pingBad := 0
        return
    }
    why := ""
    step := RegStr("step")
    ; (1) window जवाब दे रही है?
    alive := DllCall("SendMessageTimeoutW", "ptr", hwnd, "uint", 0, "ptr", 0, "ptr", 0, "uint", 2, "uint", 1500, "ptr*", &r := 0, "ptr")
    if alive {
        pingBad := 0
    } else {
        if !pingBad
            pingBad := now
        if (now - pingBad >= HANG_MS)
            why := "window " Round((now - pingBad) / 1000) "s से जवाब नहीं दे रही"
    }
    ; (2) किसी काम के बीच में रुकी हुई है? (heartbeat रुका है और आख़िरी कदम "idle" नहीं)
    if (why = "") && (hb != "") && (now - hbSince >= HANG_MS) {
        ctx := RegExReplace(step, "^\S+\s+")
        ctx := RegExReplace(ctx, "\|.*$")
        if (ctx != "idle") && (ctx != "")
            why := Round((now - hbSince) / 1000) "s से एक ही कदम पर रुकी है"
    }
    ; (3) push-to-talk बहुत देर से एक ही हालत में है?
    if (why = "") && (SubStr(ptt, 1, 2) = "1|") && (now - pttSince >= PTT_MAX_MS)
        why := "push-to-talk " Round((now - pttSince) / 60000) " मिनट से एक ही हालत में दिख रहा है"
    if (why != "")
        Restart(hwnd, why, step)
}
