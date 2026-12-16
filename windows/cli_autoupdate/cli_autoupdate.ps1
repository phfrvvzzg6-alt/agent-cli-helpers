# cli_autoupdate.ps1 - nightly update of the CLIs on a Windows PC: Claude Code (Windows) and Codex (in WSL).
# Started by the task "CLI Auto Update" through cli-autoupdate.vbs. ASCII only (Windows PowerShell 5.1, no BOM).
#
# Rules kept by this script:
#   - a new version stays only after it passed the checks; otherwise the version used before is put back or kept
#   - nothing is done while the thing is in use (see Get-RcBusy, and codex_check.sh for Codex)
#   - Codex: the new version is installed side by side in the WSL home folder and has to pass a conversation check there.
#     Only then "npm install -g @openai/codex@<that version>" runs as the WSL root user, and only if the settings file says
#     CODEX_ROOT_INSTALL=on. That is the only command this script runs as root.
#   - WSL itself is never restarted. Output of the CLIs is not logged (only versions, times and results).
# Settings file %USERPROFILE%\CliAutoUpdate\cli_autoupdate.conf: CODEX_ROOT_INSTALL=on|off (default off),
#   SERVER_NAME=<the --name of your claude remote-control server> (default the computer name, as in claude_rc).
[CmdletBinding()]
param(
  [string[]]$Parts = @('claude', 'rc', 'codex'),
  [string]$ClaudeExe = (Join-Path $env:USERPROFILE '.local\bin\claude.exe'),
  [string]$VersionsDir = (Join-Path $env:USERPROFILE '.local\share\claude\versions'),
  [string]$StateDir = (Join-Path $env:USERPROFILE 'CliAutoUpdate'),
  [string]$ProjectsDir = (Join-Path $env:USERPROFILE '.claude\projects'),
  [string]$ServerProcessName = 'claude.exe',
  [string]$ServerName = '',
  [string]$KeepaliveTask = 'Claude Remote Control',
  [string]$Distro = 'Ubuntu-24.04',
  [string]$CodexCheck = '',
  [string]$LatestClaude = '',
  [int]$IdleMinutes = 60,
  [int]$MaxTries = 3,
  [int]$RestartWaitSec = 240,
  [switch]$LibOnly
)
$ErrorActionPreference = 'Continue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
. (Join-Path $PSScriptRoot 'claude_rc_common.ps1')
if (-not $CodexCheck) { $CodexCheck = Join-Path $PSScriptRoot 'codex_check.sh' }
$Utf8 = New-Object Text.UTF8Encoding($false)
$script:Rc = 0

function Log([string]$m) {
  $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + ' ' + $m
  try {
    $f = Join-Path $StateDir 'update.log'
    if ((Test-Path -LiteralPath $f) -and ((Get-Item -LiteralPath $f).Length -gt 512KB)) { Move-Item -LiteralPath $f -Destination ($f + '.1') -Force }
    [IO.File]::AppendAllText($f, $line + "`n", $Utf8)
  } catch { }
  Write-Output $line
}
function Get-Setting([string]$key, [string]$default) {
  $f = Join-Path $StateDir 'cli_autoupdate.conf'
  if (Test-Path -LiteralPath $f) { foreach ($l in [IO.File]::ReadAllLines($f)) { if ($l -match ('^' + $key + '=(\S+)\s*$')) { return $Matches[1] } } }
  return $default
}
if (-not $ServerName) { $ServerName = Get-Setting 'SERVER_NAME' $env:COMPUTERNAME }
function Get-Ver([string]$exe) {
  try { $o = [string]((& $exe --version 2>$null) -join ' ') } catch { return '' }
  if ($o -match '(\d+\.\d+\.\d+)') { return $Matches[1] }
  return ''
}
function Get-Tries([string]$k) { $f = Join-Path $StateDir ('tries_' + $k); if (Test-Path -LiteralPath $f) { return [int]([IO.File]::ReadAllText($f).Trim()) }; return 0 }
function Add-Try([string]$k) { [IO.File]::WriteAllText((Join-Path $StateDir ('tries_' + $k)), [string]((Get-Tries $k) + 1)) }

