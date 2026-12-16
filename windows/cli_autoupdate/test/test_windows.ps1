# test_windows.ps1 - cli_autoupdate.ps1 with stand-in programs in a temp folder. Changes nothing outside it. ASCII only.
$ErrorActionPreference = 'Stop'
$Src = Split-Path -Parent $PSScriptRoot
$X = Join-Path $env:TEMP ('cliau_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$Bin = Join-Path $X 'bin'; $Prog = Join-Path $X 'prog'
New-Item -ItemType Directory -Force -Path $Bin, $Prog | Out-Null
Copy-Item (Join-Path $Src 'cli_autoupdate.ps1'), (Join-Path (Split-Path -Parent $Src) 'claude_rc\claude_rc_common.ps1') $Prog
$script:ok = 0; $script:ng = 0
function Chk($n, $got, $want) { if ([string]$got -ceq [string]$want) { $script:ok++; "OK $n" } else { $script:ng++; "NG $n got=[$got] want=[$want]" } }
function Stub($path, $ver, $says, $updateFrom) {
  $u = if ($updateFrom) { "copy /y ""$updateFrom"" ""%~f0"" >nul & exit /b 0" } else { 'exit /b 1' }
  [IO.File]::WriteAllText($path, "@echo off`r`nif ""%~1""==""--version"" (echo $ver ^(Claude Code^)& exit /b 0)`r`nif ""%~1""==""-p"" (echo $says& exit /b 0)`r`nif ""%~1""==""update"" ($u)`r`nexit /b 9`r`n")
}
function Case($name, $oldSays, $newVer, $newSays, $latest, $tries = 0) {
  $d = Join-Path $X $name; New-Item -ItemType Directory -Force -Path (Join-Path $d 'state'), (Join-Path $d 'versions') | Out-Null
  Stub "$d\new.cmd" $newVer $newSays $null
  Stub "$d\claude.cmd" '1.0.0' $oldSays "$d\new.cmd"
  (Get-Item "$d\claude.cmd").LastWriteTimeUtc = [datetime]'2026-01-02T03:04:05Z'
  if ($tries) { [IO.File]::WriteAllText("$d\state\tries_claude_$latest", [string]$tries) }
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$Prog\cli_autoupdate.ps1" -Parts claude -ClaudeExe "$d\claude.cmd" -VersionsDir "$d\versions" -StateDir "$d\state" -ServerProcessName 'nosuch_cliau.exe' -LatestClaude $latest > "$d\out.txt" 2>&1
  $script:rc = $LASTEXITCODE
  $script:log = (Get-Content "$d\state\update.log" -Tail 1)
  $script:ver = ((& "$d\claude.cmd" --version) -join '')
  $script:same = ((Get-Item "$d\claude.cmd").LastWriteTimeUtc -eq ([datetime]'2026-01-02T03:04:05Z').ToUniversalTime())
  $script:t = if (Test-Path "$d\state\tries_claude_$latest") { [IO.File]::ReadAllText("$d\state\tries_claude_$latest") } else { '0' }
  $script:left = @(Get-ChildItem $d -Filter '*.bad.*').Count
}
'== claude update'
Case 'good' 'OK-42' '1.1.0' 'OK-42' '1.1.0'; Chk good:rc $rc 0; Chk good:ver $ver '1.1.0 (Claude Code)'; Chk good:log ($log -match '1\.0\.0 -> 1\.1\.0') True
Case 'latest' 'OK-42' '1.1.0' 'OK-42' '1.0.0'; Chk latest:rc $rc 0; Chk latest:ver $ver '1.0.0 (Claude Code)'; Chk latest:log ($log -match 'is the latest') True
Case 'broken' 'OK-42' '1.1.0' 'crash' '1.1.0'; Chk broken:rc $rc 1; Chk broken:ver $ver '1.0.0 (Claude Code)'; Chk broken:same_stamp $same True; Chk broken:tries $t 1; Chk broken:left $left 0; Chk broken:log ($log -match 'back to 1\.0\.0') True
Case 'limit' 'limit' '1.1.0' 'limit' '1.1.0'; Chk limit:rc $rc 1; Chk limit:ver $ver '1.0.0 (Claude Code)'; Chk limit:not_counted $t 0; Chk limit:log ($log -match 'again next night') True
Case 'noupd' 'OK-42' '1.0.0' 'OK-42' '1.1.0'; Chk noupd:rc $rc 1; Chk noupd:tries $t 1
Case 'skip' 'OK-42' '1.1.0' 'OK-42' '1.1.0' 3; Chk skip:rc $rc 0; Chk skip:ver $ver '1.0.0 (Claude Code)'; Chk skip:log ($log -match 'skipped') True

'== is the remote-control server in use'
. "$Prog\cli_autoupdate.ps1" -LibOnly -StateDir $X
$ErrorActionPreference = 'Stop'
$T0 = [datetime]'2026-01-01T00:00:00'
function P($id, $par, $name, $cmd, $min = 0) { [pscustomobject]@{ ProcessId = $id; ParentProcessId = $par; Name = $name; CommandLine = $cmd; CreationDate = $T0.AddMinutes($min) } }
$srv = P 10 1 'claude.exe' 'C:\x\claude.exe remote-control --name MYPC --spawn same-dir'
$ses = P 20 10 'claude.exe' 'C:\x\claude.exe --print --sdk-url https://x --session-id cse_1' 1
$con = P 21 20 'conhost.exe' 'conhost.exe 0x4' 2
$app = P 30 2 'claude.exe' 'C:\y\claude.exe --resume=11111111-aaaa' 1
Chk busy:no_server (Get-RcBusy @($app) @('11111111-aaaa')) ''
Chk busy:server_only (Get-RcBusy @($srv, $app) @('22222222-bbbb')) ''
Chk busy:old_conversation (Get-RcBusy @($srv, $ses, $con, $app) @()) ''
Chk busy:only_the_app_is_used (Get-RcBusy @($srv, $ses, $con, $app) @('11111111-aaaa')) ''
Chk busy:conversation_used ((Get-RcBusy @($srv, $ses, $con, $app) @('11111111-aaaa', '22222222-bbbb')) -match 'used within') True
Chk busy:background_work ((Get-RcBusy @($srv, $ses, $con, (P 22 20 'cmd.exe' 'cmd /c wait' 3)) @()) -match 'cmd\.exe') True
Chk busy:deep_work ((Get-RcBusy @($srv, $ses, (P 23 20 'claude.exe' 'C:\x\claude.exe helper' 3), (P 24 23 'node.exe' 'node' 4)) @()) -match 'node\.exe') True
Chk busy:reused_pid (Get-RcBusy @($srv, $ses, (P 25 20 'node.exe' 'node' -5)) @()) ''
Chk busy:hidden_commandline ((Get-RcBusy @((P 40 1 'claude.exe' $null)) @()) -match 'cannot tell') True
'== only a plain version goes to the root command'
foreach ($b in @('', '1.2', '1.2.3; id', '1.2.3 x', "1.2.3`nid", '../x', 'latest')) { Chk ('root_refuses:' + ($b -replace '\s', '_')) ([regex]::IsMatch($b, '^\d+\.\d+\.\d+$') -and (Install-CodexAsRoot $b)) False }
'== codex: what runs as root, and when (wsl.exe is a stand-in here)'
function wsl.exe {
  $c = ($args | Where-Object { $_ -ne '--' }) -join ' '; $global:LASTEXITCODE = 0
  if ($c -match '-u root') { [void]$script:root.Add($c); $global:LASTEXITCODE = $script:npmRc; if ($script:npmRc -eq 0) { $script:have = ($c -split '@')[-1] }; return }
  if ($c -match 'codex_check\.sh check$') { return $script:check }
  if ($c -match 'codex_check\.sh idle$') { return $script:idle }
  if ($c -match 'codex_check\.sh verify (\S+)$') { if ($Matches[1] -eq $script:have -and $script:have -ne $script:bad) { return 'OK ' + $script:have } else { return 'BAD ' + $script:have } }
  return 'unexpected ' + $c
}
function Root($name, $setting, $check, $idle = 'OK idle', $npmRc = 0, $bad = '') {
  $f = Join-Path $X 'cli_autoupdate.conf'; if ($setting) { [IO.File]::WriteAllText($f, $setting + "`n") } elseif (Test-Path $f) { Remove-Item $f -Confirm:$false }
  $script:root = New-Object Collections.ArrayList; $script:check = $check; $script:idle = $idle; $script:npmRc = $npmRc; $script:bad = $bad; $script:have = '1.0.0'; $script:Rc = 0
  Update-Codex | Out-Null
  $script:log = Get-Content (Join-Path $X 'update.log') -Tail 1
}
$on = 'CODEX_ROOT_INSTALL=on'; $np = '-d ' + $Distro + ' -u root --cd / npm install -g --no-fund --no-audit @openai/codex@'
Root 'on' $on 'PASS 1.1.0 1.0.0'; Chk root_on:cmd ($root -join '|') ($np + '1.1.0'); Chk root_on:have $have '1.1.0'; Chk root_on:rc $script:Rc 0; Chk root_on:log ($log -match '1\.0\.0 -> 1\.1\.0$') True
Root 'off' 'CODEX_ROOT_INSTALL=off' 'PASS 1.1.0 1.0.0'; Chk root_off:none $root.Count 0; Chk root_off:log ($log -match 'is off') True
Root 'noconf' $null 'PASS 1.1.0 1.0.0'; Chk root_noconf:none $root.Count 0
foreach ($c in @('CURRENT 1.0.0', 'SKIP codex is in use (stays 1.0.0)', 'FAIL 1.1.0 x (stays 1.0.0)', 'PASS 1.1.0;id 1.0.0')) { Root 'notpassed' $on $c; Chk ('root_not_passed:' + ($c -replace '\s', '_')) $root.Count 0 }
Root 'busy' $on 'PASS 1.1.0 1.0.0' 'SKIP codex is in use'; Chk root_busy:none $root.Count 0; Chk root_busy:log ($log -match 'next night') True
Root 'bad' $on 'PASS 1.1.0 1.0.0' 'OK idle' 0 '1.1.0'; Chk root_bad:cmds ($root -join '|') ($np + '1.1.0|' + $np + '1.0.0'); Chk root_bad:have $have '1.0.0'; Chk root_bad:rc $script:Rc 1; Chk root_bad:log ($log -match 'put back 1\.0\.0: OK 1\.0\.0') True
Root 'npmfail' $on 'PASS 1.1.0 1.0.0' 'OK idle' 1; Chk root_npmfail:have $have '1.0.0'; Chk root_npmfail:rc $script:Rc 1; Chk root_npmfail:log ($log -match 'put back 1\.0\.0: OK 1\.0\.0') True
Remove-Item -Recurse -Force -Confirm:$false $X
"RESULT test_windows OK=$($script:ok) NG=$($script:ng)"
if ($script:ng) { exit 1 }
