' CLI Auto Update launcher, started by Task Scheduler. Runs cli_autoupdate.ps1 (same folder) without a window. ASCII only.
Dim sh, fso, dir
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
WScript.Quit sh.Run("powershell.exe -NoProfile -ExecutionPolicy Bypass -File """ & dir & "\cli_autoupdate.ps1""", 0, True)
