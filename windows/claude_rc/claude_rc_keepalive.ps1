# claude_rc_keepalive.ps1 - keep `claude remote-control` running for one folder.
# Started at logon by the task "Claude Remote Control" through claude-rc.vbs (see register_task.ps1).
# Needs claude_rc_common.ps1 in the same folder. ASCII only: Windows PowerShell 5.1 reads a BOM-less script as ANSI.
# Settings: parameters, or claude_rc.conf next to this script (lines WorkDir=..., Name=..., Capacity=..., ClaudeExe=..., LogDir=...).
# A parameter given on the command line wins over the file. register_task.ps1 -WorkDir/-Name/-Capacity writes the file.
#
# Rules kept by this script:
#   - the permission mode is always "default" (not a parameter)
#   - nothing the server prints is stored: stdout and stderr both go to NUL (they can contain connection URLs).
#     The log holds only times, starts, exit codes and durations.
#   - after FastFailLimit quick failures in a row, `claude auth status` is run once. Its output is read in memory only;
#     the log gets one word (loggedIn=true|false|unknown) and its exit code, never the text (it can contain the account).
#   - CLAUDE* / ANTHROPIC* environment variables are removed, so the server always uses the default account folder
#   - one keepalive per server program in this logon session (a "Local\" mutex: this PC has one interactive user,
#     and only that session sees the mapped drive), and it never starts a server while another
#     `claude.exe remote-control` (or `rc`) is running, or while it cannot tell whether one is running.
#     A server started by hand in the short gap between that check and the start is not excluded here;
#     the CLI itself refuses a second server for the same folder.
[CmdletBinding()]
param(
  [string]$ClaudeExe = (Join-Path $env:USERPROFILE '.local\bin\claude.exe'),
  [string]$WorkDir = $env:USERPROFILE,
  [string]$LogDir = (Join-Path $env:USERPROFILE 'ClaudeRemote'),
  [string]$Name = $env:COMPUTERNAME,
  [int]$Capacity = 4,
  [string]$ServerProcessName = 'claude.exe',
  [double]$WaitDriveSec = 5,
  [int]$WaitDriveTries = 24,
  [double]$RetryDriveSec = 300,
  [double]$RestartDelaySec = 60,
  [double]$FastFailSec = 30,
  [int]$FastFailLimit = 5,
  [double]$BackoffSec = 600,
  [double]$BusyPollSec = 60,
  [double]$UpdatePollSec = 60,
  [double]$UpdateSettleSec = 120,
  [double]$AuthTimeoutSec = 20,
  [int]$MaxLoops = 0
)
# UpdatePollSec / UpdateSettleSec: while the server this keepalive started runs, the CLI file is looked at every
# UpdatePollSec. When its time stamp or size has changed (the CLI was updated) and stayed the same for UpdateSettleSec,
# that server (the cmd.exe started here and everything under it) is ended, and the loop below starts the new version.
# An update can leave the old server running but no longer listed; without this it was never restarted.
# A server that this keepalive did not start is never ended.
# MaxLoops is for tests only: stop after this many passes of the main loop (0 = never stop).

$ConfFile = Join-Path $PSScriptRoot 'claude_rc.conf'
if (Test-Path -LiteralPath $ConfFile -PathType Leaf) {
  foreach ($line in [IO.File]::ReadAllLines($ConfFile)) {
    if ($line -match '^\s*(WorkDir|Name|Capacity|ClaudeExe|LogDir)\s*=\s*(.*?)\s*$') {
      $k = $Matches[1]; $v = $Matches[2]
      if ($PSBoundParameters.ContainsKey($k)) { continue }
      if ($k -eq 'Capacity') { if ($v -match '^\d{1,3}$') { $Capacity = [int]$v } else { $Capacity = -1 } }
      else { Set-Variable -Name $k -Value $v }
    }
  }
}

function Fail([string]$m) { [Console]::Error.WriteLine('[claude_rc_keepalive] STOP: ' + $m); exit 64 }
function BadSec([double]$v) { return ([double]::IsNaN($v) -or [double]::IsInfinity($v) -or $v -lt 0.05 -or $v -gt 86400) }

