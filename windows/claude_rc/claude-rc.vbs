' Claude Remote Control launcher, started by Task Scheduler at logon ("Claude Remote Control").
' Runs claude_rc_keepalive.ps1 (in the same folder as this file) without a window and waits for it.
' ASCII only.
Dim sh, fso, dir, rc
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
rc = sh.Run("powershell.exe -NoProfile -ExecutionPolicy Bypass -File """ & dir & "\claude_rc_keepalive.ps1""", 0, True)
WScript.Quit rc
