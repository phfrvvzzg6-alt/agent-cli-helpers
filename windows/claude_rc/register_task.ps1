# register_task.ps1 - show / install / uninstall the logon task "Claude Remote Control".
# Run it in a normal (not elevated) PowerShell, from the folder that holds it:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\register_task.ps1 [-Action status|install|uninstall] [-Start] [-CopyOnly] [-WorkDir <folder>] [-Name <name>] [-Capacity <n>]
# install   : copy the keepalive, its helper and the launcher to %USERPROFILE%\ClaudeRemote (sha256 checked) and register the task
#             (logon, interactive, not elevated, restarted up to 3 times if the keepalive ends with an error).
#             -Start also starts the task now. -CopyOnly copies and checks only (no task).
#             -WorkDir (folder to serve, default %USERPROFILE%), -Name (default the computer name) and -Capacity (default 4)
#             are written to claude_rc.conf in the install folder; settings not given keep their earlier value.
#             Refused while the keepalive is running (it would keep running its old code): uninstall first.
# uninstall : stop and remove the task, and stop the keepalive that runs from the install folder (only that one).
#             The `claude remote-control` server is never ended by this script (a command line does not prove who started
#             it): a running server is reported with the command to end it by hand. The folder and its log are left in place.
# ASCII only: Windows PowerShell 5.1 reads a BOM-less script as ANSI.
[CmdletBinding()]
param(
  [ValidateSet('status', 'install', 'uninstall')][string]$Action = 'status',
  [switch]$Start,
  [switch]$CopyOnly,
  [string]$TaskName = 'Claude Remote Control',
  [string]$InstallDir = (Join-Path $env:USERPROFILE 'ClaudeRemote'),
  [string]$WorkDir,
  [string]$Name,
  [int]$Capacity
)
$ErrorActionPreference = 'Stop'
$Src = $PSScriptRoot
$Files = @('claude_rc_keepalive.ps1', 'claude_rc_common.ps1', 'claude-rc.vbs')
. (Join-Path $Src 'claude_rc_common.ps1')
$InstalledKeepalive = Join-Path $InstallDir 'claude_rc_keepalive.ps1'
$Conf = Join-Path $InstallDir 'claude_rc.conf'

function Sha([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() }
function KeepaliveProcs {
  # only a powershell.exe that runs the installed keepalive with -File (not one that merely mentions the file)
  @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -and (Test-KeepaliveCommandLine ([string]$_.CommandLine) $InstalledKeepalive) })
}
function Show-Status {
  $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  if ($t) { 'task: ' + $TaskName + ' state=' + $t.State + ' runlevel=' + $t.Principal.RunLevel + ' logon=' + $t.Principal.LogonType } else { 'task: ' + $TaskName + ' (not registered)' }
  foreach ($f in $Files) {
    $d = Join-Path $InstallDir $f
    if (Test-Path -LiteralPath $d) { 'installed: ' + $f + ' same_as_source=' + ((Sha $d) -eq (Sha (Join-Path $Src $f))) } else { 'installed: ' + $f + ' (missing)' }
  }
  if (Test-Path -LiteralPath $Conf) { 'settings: ' + (([IO.File]::ReadAllLines($Conf) | Where-Object { $_ }) -join ' ') } else { 'settings: (defaults)' }
  $ks = @(KeepaliveProcs)
  'keepalive pids: ' + (($ks | ForEach-Object { $_.ProcessId }) -join ',')
  foreach ($k in $ks) {
    # the running keepalive uses the code it loaded at its start, not what is on disk now
    $newer = @($Files | Where-Object { (Test-Path -LiteralPath (Join-Path $InstallDir $_)) -and ((Get-Item -LiteralPath (Join-Path $InstallDir $_)).LastWriteTime -gt $k.CreationDate) })
    '  pid ' + $k.ProcessId + ' started ' + $k.CreationDate.ToString('yyyy-MM-dd HH:mm:ss') + '; installed files changed after that: ' + $(if ($newer.Count -gt 0) { 'YES (' + ($newer -join ',') + ') - it still runs the old code' } else { 'no' })
  }
  $st = Get-RcServerState 'claude.exe'
  'server: ' + $st.State + ' pids=' + ($st.Pids -join ',') + $(if ($st.Why) { ' (' + $st.Why + ')' } else { '' })
  $log = Join-Path $InstallDir 'keepalive.log'
  if (Test-Path -LiteralPath $log) { 'log (last 5 lines):'; Get-Content -LiteralPath $log -Tail 5 | ForEach-Object { '  ' + $_ } }
}

