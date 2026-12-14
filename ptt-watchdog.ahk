#Requires AutoHotkey v2.0
#SingleInstance Force
#NoTrayIcon
Persistent

; =====================================================================
; Watchdog for the push-to-talk script
;   if the main script (claude-push-to-talk.ahk) hangs, kills and restarts it,
;   and writes to debug.log which step it was stuck on.
;   The main script starts this itself; if the main script exits, this exits within 10 seconds too.
;   Placing these files in this folder:
;     force-restart.txt = kill and restart the main script right away
;     validate.txt      = only check whether the main script will load (result in validate-result.txt)
; =====================================================================
MAIN    := A_ScriptDir "\claude-push-to-talk.ahk"
REGKEY  := "HKCU\Software\ClaudePTT"
LOGFILE := A_ScriptDir "\debug.log"
HANG_MS    := 12000         ; main script stuck on the same step this long = hung
PTT_MAX_MS := 480000        ; a push-to-talk showing the same state this long = hung

DetectHiddenWindows(true)
lastCheck := A_TickCount
pingBad := 0                ; since when the window hasn't responded
gone := 0                   ; how many checks in a row the main script wasn't found running
launched := 0               ; when we started the main script (give it time to start)
hbSeen := ""                ; main script's heartbeat: the value seen last time
hbSince := A_TickCount      ; since when that value has stayed the same (by our own clock)
pttSeen := ""
pttSince := A_TickCount
WLog("started")
SetTimer(Check, 2000)

WLog(msg) {
    try FileAppend(FormatTime(, "MM-dd HH:mm:ss") "." A_MSec " | watchdog: " msg "`n", LOGFILE, "UTF-8")
}

; the main script's (hidden) window, 0 if not running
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

; will the main script file load? (no point starting a broken file)
ValidMain() {
    errFile := A_ScriptDir "\load-error.txt"
    rc := -999
    try rc := RunWait(A_ComSpec ' /c ""' A_AhkPath '" /ErrorStdOut=UTF-8 /validate "' MAIN '" > "' errFile '" 2>&1"', , "Hide")
    if (rc = 0) {
        try FileDelete(errFile)
        return true
    }
    WLog("main script will not load (rc=" rc "): see load-error.txt")
    return false
}

Restart(hwnd, why, step) {
    global pingBad, launched, hbSince, pttSince
    if !ValidMain() {
        hbSince := A_TickCount              ; check again a bit later
        pttSince := A_TickCount
        pingBad := 0
        return
    }
    pid := 0
    if hwnd
        try pid := WinGetPID(hwnd)
    WLog("restarting the main script | reason: " why " | last step: " step)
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
    slept := (now - lastCheck > 10000)      ; we ourselves were paused (PC was asleep): don't trust the old counts
    lastCheck := now
    hwnd := MainWin()

    ; (a) check only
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
    ; (b) forced restart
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
        if (gone >= 5) {                    ; main is gone (the user probably closed it): exit too
            WLog("main script not running: exiting")
            ExitApp()
        }
        return
    }
    gone := 0
    ; main's heartbeat and push-to-talk marker: we time how long they stay unchanged with our own clock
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
    ; (1) is the window responding?
    alive := DllCall("SendMessageTimeoutW", "ptr", hwnd, "uint", 0, "ptr", 0, "ptr", 0, "uint", 2, "uint", 1500, "ptr*", &r := 0, "ptr")
    if alive {
        pingBad := 0
    } else {
        if !pingBad
            pingBad := now
        if (now - pingBad >= HANG_MS)
            why := "window " Round((now - pingBad) / 1000) "s without responding"
    }
    ; (2) stuck in the middle of a task? (heartbeat stopped and last step is not "idle")
    if (why = "") && (hb != "") && (now - hbSince >= HANG_MS) {
        ctx := RegExReplace(step, "^\S+\s+")
        ctx := RegExReplace(ctx, "\|.*$")
        if (ctx != "idle") && (ctx != "")
            why := Round((now - hbSince) / 1000) "s stuck on the same step"
    }
    ; (3) push-to-talk in the same state for too long?
    if (why = "") && (SubStr(ptt, 1, 2) = "1|") && (now - pttSince >= PTT_MAX_MS)
        why := "push-to-talk " Round((now - pttSince) / 60000) " minutes in the same state"
    if (why != "")
        Restart(hwnd, why, step)
}