function Get-RcBusy($Processes = $null, [string[]]$RecentIds = $null) {
  # Why the remote-control server must not be disturbed now, or '' when it is idle.
  #   - a conversation under it has started something that still runs (any process other than claude.exe / conhost.exe)
  #   - it has conversations, and one was written to within IdleMinutes. Conversations that belong to other claude.exe
  #     processes (the desktop app) are left out by the ids on their command lines.
  if ($null -eq $Processes) { try { $Processes = @(Get-CimInstance Win32_Process -ErrorAction Stop) } catch { return 'process list failed' } }
  $st = Get-RcServerState $ServerProcessName @($Processes | Where-Object { $_.Name -eq $ServerProcessName })
  if ($st.State -eq 'none') { return '' }
  if ($st.State -ne 'running') { return ('cannot tell whether a server runs: ' + $st.Why) }
  $seen = @{}; $todo = New-Object Collections.Queue; $under = @()
  foreach ($s in $st.Pids) { $seen[[int]$s] = $true; $todo.Enqueue([int]$s) }
  while ($todo.Count -gt 0) {
    $x = $todo.Dequeue(); $parent = $Processes | Where-Object { [int]$_.ProcessId -eq $x } | Select-Object -First 1
    foreach ($c in @($Processes | Where-Object { [int]$_.ParentProcessId -eq $x })) {
      if ($seen[[int]$c.ProcessId]) { continue }
      if ($parent -and $c.CreationDate -lt $parent.CreationDate) { continue }   # a reused process id
      $seen[[int]$c.ProcessId] = $true; $under += $c; $todo.Enqueue([int]$c.ProcessId)
    }
  }
  $work = @($under | Where-Object { $_.Name -ne $ServerProcessName -and $_.Name -ne 'conhost.exe' })
  if ($work.Count -gt 0) { return ('a conversation is running ' + $work[0].Name) }
  if (@($under | Where-Object { $_.Name -eq $ServerProcessName }).Count -eq 0) { return '' }
  $others = @($Processes | Where-Object { $_.Name -eq $ServerProcessName -and -not $seen[[int]$_.ProcessId] } | ForEach-Object { [string]$_.CommandLine }) -join ' '
  if ($null -eq $RecentIds) {
    $since = (Get-Date).AddMinutes(-$IdleMinutes)
    $RecentIds = @(Get-ChildItem -Path $ProjectsDir -Filter *.jsonl -Recurse -Depth 1 -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $since } | ForEach-Object { $_.BaseName })
  }
  foreach ($id in $RecentIds) { if (-not $others.Contains($id)) { return ('a conversation was used within ' + $IdleMinutes + ' minutes') } }
  return ''
}

