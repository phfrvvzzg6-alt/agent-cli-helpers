# test_keepalive.ps1 - tests for claude_rc_keepalive.ps1, claude_rc_common.ps1 and register_task.ps1 (-CopyOnly). ASCII only.
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File .\test\test_keepalive.ps1   (from the claude_rc folder)
# It uses a fake "claude" (a .cmd file) and fake process names, never the real ones. Nothing is registered.
# Work files go under %TEMP% in a folder whose name contains a space (to exercise quoting).
$ErrorActionPreference = 'Stop'
$Tool = Split-Path -Parent $PSScriptRoot
$Keep = Join-Path $Tool 'claude_rc_keepalive.ps1'
$Reg = Join-Path $Tool 'register_task.ps1'
. (Join-Path $Tool 'claude_rc_common.ps1')
$Root = Join-Path $env:TEMP ('claude rc test_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $Root | Out-Null
$script:ok = 0; $script:ng = 0
function Check([string]$name, [bool]$cond, [string]$detail = '') {
  if ($cond) { $script:ok++; 'ok   ' + $name } else { $script:ng++; 'NG   ' + $name + '  ' + $detail }
}
function QArg([string]$s) {
  # Quote one argument by the C runtime rules: backslashes before a quote and before the closing quote are doubled.
  if ($s -ne '' -and $s -notmatch '[\s"]') { return $s }
  $r = [regex]::Replace($s, '(\\*)"', { param($m) ($m.Groups[1].Value * 2) + '\"' })
  $r = [regex]::Replace($r, '(\\+)$', { param($m) $m.Groups[1].Value * 2 })
  return '"' + $r + '"'
}
function QA([string[]]$a) {
  # Start-Process joins the list with spaces and does not quote: quote every element that needs it.
  ($a | ForEach-Object { QArg $_ }) -join ' '
}
$FakeBody = @'
@echo off
if "%1"=="auth" goto auth
echo %*>> "%FAKE_DIR%\calls.txt"
echo %CD%>> "%FAKE_DIR%\cwd.txt"
if defined CLAUDE_X echo leak_CLAUDE_X>> "%FAKE_DIR%\env.txt"
if defined ANTHROPIC_X echo leak_ANTHROPIC_X>> "%FAKE_DIR%\env.txt"
echo out https://example.invalid/stdout-secret
echo err https://example.invalid/stderr-secret 1>&2
set MODE=exit
if exist "%FAKE_DIR%\mode.txt" set /p MODE=<"%FAKE_DIR%\mode.txt"
if "%MODE%"=="sleep" ping -n 4 127.0.0.1 >NUL
if "%MODE%"=="long" ping -n 12 127.0.0.1 >NUL
exit /b 1
:auth
echo %*>> "%FAKE_DIR%\auth_calls.txt"
set AUTH=none
if exist "%FAKE_DIR%\auth.txt" set /p AUTH=<"%FAKE_DIR%\auth.txt"
if "%AUTH%"=="out" goto authout
if "%AUTH%"=="in" goto authin
if "%AUTH%"=="hang" ping -n 30 127.0.0.1 >NUL
echo something else secret@example.invalid
exit /b 0
:authout
echo {"loggedIn": false, "email": "secret@example.invalid"}
exit /b 1
:authin
echo {"loggedIn": true, "email": "secret@example.invalid"}
exit /b 0
'@
function NewCase([string]$n) {
  $d = Join-Path $Root $n
  New-Item -ItemType Directory -Force -Path $d, (Join-Path $d 'work'), (Join-Path $d 'fake') | Out-Null
  [IO.File]::WriteAllText((Join-Path $d 'fake\claude.cmd'), ($FakeBody -replace "`r?`n", "`r`n"), [Text.Encoding]::ASCII)
  $env:FAKE_DIR = Join-Path $d 'fake'
  return $d
}
function KeepArgs([string]$d, [string[]]$more, [string]$server = 'no_such_server_xyz.exe') {
  @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Keep, '-ClaudeExe', (Join-Path $d 'fake\claude.cmd'), '-WorkDir', (Join-Path $d 'work'),
    '-LogDir', (Join-Path $d 'log'), '-ServerProcessName', $server, '-RestartDelaySec', '0.1', '-BackoffSec', '0.3',
    '-WaitDriveSec', '0.1', '-RetryDriveSec', '0.1', '-BusyPollSec', '0.2') + $more
}
function StartKeep([string]$d, [string[]]$more, [string]$server = 'no_such_server_xyz.exe') {
  $p = Start-Process -FilePath 'powershell.exe' -ArgumentList (QA (KeepArgs $d $more $server)) -WindowStyle Hidden -PassThru
  $null = $p.Handle
  return $p
}
function RunKeep([string]$d, [string[]]$more, [string]$server = 'no_such_server_xyz.exe') {
  $p = StartKeep $d $more $server
  if (-not $p.WaitForExit(90000)) { Stop-Process -Id $p.Id -Force -Confirm:$false; return -999 }
  return $p.ExitCode
}
function Lines([string]$f) { if (Test-Path -LiteralPath $f) { @(Get-Content -LiteralPath $f) } else { @() } }
function LogText([string]$d) { $f = Join-Path $d 'log\keepalive.log'; if (Test-Path -LiteralPath $f) { [IO.File]::ReadAllText($f) } else { '' } }
function Calls([string]$d) { (Lines (Join-Path $d 'fake\calls.txt')).Count }

