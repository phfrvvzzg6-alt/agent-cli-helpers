# register_task.ps1 - show / install / uninstall the nightly task "CLI Auto Update". ASCII only.
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\register_task.ps1 [-Action status|install|uninstall]   (from the cli_autoupdate folder)
# install: copies the files to %USERPROFILE%\CliAutoUpdate (sha256 checked; the settings file there is kept) and registers the task
#          (every day at 04:45, or after the next logon if the PC was off; interactive user, not elevated).
[CmdletBinding()]
param([ValidateSet('status', 'install', 'uninstall')][string]$Action = 'status', [string]$TaskName = 'CLI Auto Update',
  [string]$InstallDir = (Join-Path $env:USERPROFILE 'CliAutoUpdate'), [string]$At = '04:45')
$ErrorActionPreference = 'Stop'
$Map = @{ 'cli_autoupdate.ps1' = $PSScriptRoot; 'codex_check.sh' = $PSScriptRoot; 'cli-autoupdate.vbs' = $PSScriptRoot
  'claude_rc_common.ps1' = (Join-Path (Split-Path -Parent $PSScriptRoot) 'claude_rc') }
function Sha([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
if ($Action -eq 'install') {
  New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
  foreach ($f in $Map.Keys) {
    $s = Join-Path $Map[$f] $f; $d = Join-Path $InstallDir $f
    Copy-Item -LiteralPath $s -Destination $d -Force
    if ((Sha $s) -ne (Sha $d)) { throw ('copy mismatch: ' + $f) }
  }
  $c = Join-Path $InstallDir 'cli_autoupdate.conf'
  if (-not (Test-Path -LiteralPath $c)) { [IO.File]::WriteAllText($c, "CODEX_ROOT_INSTALL=off`n") }
  $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
  $act = New-ScheduledTaskAction -Execute (Join-Path $env:WINDIR 'System32\wscript.exe') -Argument ('"' + (Join-Path $InstallDir 'cli-autoupdate.vbs') + '"')
  $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 2) -MultipleInstances IgnoreNew
  Register-ScheduledTask -TaskName $TaskName -Action $act -Trigger (New-ScheduledTaskTrigger -Daily -At $At) -Settings $set `
    -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited) `
    -Description 'Updates Claude Code and Codex after checks (cli_autoupdate). Remove with register_task.ps1 -Action uninstall.' -Force | Out-Null
} elseif ($Action -eq 'uninstall') {
  if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false }
}
$t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($t) { $i = $t | Get-ScheduledTaskInfo; 'task: ' + $TaskName + ' state=' + $t.State + ' next=' + $i.NextRunTime + ' last=' + $i.LastRunTime + ' rc=' + $i.LastTaskResult } else { 'task: ' + $TaskName + ' (not registered)' }
foreach ($f in $Map.Keys) { $d = Join-Path $InstallDir $f; if (Test-Path -LiteralPath $d) { 'installed: ' + $f + ' same_as_source=' + ((Sha $d) -eq (Sha (Join-Path $Map[$f] $f))) } else { 'installed: ' + $f + ' (missing)' } }
$c = Join-Path $InstallDir 'cli_autoupdate.conf'; if (Test-Path -LiteralPath $c) { 'settings: ' + (([IO.File]::ReadAllLines($c)) -join ' ') }
$l = Join-Path $InstallDir 'update.log'; if (Test-Path -LiteralPath $l) { 'log (last 6 lines):'; Get-Content -LiteralPath $l -Tail 6 | ForEach-Object { '  ' + $_ } }