function Test-Claude([string]$exe) {
  Push-Location $env:USERPROFILE
  try { $o = ('' | & $exe -p 'Reply with exactly: OK-42' --model haiku --no-session-persistence 2>$null) -join ' ' } catch { $o = '' } finally { Pop-Location }
  return $o.Contains('OK-42')
}
function Update-Claude {
  $old = Get-Ver $ClaudeExe
  $latest = $LatestClaude
  if (-not $latest) { try { $latest = [string](Invoke-RestMethod -UseBasicParsing -TimeoutSec 30 'https://registry.npmjs.org/-/package/@anthropic-ai/claude-code/dist-tags').latest } catch { $latest = '' } }
  if ($old -notmatch '^\d+\.\d+\.\d+$' -or $latest -notmatch '^\d+\.\d+\.\d+$') { Log ('claude: cannot read the versions (now ' + $old + ')'); $script:Rc = 1; return }
  if ([version]$latest -le [version]$old) { Log ('claude: ' + $old + ' is the latest'); return }
  if ((Get-Tries ('claude_' + $latest)) -ge $MaxTries) { Log ('claude: ' + $latest + ' failed ' + $MaxTries + ' times, skipped; stays ' + $old); return }
  # The keepalive restarts its server about two minutes after the CLI file changes, so do not update while it is in use.
  $busy = Get-RcBusy
  if ($busy) { Log ('claude: ' + $latest + ' is there, but ' + $ServerName + ' is in use (' + $busy + '); next night'); return }
  $keep = Join-Path $VersionsDir $old
  if (-not (Test-Path -LiteralPath $keep -PathType Leaf)) {
    $keep = Join-Path $StateDir 'claude_previous.exe'
    try { Copy-Item -LiteralPath $ClaudeExe -Destination $keep -Force -ErrorAction Stop } catch { Log 'claude: cannot keep a copy of the current version; not updated'; $script:Rc = 1; return }
  }
  $stamp = (Get-Item -LiteralPath $ClaudeExe).LastWriteTimeUtc
  $null = '' | & $ClaudeExe update 2>$null
  $new = Get-Ver $ClaudeExe
  if ($new -eq $old) { Add-Try ('claude_' + $latest); Log ('claude: the update did not change the version; stays ' + $old); $script:Rc = 1; return }
  if ($new -and (Test-Claude $ClaudeExe)) { Log ('claude: ' + $old + ' -> ' + $new); return }
  $script:Rc = 1
  try {
    if (Test-Path -LiteralPath $ClaudeExe) { Move-Item -LiteralPath $ClaudeExe -Destination ($ClaudeExe + '.bad.' + (Get-Date).Ticks) -Force -ErrorAction Stop }
    Copy-Item -LiteralPath $keep -Destination $ClaudeExe -Force -ErrorAction Stop
    (Get-Item -LiteralPath $ClaudeExe).LastWriteTimeUtc = $stamp   # the same stamp as before: the keepalive sees no change
  } catch { Log ('claude: ' + $new + ' does not work and putting back ' + $old + ' failed'); return }
  Get-ChildItem -Path ($ClaudeExe + '.bad.*') -ErrorAction SilentlyContinue | Remove-Item -Force -Confirm:$false -ErrorAction SilentlyContinue
  if (Test-Claude $ClaudeExe) { Add-Try ('claude_' + $latest); Log ('claude: ' + $new + ' failed the conversation check; back to ' + (Get-Ver $ClaudeExe)) }
  else { Log ('claude: the previous version fails the check too (usage limit or network?); back to ' + (Get-Ver $ClaudeExe) + ', again next night') }
}

function Restart-StaleServer {
  # A server older than the CLI file runs the old version. The keepalive replaces the ones it started by itself;
  # this is for a server that it did not start. It is ended only when idle and only when the keepalive is there to start a new one.
  $all = @(Get-CimInstance Win32_Process -Filter ("Name='" + $ServerProcessName + "'"))
  $st = Get-RcServerState $ServerProcessName $all
  if ($st.State -ne 'running') { return }
  $file = (Get-Item -LiteralPath $ClaudeExe).LastWriteTime
  $stale = @($all | Where-Object { $st.Pids -contains $_.ProcessId -and $_.CreationDate -lt $file -and $_.ExecutablePath -eq $ClaudeExe -and ([string]$_.CommandLine).Contains('--name ' + $ServerName + ' ') })
  if ($stale.Count -eq 0) { return }
  $t = Get-ScheduledTask -TaskName $KeepaliveTask -ErrorAction SilentlyContinue
  if (-not $t -or $t.State -ne 'Running') { Log ($ServerName + ': runs an old version, but the keepalive task is not running; left alone'); return }
  $busy = Get-RcBusy
  if ($busy) { Log ($ServerName + ': runs an old version, in use (' + $busy + '); next night'); return }
  foreach ($p in $stale) { & "$env:SystemRoot\System32\taskkill.exe" /PID $p.ProcessId /T /F > $null 2>&1 }
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt $RestartWaitSec) {
    Start-Sleep -Seconds 5
    $n = Get-RcServerState $ServerProcessName
    if ($n.State -eq 'running' -and -not ($stale | Where-Object { $n.Pids -contains $_.ProcessId })) { Log ($ServerName + ': restarted with ' + (Get-Ver $ClaudeExe)); return }
  }
  Log ($ServerName + ': ended the old one, but no new one within ' + $RestartWaitSec + 's (see ClaudeRemote\keepalive.log)'); $script:Rc = 1
}