# ---- U: helpers in claude_rc_common.ps1 (no processes)
$a = Split-CommandLine '"C:\a b\claude.exe" remote-control --name X '
Check 'u1 split quoted program and arguments' (($a.Count -eq 4) -and ($a[0] -eq 'C:\a b\claude.exe') -and ($a[3] -eq 'X')) ($a -join '|')
$a = Split-CommandLine 'a "b \"c\" d" e'
Check 'u1 split backslash-quote' (($a.Count -eq 3) -and ($a[1] -eq 'b "c" d')) ($a -join '|')
$a = Split-CommandLine 'p "C:\dir\\" x "" y'
Check 'u1 split trailing backslashes and empty argument' (($a.Count -eq 5) -and ($a[1] -eq 'C:\dir\') -and ($a[3] -eq '')) ($a -join '|')
# the result table in Microsoft's "Parsing C command-line arguments" (program name added in front)
$doc = @(
  @('p "abc" d e', 'abc|d|e'), @('p a\\b d"e f"g h', 'a\\b|de fg|h'), @('p a\\\"b c d', 'a\"b|c|d'),
  @('p a\\\\"b c" d e', 'a\\b c|d|e'), @('p a"b"" c d', 'ab" c d')
)
$bad = @($doc | Where-Object { (((Split-CommandLine $_[0]) | Select-Object -Skip 1) -join '|') -ne $_[1] } | ForEach-Object { $_[0] })
Check 'u1 split matches the documented C runtime results' ($bad.Count -eq 0) ($bad -join ' || ')
$a = Split-CommandLine 'p a"b"" c d' -Legacy
Check 'u1 legacy rule: quoting goes off after a doubled quote' ((($a | Select-Object -Skip 1) -join '|') -eq 'ab"|c|d') ($a -join '|')
$a = Split-CommandLine 'claude.exe "r""c" "a""" b'
Check 'u1 split doubled quote inside quotes is a literal quote' (($a.Count -eq 4) -and ($a[1] -eq 'r"c') -and ($a[2] -eq 'a"') -and ($a[3] -eq 'b')) ($a -join '|')
$a = Split-CommandLine '"C:\p q\claude.exe"rest remote-control' -Legacy
Check 'u1 legacy rule: the program name ends at its closing quote' (($a.Count -eq 3) -and ($a[0] -eq 'C:\p q\claude.exe') -and ($a[1] -eq 'rest')) ($a -join '|')
$a = Split-CommandLine '"C:\p q\claude.exe"rest remote-control'
Check 'u1 C runtime rule: the program name runs to the first space outside quotes' (($a.Count -eq 2) -and ($a[0] -eq 'C:\p q\claude.exerest')) ($a -join '|')
$a = Split-CommandLine 'C:\"Program Files"\Claude\claude.exe remote-control --name A'
Check 'u1 C runtime rule: quotes in the middle of the program name' (($a.Count -eq 4) -and ($a[0] -eq 'C:\Program Files\Claude\claude.exe') -and ($a[1] -eq 'remote-control')) ($a -join '|')
# u1b: the splitter agrees with what a real program receives (cmd.exe echoes nothing useful, so ask powershell.exe itself)
$probe = Join-Path $Root 'probe.ps1'
[IO.File]::WriteAllText($probe, '$args | ForEach-Object { "[" + $_ + "]" }', [Text.Encoding]::ASCII)
$tail = '"b \"c\" d" e\\ "f g\\" "h""i" ""'
$probeOut = Join-Path $Root 'probe_out.txt'
# Start-Process hands the argument string over unchanged (calling a program with & would re-quote it)
$pp = Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + $probe + '" ' + $tail) -WindowStyle Hidden -RedirectStandardOutput $probeOut -PassThru
$null = $pp.WaitForExit(60000)
$got = (Lines $probeOut) -join ''
$mine = ((Split-CommandLine ('x ' + $tail) -Legacy) | Select-Object -Skip 1 | ForEach-Object { '[' + $_ + ']' }) -join ''
Check 'u1b legacy splitter agrees with a real program (powershell.exe -File) on a tricky line' (($got -ne '') -and ($got -eq $mine)) ("real=$got mine=$mine")

$server = @('claude.exe remote-control', '"C:\x y\claude.exe" "remote-control" --name X', 'claude.exe rc --name X', 'claude remote-control --name A', 'C:\U\.local\bin\CLAUDE.EXE remote-control --name A')
$unsure = @('claude.exe --verbose remote-control', 'claude.exe --append-system-prompt rc', 'claude.exe -p rc', 'claude.exe --debug-file x "remote-control" --name A')
$other = @('claude.exe --remote-control X', 'claude.exe "Explain claude.exe remote-control usage"', 'claude.exe --output-format stream-json --verbose',
  'claude.exe -- remote-control', 'claude.exe', 'claude.exe remote-controls', 'claude.exe RC', 'claude.exe "r""c"', 'claude.exe --x -- rc')
$unsure += 'claude.exe "x"" rc"'   # the two splitting rules disagree here (one argument, or a separate rc)
$unsure += 'C:\"Program Files"\Claude\claude.exe remote-control'   # a server by one rule, not by the other: must not count as "no server"
$unsure += '"C:\p q\claude.exe"rest remote-control'
$bad = @($server | Where-Object { (Get-RcCommandLineKind $_) -ne 'server' })
Check 'u2 server command lines (first argument; rc alias; quoted; program written without .exe)' ($bad.Count -eq 0) ($bad -join ' || ')
$bad = @($unsure | Where-Object { (Get-RcCommandLineKind $_) -ne 'unsure' })
Check 'u2 the word after options, or a line the two rules split differently, is "unsure"' ($bad.Count -eq 0) ($bad -join ' || ')
$bad = @($other | Where-Object { (Get-RcCommandLineKind $_) -ne 'other' })
Check 'u2 other command lines are not taken for a server' ($bad.Count -eq 0) ($bad -join ' || ')
$oursForm = '"C:\Users\u\.local\bin\claude.exe" remote-control --name MYPC-D --spawn same-dir --capacity 4 --permission-mode default '
function FakeProc([int]$id, $cmd) { [pscustomobject]@{ ProcessId = $id; CommandLine = $cmd } }
$st = Get-RcServerState 'claude.exe' @()
Check 'u3 state none' ($st.State -eq 'none')
$st = Get-RcServerState 'claude.exe' @((FakeProc 1 'claude.exe --output-format x'), (FakeProc 2 '"C:\b\claude.exe" rc'), (FakeProc 5 $oursForm))
Check 'u3 state running with pids' (($st.State -eq 'running') -and (($st.Pids -join ',') -eq '2,5'))
$st = Get-RcServerState 'claude.exe' @((FakeProc 1 'claude.exe --output-format x'), (FakeProc 3 $null))
Check 'u3 unreadable command line -> unknown (must not start)' (($st.State -eq 'unknown') -and (($st.Pids -join ',') -eq '3'))
$st = Get-RcServerState 'claude.exe' @((FakeProc 6 'claude.exe --append-system-prompt rc'))
Check 'u3 unsure arguments -> unknown' (($st.State -eq 'unknown') -and (($st.Pids -join ',') -eq '6'))
$st = Get-RcServerState 'claude.exe' @((FakeProc 7 'C:\"Program Files"\Claude\claude.exe remote-control'))
Check 'u3 a server by only one splitting rule -> unknown (must not start)' (($st.State -eq 'unknown') -and (($st.Pids -join ',') -eq '7'))
$st = Get-RcServerState 'claude.exe' @((FakeProc 3 $null), (FakeProc 4 'claude.exe remote-control'))
Check 'u3 running wins over unreadable' ($st.State -eq 'running')
$kp = 'C:\Users\u\ClaudeRemote\claude_rc_keepalive.ps1'
Check 'u4 keepalive command line recognised' (Test-KeepaliveCommandLine ('powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + $kp.ToUpper() + '" -MaxLoops 1') $kp)
$notKeep = @(('powershell.exe -Command "Get-Content ' + $kp + '"'), 'powershell.exe -File D:\x\claude_rc_keepalive.ps1',
  ('powershell.exe -File C:\worker.ps1 -File "' + $kp + '"'), ('powershell.exe -NoProfile -Command x -File "' + $kp + '"'), ('powershell.exe -UnknownOption -File "' + $kp + '"'), 'powershell.exe -File')
$bad = @($notKeep | Where-Object { Test-KeepaliveCommandLine $_ $kp })
Check 'u4 readers, other folders, and a later "-File" that belongs to another script are not the keepalive' ($bad.Count -eq 0) ($bad -join ' || ')

# ---- T1-T4: restart, backoff, arguments, folder, nothing stored, environment
$env:CLAUDE_X = '1'; $env:ANTHROPIC_X = '1'
$d = NewCase 't1'
$rc = RunKeep $d @('-Name', 'T-1', '-Capacity', '2', '-MaxLoops', '4', '-FastFailLimit', '3')
$calls = Lines (Join-Path $d 'fake\calls.txt'); $log = LogText $d
Check 't1 exit code 0' ($rc -eq 0) "rc=$rc"
Check 't1 started 4 times' ($calls.Count -eq 4) ("calls=" + $calls.Count)
Check 't1 backoff after 3 quick failures' ($log -match 'ended quickly 3 times in a row')
Check 't2 exact arguments' (($calls.Count -gt 0) -and ($calls[0].Trim() -eq 'remote-control --name T-1 --spawn same-dir --capacity 2 --permission-mode default')) ("first=" + ($calls | Select-Object -First 1))
Check 't2 runs in the work folder (path with a space)' (((Lines (Join-Path $d 'fake\cwd.txt')) | Select-Object -First 1) -eq (Join-Path $d 'work'))
Check 't3 exit code and duration are logged' ($log -match 'server ended rc=1 after \d+\.\ds')
$stored = @(Get-ChildItem -LiteralPath (Join-Path $d 'log') -File -Recurse)
$leak = @($stored | Where-Object { [IO.File]::ReadAllText($_.FullName) -match 'secret|https?://|stderr' })
Check 't3 nothing printed by the server is stored (stdout, stderr, URLs)' (($leak.Count -eq 0) -and ($stored.Count -eq 1) -and ($stored[0].Name -eq 'keepalive.log')) (($stored | ForEach-Object { $_.Name }) -join ',')
Check 't4 CLAUDE*/ANTHROPIC* variables are not passed on' (-not (Test-Path -LiteralPath (Join-Path $d 'fake\env.txt')))
[Environment]::SetEnvironmentVariable('CLAUDE_X', $null, 'Process'); [Environment]::SetEnvironmentVariable('ANTHROPIC_X', $null, 'Process')

# ---- T5: work folder missing -> no start
$d = NewCase 't5'
[IO.Directory]::Delete((Join-Path $d 'work'))
$rc = RunKeep $d @('-Name', 'T-5', '-MaxLoops', '2', '-WaitDriveTries', '2')
Check 't5 no start while the folder is missing' ((Calls $d) -eq 0)
Check 't5 logged twice' (([regex]::Matches((LogText $d), 'workdir not available')).Count -eq 2)

# ---- T6: work folder appears later -> starts
$d = NewCase 't6'
[IO.Directory]::Delete((Join-Path $d 'work'))
$p = StartKeep $d @('-Name', 'T-6', '-MaxLoops', '1', '-WaitDriveTries', '100')
Start-Sleep -Milliseconds 1500
New-Item -ItemType Directory -Force -Path (Join-Path $d 'work') | Out-Null
$done = $p.WaitForExit(60000); if (-not $done) { Stop-Process -Id $p.Id -Force -Confirm:$false }
Check 't6 starts after the folder appears' ($done -and ((Calls $d) -eq 1))

# ---- T7/T8: an existing server blocks a start (also the rc alias); a "--remote-control" flag does not
$srv = Join-Path $Root 'fakesrv_rc.exe'
Copy-Item -LiteralPath $env:ComSpec -Destination $srv
foreach ($form in @('remote-control --name X', 'rc --name X', '--verbose "remote-control"')) {
  $s = Start-Process -FilePath $srv -ArgumentList $form -WindowStyle Hidden -PassThru
  Start-Sleep -Milliseconds 800
  $d = NewCase ('t7_' + [Math]::Abs($form.GetHashCode()))
  $rc = RunKeep $d @('-Name', 'T-7', '-MaxLoops', '3') 'fakesrv_rc.exe'
  Check ('t7 no start while a server runs: ' + $form) ((-not $s.HasExited) -and ((Calls $d) -eq 0)) ("calls=" + (Calls $d))
  $want = $(if ($form -like '--verbose*') { 'cannot tell whether a server is running \(arguments could be a server; pid ' + $s.Id + '\)' } else { 'already running \(pid ' + $s.Id + '\)' })
  Check ('t7 logged once: ' + $form) (([regex]::Matches((LogText $d), $want)).Count -eq 1) (LogText $d)
  if ($form -eq 'remote-control --name X') {
    $d2 = NewCase 't7c'
    $rc = RunKeep $d2 @('-Name', 'T-7c', '-MaxLoops', '3')
    Check 't7 control: a server of another program name does not block' ((Calls $d2) -eq 3)
  }
  Stop-Process -Id $s.Id -Force -Confirm:$false -ErrorAction SilentlyContinue
  $null = $s.WaitForExit(5000)
}
$s = Start-Process -FilePath $srv -ArgumentList '--remote-control X' -WindowStyle Hidden -PassThru
Start-Sleep -Milliseconds 800
$d = NewCase 't8'
$rc = RunKeep $d @('-Name', 'T-8', '-MaxLoops', '1') 'fakesrv_rc.exe'
Check 't8 "--remote-control" flag is not taken for a server' ((-not $s.HasExited) -and ((Calls $d) -eq 1))
Stop-Process -Id $s.Id -Force -Confirm:$false -ErrorAction SilentlyContinue

# ---- T9: only one keepalive per server program, even with another name and another log folder
$d = NewCase 't9'
[IO.File]::WriteAllText((Join-Path $d 'fake\mode.txt'), "sleep`r`n", [Text.Encoding]::ASCII)
$pa = StartKeep $d @('-Name', 'T-9', '-MaxLoops', '1') 'no_such_server_t9.exe'
Start-Sleep -Milliseconds 1500
$rcb = RunKeep $d @('-Name', 'T-9', '-MaxLoops', '1') 'no_such_server_t9.exe'
$dB = Join-Path $d 'logB'
$pc = Start-Process -FilePath 'powershell.exe' -ArgumentList (QA ((KeepArgs $d @('-Name', 'OTHER-NAME', '-MaxLoops', '1') 'NO_SUCH_SERVER_T9.EXE') | ForEach-Object { if ($_ -eq (Join-Path $d 'log')) { $dB } else { $_ } })) -WindowStyle Hidden -PassThru
$null = $pc.Handle; $null = $pc.WaitForExit(60000)
$null = $pa.WaitForExit(60000)
Check 't9 second keepalive exits 0' ($rcb -eq 0) "rc=$rcb"
Check 't9 another name / log folder / letter case is refused too' (($pc.ExitCode -eq 0) -and ([IO.File]::ReadAllText((Join-Path $dB 'keepalive.log')) -match 'another keepalive'))
Check 't9 only one server was started' ((Calls $d) -eq 1) ("calls=" + (Calls $d))
Check 't9 logged' ((LogText $d) -match 'another keepalive for no_such_server_t9.exe is already running')

# ---- T10: bad input is refused before anything is created
$d = NewCase 't10'
$cases = @(
  @('bad name (dot)', @('-Name', 'bad.name')), @('name with a space', @('-Name', 'bad name')), @('capacity 0', @('-Name', 'T-10', '-Capacity', '0')),
  @('BusyPollSec 0', @('-Name', 'T-10', '-BusyPollSec', '0')), @('RetryDriveSec 0', @('-Name', 'T-10', '-RetryDriveSec', '0')),
  @('WaitDriveTries 0', @('-Name', 'T-10', '-WaitDriveTries', '0')), @('FastFailLimit 0', @('-Name', 'T-10', '-FastFailLimit', '0')),
  @('server name with a quote-like character', @('-Name', 'T-10', '-ServerProcessName', 'a&b.exe'))
)
foreach ($c in $cases) {
  # replace a value that KeepArgs already passes, append the others (a parameter must not appear twice)
  $a = [Collections.ArrayList]@(KeepArgs $d @('-MaxLoops', '1'))
  for ($k = 0; $k -lt $c[1].Count; $k += 2) {
    $i = $a.IndexOf($c[1][$k])
    if ($i -ge 0) { $a[$i + 1] = $c[1][$k + 1] } else { [void]$a.Add($c[1][$k]); [void]$a.Add($c[1][$k + 1]) }
  }
  $p = Start-Process -FilePath 'powershell.exe' -ArgumentList (QA ([string[]]$a)) -WindowStyle Hidden -PassThru; $null = $p.Handle; $null = $p.WaitForExit(60000)
  Check ('t10 refused (64): ' + $c[0]) ($p.ExitCode -eq 64) ("rc=" + $p.ExitCode)
}
$a = KeepArgs $d @('-Name', 'T-10', '-MaxLoops', '1'); $i = [Array]::IndexOf($a, '-WorkDir'); $a[$i + 1] = (Join-Path $d 'wo&rk')
$p = Start-Process -FilePath 'powershell.exe' -ArgumentList (QA $a) -WindowStyle Hidden -PassThru; $null = $p.Handle; $null = $p.WaitForExit(60000)
Check 't10 refused (64): path with &' ($p.ExitCode -eq 64) ("rc=" + $p.ExitCode)
# a name that ends with a line feed (cannot be typed on a command line: call the script from -Command)
$cmd = "& '" + $Keep + "' -Name ('T-10' + [char]10) -ClaudeExe '" + (Join-Path $d 'fake\claude.cmd') + "' -WorkDir '" + (Join-Path $d 'work') + "' -LogDir '" + (Join-Path $d 'log') + "' -ServerProcessName no_such_server_xyz.exe -MaxLoops 1 -RestartDelaySec 0.1; exit `$LASTEXITCODE"
$p = Start-Process -FilePath 'powershell.exe' -ArgumentList (QA @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $cmd)) -WindowStyle Hidden -PassThru; $null = $p.Handle; $null = $p.WaitForExit(60000)
Check 't10 refused (64): name ending with a line feed' ($p.ExitCode -eq 64) ("rc=" + $p.ExitCode)
Check 't10 nothing created, nothing started' ((-not (Test-Path -LiteralPath (Join-Path $d 'log'))) -and ((Calls $d) -eq 0))

# ---- T12: a long run resets the quick-failure count
$d = NewCase 't12'
[IO.File]::WriteAllText((Join-Path $d 'fake\mode.txt'), "sleep`r`n", [Text.Encoding]::ASCII)
$rc = RunKeep $d @('-Name', 'T-12', '-MaxLoops', '3', '-FastFailSec', '1', '-FastFailLimit', '2')
Check 't12 three long runs, no backoff' (((Calls $d) -eq 3) -and ((LogText $d) -notmatch 'ended quickly'))
Check 't18 no backoff, no auth status call' (-not (Test-Path -LiteralPath (Join-Path $d 'fake\auth_calls.txt')))

# ---- T18: after the quick-failure limit, `auth status` is run once and only one word is logged
foreach ($c in @(@('out', 'loggedIn=false rc=1'), @('in', 'loggedIn=true rc=0'), @('none', 'loggedIn=unknown rc=0'), @('hang', 'loggedIn=unknown rc=timeout'))) {
  $d = NewCase ('t18' + $c[0])
  if ($c[0] -ne 'none') { [IO.File]::WriteAllText((Join-Path $d 'fake\auth.txt'), ($c[0] + "`r`n"), [Text.Encoding]::ASCII) }
  $rc = RunKeep $d @('-Name', 'T-18', '-MaxLoops', '3', '-FastFailLimit', '3', '-AuthTimeoutSec', '3')
  $log = LogText $d
  $ac = @(Lines (Join-Path $d 'fake\auth_calls.txt'))   # @(): one line would come back as a plain string
  Check ('t18 ' + $c[0] + ': logged "' + $c[1] + '"') (($rc -eq 0) -and ($log -match ('auth status: ' + [regex]::Escape($c[1])))) ("rc=$rc log=" + $log)
  Check ('t18 ' + $c[0] + ': called once with "auth status", servers started 3 times') (($ac.Count -eq 1) -and ($ac[0].Trim() -eq 'auth status') -and ((Calls $d) -eq 3)) ("auth=" + $ac.Count + " calls=" + (Calls $d))
  Check ('t18 ' + $c[0] + ': nothing it printed is stored') ($log -notmatch 'secret|example\.invalid|email')
}

# ---- T17: the CLI file changes while the server runs -> that server is ended once and started again
$d = NewCase 't17'
[IO.File]::WriteAllText((Join-Path $d 'fake\mode.txt'), "long`r`n", [Text.Encoding]::ASCII)
$t17sw = [Diagnostics.Stopwatch]::StartNew()
$p = StartKeep $d @('-Name', 'T-17', '-MaxLoops', '2', '-UpdatePollSec', '0.3', '-UpdateSettleSec', '1')
Start-Sleep -Milliseconds 2500
[IO.File]::AppendAllText((Join-Path $d 'fake\claude.cmd'), "rem updated`r`n", [Text.Encoding]::ASCII)
$null = $p.WaitForExit(90000)
$t17sec = $t17sw.Elapsed.TotalSeconds
$log = LogText $d
Check 't17 update seen once, server ended and started again' (($p.ExitCode -eq 0) -and ((Calls $d) -eq 2) -and ([regex]::Matches($log, 'claude updated').Count -eq 1)) ("rc=" + $p.ExitCode + " calls=" + (Calls $d) + " log=" + $log)
Check 't17 first server ended early (not after its full 11s)' ($t17sec -lt 20) ("sec=" + $t17sec)
$pings = @(Get-CimInstance Win32_Process -Filter "Name='PING.EXE'" -ErrorAction SilentlyContinue)
Check 't17 nothing left running under the ended server' ($pings.Count -eq 0) ("ping=" + $pings.Count)

# ---- T17b: no change of the CLI file -> the server is left alone
$d = NewCase 't17b'
[IO.File]::WriteAllText((Join-Path $d 'fake\mode.txt'), "long`r`n", [Text.Encoding]::ASCII)
$rc = RunKeep $d @('-Name', 'T-17b', '-MaxLoops', '1', '-UpdatePollSec', '0.3', '-UpdateSettleSec', '1')
Check 't17b no change, no restart' (($rc -eq 0) -and ((Calls $d) -eq 1) -and ((LogText $d) -notmatch 'claude updated')) ("rc=" + $rc)

# ---- T14: the log is rotated more than once
$d = NewCase 't14'
New-Item -ItemType Directory -Force -Path (Join-Path $d 'log') | Out-Null
[IO.File]::WriteAllText((Join-Path $d 'log\keepalive.log'), ('x' * 1100000))
[IO.File]::WriteAllText((Join-Path $d 'log\keepalive.log.1'), 'old generation')
$rc = RunKeep $d @('-Name', 'T-14', '-MaxLoops', '1')
Check 't14 big log moved to .1 (replacing the older one), new log is small' (((Get-Item -LiteralPath (Join-Path $d 'log\keepalive.log.1')).Length -gt 1000000) -and ((Get-Item -LiteralPath (Join-Path $d 'log\keepalive.log')).Length -lt 2000))

# ---- T15: the helper file must be next to the keepalive
$solo = Join-Path $Root 'solo'; New-Item -ItemType Directory -Force -Path $solo | Out-Null
Copy-Item -LiteralPath $Keep -Destination (Join-Path $solo 'claude_rc_keepalive.ps1')
$d = NewCase 't15'
$a = KeepArgs $d @('-Name', 'T-15', '-MaxLoops', '1'); $i = [Array]::IndexOf($a, '-File'); $a[$i + 1] = (Join-Path $solo 'claude_rc_keepalive.ps1')
$p = Start-Process -FilePath 'powershell.exe' -ArgumentList (QA $a) -WindowStyle Hidden -PassThru; $null = $p.Handle; $null = $p.WaitForExit(60000)
Check 't15 refused (64) without claude_rc_common.ps1, nothing started' (($p.ExitCode -eq 64) -and ((Calls $d) -eq 0)) ("rc=" + $p.ExitCode)

# ---- T2b: a work folder given with a trailing backslash and a space (quoting of "...\" on the command line)
$d = NewCase 't2b'
$a = KeepArgs $d @('-Name', 'T-2b', '-MaxLoops', '1'); $i = [Array]::IndexOf($a, '-WorkDir'); $a[$i + 1] = (Join-Path $d 'work') + '\'
$p = Start-Process -FilePath 'powershell.exe' -ArgumentList (QA $a) -WindowStyle Hidden -PassThru; $null = $p.Handle; $null = $p.WaitForExit(60000)
Check 't2b trailing backslash + space: started once in that folder' (($p.ExitCode -eq 0) -and ((Calls $d) -eq 1) -and (((Lines (Join-Path $d 'fake\cwd.txt')) | Select-Object -First 1) -eq (Join-Path $d 'work'))) ("rc=" + $p.ExitCode)

# ---- T16: install is refused while the installed keepalive runs; uninstall stops that keepalive and nothing else
$inst2 = Join-Path $Root 'inst two'
$fakeTask = 'Claude RC Test No Such Task'
$out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Reg -Action install -CopyOnly -InstallDir $inst2 -TaskName $fakeTask 2>&1 | Out-String
$d = NewCase 't16'
[IO.File]::WriteAllText((Join-Path $d 'fake\mode.txt'), "sleep`r`n", [Text.Encoding]::ASCII)
$a = KeepArgs $d @('-Name', 'T-16', '-MaxLoops', '20') 'no_such_server_t16.exe'; $i = [Array]::IndexOf($a, '-File'); $a[$i + 1] = (Join-Path $inst2 'claude_rc_keepalive.ps1')
$ka = Start-Process -FilePath 'powershell.exe' -ArgumentList (QA $a) -WindowStyle Hidden -PassThru
$reader = Start-Process -FilePath 'powershell.exe' -ArgumentList (QA @('-NoProfile', '-Command', ('Start-Sleep 60 # ' + (Join-Path $inst2 'claude_rc_keepalive.ps1')))) -WindowStyle Hidden -PassThru
$other = Start-Process -FilePath 'powershell.exe' -ArgumentList (QA @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $probe, '-File', (Join-Path $inst2 'claude_rc_keepalive.ps1'), 'x')) -WindowStyle Hidden -PassThru
Start-Sleep -Milliseconds 2500
$before = [IO.File]::ReadAllText((Join-Path $inst2 'claude_rc_common.ps1'))
$out = & cmd.exe /d /c ('powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + $Reg + '" -Action install -CopyOnly -InstallDir "' + $inst2 + '" -TaskName "' + $fakeTask + '" 2>&1') | Out-String
Check 't16 install refused while the keepalive runs' (($LASTEXITCODE -ne 0) -and ($out -match 'the keepalive is running \(pid ' + $ka.Id + '\)') -and ($before -eq [IO.File]::ReadAllText((Join-Path $inst2 'claude_rc_common.ps1')))) $out
$out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Reg -Action uninstall -InstallDir $inst2 -TaskName $fakeTask 2>&1 | Out-String
Start-Sleep -Milliseconds 500
Check 't16 uninstall stops the installed keepalive' ($ka.HasExited -and ($out -match ('keepalive stopped pid=' + $ka.Id))) $out
Check 't16 uninstall leaves a reader of the file and another script alone' ((-not $reader.HasExited) -and ($out -notmatch ('pid=' + $reader.Id + '\b')))
$regSrc = [IO.File]::ReadAllText($Reg)
Check 't16 uninstall never ends a server (the only Stop-Process in the script is the one for the keepalive)' (($out -notmatch 'server stopped') -and (([regex]::Matches($regSrc, 'Stop-Process -Id \$')).Count -eq 1) -and ($regSrc -match 'Stop-Process -Id \$p\.ProcessId') -and ($regSrc -notmatch 'StopServer'))
foreach ($x in @($reader, $other, $ka)) { if (-not $x.HasExited) { Stop-Process -Id $x.Id -Force -Confirm:$false -ErrorAction SilentlyContinue } }

# ---- T13: register_task.ps1 -CopyOnly copies and verifies, registers nothing
$inst = Join-Path $Root 'inst'
$out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Reg -Action install -CopyOnly -InstallDir $inst -TaskName 'Claude RC Test No Such Task' 2>&1 | Out-String
$same = $true
foreach ($f in 'claude_rc_keepalive.ps1', 'claude_rc_common.ps1', 'claude-rc.vbs') {
  if (-not (Test-Path -LiteralPath (Join-Path $inst $f))) { $same = $false } elseif ((Get-FileHash -LiteralPath (Join-Path $inst $f)).Hash -ne (Get-FileHash -LiteralPath (Join-Path $Tool $f)).Hash) { $same = $false }
}
Check 't13 copy-only copies the three files unchanged (install folder with a space)' $same $out
Check 't13 no task registered' (($out -match '\(not registered\)') -and (-not (Get-ScheduledTask -TaskName 'Claude RC Test No Such Task' -ErrorAction SilentlyContinue)))

# ---- T11: files are ASCII with LF only; the permission mode is fixed; nothing is redirected to a file
foreach ($f in @($Keep, $Reg, (Join-Path $Tool 'claude_rc_common.ps1'), (Join-Path $Tool 'claude-rc.vbs'), $PSCommandPath)) {
  $b = [IO.File]::ReadAllBytes($f)
  $badBytes = @($b | Where-Object { $_ -gt 126 -or $_ -eq 13 }).Count
  Check ('t11 ascii+lf ' + (Split-Path -Leaf $f)) ($badBytes -eq 0) "bad bytes=$badBytes"
}
$src = [IO.File]::ReadAllText($Keep)
Check 't11 permission mode is fixed to default' (($src -match '--permission-mode default') -and ($src -notmatch 'bypassPermissions') -and ($src -notmatch 'PermissionMode'))
Check 't11 server output goes to NUL only' (($src -match '> NUL 2>&1"') -and ($src -notmatch 'last_stderr'))

try { [IO.Directory]::Delete($Root, $true) } catch { }
'RESULT claude_rc_tests OK=' + $script:ok + ' NG=' + $script:ng
if ($script:ng -gt 0) { exit 1 }