if ($Action -eq 'install') {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  if ((New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'run this in a normal PowerShell, not an elevated one (the task must see the mapped network drive)'
  }
  foreach ($f in $Files) { if (-not (Test-Path -LiteralPath (Join-Path $Src $f) -PathType Leaf)) { throw ('source file missing: ' + $f) } }
  # A running keepalive keeps the code it loaded: replacing its files would only look like an update.
  $running = @(KeepaliveProcs)
  if ($running.Count -gt 0) {
    throw ('the keepalive is running (pid ' + (($running | ForEach-Object { $_.ProcessId }) -join ',') + '); run -Action uninstall first, then install again')
  }
  New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
  foreach ($f in $Files) {
    $s = Join-Path $Src $f
    $d = Join-Path $InstallDir $f
    Copy-Item -LiteralPath $s -Destination $d -Force
    if ((Sha $s) -ne (Sha $d)) { throw ('copy mismatch: ' + $f) }
    (Get-Item -LiteralPath $d).LastWriteTime = Get-Date   # the install time, so status can compare it with a keepalive's start
    'copied ' + $f + ' sha256=' + (Sha $d)
  }
  $kv = [ordered]@{}
  if (Test-Path -LiteralPath $Conf) { foreach ($l in [IO.File]::ReadAllLines($Conf)) { if ($l -match '^\s*(\w+)\s*=\s*(.*?)\s*$') { $kv[$Matches[1]] = $Matches[2] } } }
  foreach ($k in @('WorkDir', 'Name', 'Capacity')) { if ($PSBoundParameters.ContainsKey($k)) { $kv[$k] = [string](Get-Variable -Name $k -ValueOnly) } }
  if ($kv.Count -gt 0) {
    [IO.File]::WriteAllText($Conf, ((@($kv.Keys | ForEach-Object { $_ + '=' + $kv[$_] }) -join "`r`n") + "`r`n"), [Text.Encoding]::ASCII)
    'settings written: ' + $Conf
  }
  if (-not $CopyOnly) {
    $user = $id.Name
    $act = New-ScheduledTaskAction -Execute (Join-Path $env:WINDIR 'System32\wscript.exe') -Argument ('"' + (Join-Path $InstallDir 'claude-rc.vbs') + '"')
    $trg = New-ScheduledTaskTrigger -AtLogOn -User $user
    $prn = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    # If the keepalive itself ends with an error, the task starts it again (up to 3 times, 1 minute apart).
    $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $TaskName -Action $act -Trigger $trg -Principal $prn -Settings $set -Description 'Keeps claude remote-control running (claude_rc). Remove with register_task.ps1 -Action uninstall.' -Force | Out-Null
    'task registered: ' + $TaskName
    if ($Start) { Start-ScheduledTask -TaskName $TaskName; 'task started' }
  }
}
elseif ($Action -eq 'uninstall') {
  $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  if ($t) {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    'task removed: ' + $TaskName
  } else { 'task was not registered' }
  foreach ($p in KeepaliveProcs) { Stop-Process -Id $p.ProcessId -Force -Confirm:$false -ErrorAction SilentlyContinue; 'keepalive stopped pid=' + $p.ProcessId }
  # The server itself is never ended here: its command line does not prove who started it.
  $st = Get-RcServerState 'claude.exe'
  if ($st.State -eq 'running') {
    'a remote-control server is still running. Nothing restarts it any more. To end it, check that it is the one you mean and run:'
    foreach ($id2 in $st.Pids) { '  Stop-Process -Id ' + $id2 }
  }
}
Show-Status