if ($Name -notmatch '\A[A-Za-z0-9_-]{1,40}\z') { Fail 'Name must be 1-40 characters of A-Z a-z 0-9 _ -' }
if ($Capacity -lt 1 -or $Capacity -gt 32) { Fail 'Capacity must be 1-32' }
if ($ServerProcessName -notmatch '\A[A-Za-z0-9_.-]{1,60}\z') { Fail 'bad ServerProcessName' }
foreach ($v in @($ClaudeExe, $WorkDir, $LogDir)) {
  if (-not $v -or $v -match '[%"&^|<>!\x00-\x1F]') { Fail 'a path is empty or contains a character that cmd.exe would interpret' }
}
foreach ($v in @($WaitDriveSec, $RetryDriveSec, $RestartDelaySec, $FastFailSec, $BackoffSec, $BusyPollSec, $UpdatePollSec, $UpdateSettleSec, $AuthTimeoutSec)) {
  if (BadSec $v) { Fail 'a wait time must be between 0.05 and 86400 seconds' }
}
if ($WaitDriveTries -lt 1 -or $WaitDriveTries -gt 100000) { Fail 'WaitDriveTries must be 1-100000' }
if ($FastFailLimit -lt 1 -or $FastFailLimit -gt 1000) { Fail 'FastFailLimit must be 1-1000' }
if ($MaxLoops -lt 0 -or $MaxLoops -gt 1000000) { Fail 'MaxLoops must be 0-1000000' }

$Common = Join-Path $PSScriptRoot 'claude_rc_common.ps1'
if (-not (Test-Path -LiteralPath $Common -PathType Leaf)) { Fail 'claude_rc_common.ps1 is missing next to this script' }
. $Common

New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$Log = Join-Path $LogDir 'keepalive.log'
$Utf8 = New-Object Text.UTF8Encoding($false)
$Inv = [Globalization.CultureInfo]::InvariantCulture

function Log([string]$m) {
  try {
    if ((Test-Path -LiteralPath $Log) -and ((Get-Item -LiteralPath $Log).Length -gt 1MB)) {
      Move-Item -LiteralPath $Log -Destination ($Log + '.1') -Force
    }
    [IO.File]::AppendAllText($Log, ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + ' ' + $m + "`n"), $Utf8)
  } catch { }
}
function Nap([double]$s) { Start-Sleep -Milliseconds ([int]($s * 1000)) }
function ExeStamp {
  # time stamp and size of the CLI file, or $null while it cannot be read (in the middle of an update)
  try { $i = Get-Item -LiteralPath $ClaudeExe -ErrorAction Stop; return ([string]$i.LastWriteTimeUtc.Ticks + ':' + [string]$i.Length) }
  catch { return $null }
}
function AuthWord {
  # Runs `claude auth status` once and returns 'loggedIn=<true|false|unknown> rc=<n>'. The text it prints is kept
  # in memory only and dropped here. JSON "loggedIn": true/false is used first, then the plain words; anything else is unknown.
  try {
    $si = New-Object Diagnostics.ProcessStartInfo
    $si.FileName = $env:ComSpec
    $si.Arguments = '/d /c ""{0}" auth status"' -f $ClaudeExe
    $si.WorkingDirectory = $LogDir
    $si.UseShellExecute = $false
    $si.CreateNoWindow = $true
    $si.RedirectStandardOutput = $true
    $si.RedirectStandardError = $true
    $ap = [Diagnostics.Process]::Start($si)
    $o = $ap.StandardOutput.ReadToEndAsync()
    $e = $ap.StandardError.ReadToEndAsync()
    if (-not $ap.WaitForExit([int]($AuthTimeoutSec * 1000))) {
      & "$env:SystemRoot\System32\taskkill.exe" /PID $ap.Id /T /F > $null 2>&1
      return 'loggedIn=unknown rc=timeout'
    }
    $ap.WaitForExit()
    $text = [string]$o.Result + "`n" + [string]$e.Result
    $rc = [string]$ap.ExitCode
    $o = $null; $e = $null
    $w = 'unknown'
    $m = [regex]::Match($text, '"loggedIn"\s*:\s*(true|false)')
    if ($m.Success) { $w = $m.Groups[1].Value }
    elseif ($text -match '(?i)not logged in|must be logged in|logged out') { $w = 'false' }
    elseif ($text -match '(?i)\blogged in\b') { $w = 'true' }
    $text = $null
    return ('loggedIn=' + $w + ' rc=' + $rc)
  } catch { return 'loggedIn=unknown rc=start_failed' }
}

# One keepalive per server program, whatever its name, folder or log folder.
$created = $false
$mutex = New-Object Threading.Mutex($true, ('Local\ClaudeRcKeepalive_' + $ServerProcessName.ToLowerInvariant()), [ref]$created)
if (-not $created) { Log ('another keepalive for ' + $ServerProcessName + ' is already running; exit (name=' + $Name + ')'); exit 0 }

foreach ($e in @(Get-ChildItem env:)) {
  if ($e.Name -match '^(CLAUDE|ANTHROPIC)') { [Environment]::SetEnvironmentVariable($e.Name, $null, 'Process') }
}

Log ('keepalive start pid=' + $PID + ' name=' + $Name + ' workdir=' + $WorkDir + ' capacity=' + $Capacity)
$fast = 0
$loops = 0
$lastState = ''
$sameFor = 0