function Invoke-CodexCheck([string[]]$a) {
  # last line of codex_check.sh, one of: PASS <new> <old> | CURRENT <v> | SKIP <why> | FAIL <why> | OK <v> | BAD <why>
  $p = '/mnt/' + $CodexCheck.Substring(0, 1).ToLower() + $CodexCheck.Substring(2).Replace('\', '/')
  $o = @(& wsl.exe -d $Distro --cd / -- bash $p @a 2>$null | Where-Object { $_ })
  if ($o.Count -eq 0) { return 'SKIP no answer from WSL' }
  return ([string]$o[-1]).Trim()
}
function Install-CodexAsRoot([string]$v) {
  if ($v -notmatch '\A[0-9]+\.[0-9]+\.[0-9]+\z') { return $false }
  & wsl.exe -d $Distro -u root --cd / -- npm install -g --no-fund --no-audit ('@openai/codex@' + $v) > $null 2>&1
  return ($LASTEXITCODE -eq 0)
}
function Update-Codex {
  $r = Invoke-CodexCheck @('check')
  if ($r -match '^CURRENT (\S+)$') { Log ('codex: ' + $Matches[1] + ' is the latest'); return }
  if ($r -notmatch '^PASS (\d+\.\d+\.\d+) (\d+\.\d+\.\d+)$') { Log ('codex: ' + $r); if ($r -like 'FAIL*') { $script:Rc = 1 }; return }
  $new = $Matches[1]; $old = $Matches[2]
  if ((Get-Setting 'CODEX_ROOT_INSTALL' 'off') -ne 'on') { Log ('codex: ' + $new + ' passed the tests; not installed because CODEX_ROOT_INSTALL is off (stays ' + $old + ')'); return }
  $r = Invoke-CodexCheck @('idle')
  if ($r -notlike 'OK*') { Log ('codex: ' + $new + ' passed, but ' + $r + '; next night'); return }
  $ok = Install-CodexAsRoot $new
  $r = Invoke-CodexCheck @('verify', $new)
  if ($ok -and $r -like 'OK*') { Log ('codex: ' + $old + ' -> ' + $new); return }
  $script:Rc = 1
  $back = Install-CodexAsRoot $old
  Log ('codex: ' + $new + ' is not right after the install (' + $r + '); put back ' + $old + ': ' + (Invoke-CodexCheck @('verify', $old)))
}

if ($LibOnly) { return }
New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
# The task starts without them; a run from inside a Claude session would hand its own session to the CLI.
foreach ($e in @(Get-ChildItem env:)) { if ($e.Name -match '^(CLAUDE|ANTHROPIC)' -or $e.Name -eq 'DISABLE_AUTOUPDATER') { [Environment]::SetEnvironmentVariable($e.Name, $null, 'Process') } }
$created = $false
$mutex = New-Object Threading.Mutex($true, 'Local\CliAutoUpdate', [ref]$created)
if (-not $created) { Log 'another run is active; exit'; exit 0 }
foreach ($p in $Parts) {
  switch ($p) { 'claude' { Update-Claude } 'rc' { Restart-StaleServer } 'codex' { Update-Codex } default { Log ('unknown part ' + $p) } }
}
exit $script:Rc