while ($true) {
  $loops++
  if ($MaxLoops -gt 0 -and $loops -gt $MaxLoops) { Log 'max loops reached; exit'; break }

  # 1. The folder (a network drive right after logon) and the CLI must be there.
  $seen = $false
  for ($i = 0; $i -lt $WaitDriveTries; $i++) {
    if (Test-Path -LiteralPath $WorkDir -PathType Container) { $seen = $true; break }
    Nap $WaitDriveSec
  }
  if (-not $seen) { Log ('workdir not available: ' + $WorkDir + '; retry later'); Nap $RetryDriveSec; continue }
  if (-not (Test-Path -LiteralPath $ClaudeExe -PathType Leaf)) { Log ('claude not found: ' + $ClaudeExe + '; retry later'); Nap $RetryDriveSec; continue }

  # 2. Never run two servers. If one is there (started by hand, or left by an earlier keepalive), or if that
  #    cannot be checked, wait and look again. Each state is logged once.
  $st = Get-RcServerState $ServerProcessName
  if ($st.State -ne 'none') {
    $key = $st.State + ':' + ($st.Pids -join ',')
    $sameFor++
    if ($key -ne $lastState -or $sameFor -ge 60) {   # log a state once, and again every 60 looks while it lasts
      if ($st.State -eq 'running') { Log ('a remote-control server is already running (pid ' + ($st.Pids -join ',') + '); waiting') }
      else { Log ('cannot tell whether a server is running (' + $st.Why + '; pid ' + ($st.Pids -join ',') + '); not starting, waiting') }
      $lastState = $key
      $sameFor = 0
    }
    Nap $BusyPollSec
    continue
  }
  $lastState = ''
  $sameFor = 0

  # 3. Run the server through cmd.exe so that everything it prints goes to NUL. The console is hidden, as tested in stage 1.
  $arg = '/d /c ""{0}" remote-control --name {1} --spawn same-dir --capacity {2} --permission-mode default > NUL 2>&1"' -f $ClaudeExe, $Name, $Capacity
  $stamp = ExeStamp
  $sw = [Diagnostics.Stopwatch]::StartNew()
  try {
    $p = Start-Process -FilePath $env:ComSpec -ArgumentList $arg -WorkingDirectory $WorkDir -WindowStyle Hidden -PassThru -ErrorAction Stop
    $null = $p.Handle   # without this, ExitCode stays empty in Windows PowerShell 5.1
  } catch {
    Log 'start failed (cmd.exe could not be started)'
    Nap $RestartDelaySec
    continue
  }
  Log ('server started (cmd pid=' + $p.Id + ')')
  # Wait for the server, looking at the CLI file meanwhile (see UpdatePollSec above).
  $updated = $false
  $pending = $null
  $pendingSw = $null
  while (-not $p.WaitForExit([int]($UpdatePollSec * 1000))) {
    $now = ExeStamp
    if ($null -eq $stamp) { $stamp = $now; continue }   # unreadable at start: take the first readable one as the base
    if ($null -eq $now -or $now -eq $stamp) { $pending = $null; continue }
    if ($now -ne $pending) { $pending = $now; $pendingSw = [Diagnostics.Stopwatch]::StartNew(); continue }
    if ($pendingSw.Elapsed.TotalSeconds -lt $UpdateSettleSec) { continue }
    Log ('claude updated (file changed while the server ran); ending the server started here (cmd pid=' + $p.Id + ')')
    $updated = $true
    & "$env:SystemRoot\System32\taskkill.exe" /PID $p.Id /T /F > $null 2>&1
    if (-not $p.WaitForExit(30000)) { Log 'the server did not end within 30s; waiting for it' ; $p.WaitForExit() }
    break
  }
  $sec = $sw.Elapsed.TotalSeconds
  Log ('server ended rc=' + $p.ExitCode + ' after ' + $sec.ToString('0.0', $Inv) + 's')
  if ($updated) { $fast = 0; Nap $RestartDelaySec; continue }

  # 4. Restart. A run shorter than FastFailSec counts as a quick failure; several in a row mean a longer wait.
  #    (The "already served" refusal seen right after a stop ends by itself after about 80 s, so it does not count.)
  if ($sec -lt $FastFailSec) { $fast++ } else { $fast = 0 }
  if ($fast -ge $FastFailLimit) {
    Log ('ended quickly ' + $fast + ' times in a row; waiting ' + $BackoffSec.ToString($Inv) + 's')
    Log ('auth status: ' + (AuthWord))
    $fast = 0
    Nap $BackoffSec
  } else {
    Nap $RestartDelaySec
  }
}
