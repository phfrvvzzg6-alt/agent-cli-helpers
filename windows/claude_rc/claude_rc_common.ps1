# claude_rc_common.ps1 - helpers shared by claude_rc_keepalive.ps1 and register_task.ps1 (dot-sourced). ASCII only.

function Split-CommandLine([string]$s, [switch]$Legacy) {
  # Split a Windows command line into arguments. Windows programs do this themselves, by one of two rule sets
  # that differ in the program name and in one point of the arguments, so both are offered:
  #   program name: see the two branches below (no backslash escapes in either);
  #   arguments: spaces and tabs separate arguments unless inside double quotes;
  #     2n backslashes + quote   -> n backslashes, and the quote switches quoting on or off;
  #     2n+1 backslashes + quote -> n backslashes and a literal quote;
  #     backslashes not followed by a quote are literal;
  #     inside quotes, two quotes in a row are one literal quote, and then
  #       default (Microsoft C runtime, 2008 and later): quoting stays on;
  #       -Legacy (CommandLineToArgvW and older runtimes; what powershell.exe does): quoting goes off.
  # Which one claude.exe uses is not known, so callers compare both results (see Get-RcCommandLineKind).
  $out = New-Object 'System.Collections.Generic.List[string]'
  if (-not $s) { return , $out.ToArray() }
  $n = $s.Length; $i = 0
  if ($Legacy) {
    # program name: quoted at its start -> up to the next quote; otherwise up to the first space or tab
    if ($s[0] -eq '"') {
      $j = $s.IndexOf('"', 1)
      if ($j -lt 0) { $out.Add($s.Substring(1)); return , $out.ToArray() }
      $out.Add($s.Substring(1, $j - 1)); $i = $j + 1
    } else {
      $j = 0
      while ($j -lt $n -and $s[$j] -ne ' ' -and $s[$j] -ne "`t") { $j++ }
      $out.Add($s.Substring(0, $j)); $i = $j
    }
  } else {
    # program name: every quote switches quoting (also in the middle, as in C:\"Program Files"\x.exe);
    # it ends at the first space or tab outside quotes. Backslashes are literal.
    $sb = New-Object System.Text.StringBuilder
    $q = $false
    while ($i -lt $n) {
      $c = $s[$i]
      if ($c -eq '"') { $q = -not $q; $i++; continue }
      if ((-not $q) -and ($c -eq ' ' -or $c -eq "`t")) { break }
      [void]$sb.Append($c); $i++
    }
    $out.Add($sb.ToString())
  }
  while ($true) {
    while ($i -lt $n -and ($s[$i] -eq ' ' -or $s[$i] -eq "`t")) { $i++ }
    if ($i -ge $n) { break }
    $cur = New-Object System.Text.StringBuilder
    $inQ = $false
    while ($i -lt $n) {
      $c = $s[$i]
      if ((-not $inQ) -and ($c -eq ' ' -or $c -eq "`t")) { break }
      if ($c -eq '\') {
        $j = $i
        while ($j -lt $n -and $s[$j] -eq '\') { $j++ }
        $bs = $j - $i
        if ($j -lt $n -and $s[$j] -eq '"') {
          [void]$cur.Append(('\' * [int][math]::Floor($bs / 2)))
          if (($bs % 2) -eq 1) { [void]$cur.Append('"'); $i = $j + 1 } else { $i = $j }
        } else {
          [void]$cur.Append(('\' * $bs)); $i = $j
        }
        continue
      }
      if ($c -eq '"') {
        if ($inQ -and ($i + 1 -lt $n) -and $s[$i + 1] -eq '"') {
          [void]$cur.Append('"'); $i += 2
          if ($Legacy) { $inQ = $false }
          continue
        }
        $inQ = -not $inQ; $i++
        continue
      }
      [void]$cur.Append($c); $i++
    }
    $out.Add($cur.ToString())
  }
  return , $out.ToArray()
}

function Get-RcArgvKind([string[]]$argv) {
  # What the arguments of a claude process say (the program name itself is not looked at; the caller picks processes by name):
  #   'server' : the first argument is exactly remote-control or rc (the documented alias) - this is how a server is started
  #   'unsure' : one of those words is a whole argument further on, before any "--": it may be the subcommand after
  #              some options, or only the value of an option. It cannot be told apart without knowing every option.
  #   'other'  : anything else (an interactive session with the --remote-control flag, a prompt that mentions the words, ...)
  if (-not $argv -or $argv.Count -lt 2) { return 'other' }
  for ($k = 1; $k -lt $argv.Count; $k++) {
    if ($argv[$k] -ceq '--') { break }
    if ($argv[$k] -ceq 'remote-control' -or $argv[$k] -ceq 'rc') { if ($k -eq 1) { return 'server' } else { return 'unsure' } }
  }
  return 'other'
}

function Get-RcCommandLineKind([string]$cmd) {
  # Get-RcArgvKind under both splitting rules. If they disagree, the answer is 'unsure'.
  $a = Get-RcArgvKind (Split-CommandLine $cmd)
  $b = Get-RcArgvKind (Split-CommandLine $cmd -Legacy)
  if ($a -eq $b) { return $a }
  return 'unsure'
}

function Test-KeepaliveCommandLine([string]$cmd, [string]$ScriptPath) {
  # True only when both splitting rules say this powershell.exe runs exactly that keepalive script.
  return ((Test-KeepaliveArgv (Split-CommandLine $cmd) $ScriptPath) -and (Test-KeepaliveArgv (Split-CommandLine $cmd -Legacy) $ScriptPath))
}

function Get-RcServerState([string]$ProcessName, $Processes = $null) {
  # Returns a hashtable: State = 'none' | 'running' | 'unknown', Pids, Why.
  #   running : at least one process is a server (Pids).
  #   unknown : could not tell - the process list failed, a process of that name hides its command line, or its
  #             arguments are 'unsure'. The caller must not start a server in that case.
  # This only answers "is a server there". It says nothing about who started it, so nothing here is used to end a server.
  if ($null -eq $Processes) {
    try { $Processes = @(Get-CimInstance Win32_Process -Filter ("Name='" + $ProcessName + "'") -ErrorAction Stop) }
    catch { return @{ State = 'unknown'; Pids = @(); Why = 'process list failed' } }
  }
  $hit = @(); $blind = @(); $unsure = @()
  foreach ($p in @($Processes)) {
    if (-not $p.CommandLine) { $blind += $p.ProcessId; continue }
    $kind = Get-RcCommandLineKind ([string]$p.CommandLine)
    if ($kind -eq 'server') { $hit += $p.ProcessId }
    elseif ($kind -eq 'unsure') { $unsure += $p.ProcessId }
  }
  if ($hit.Count -gt 0) { return @{ State = 'running'; Pids = $hit; Why = '' } }
  if ($blind.Count -gt 0) { return @{ State = 'unknown'; Pids = $blind; Why = 'command line not readable' } }
  if ($unsure.Count -gt 0) { return @{ State = 'unknown'; Pids = $unsure; Why = 'arguments could be a server' } }
  return @{ State = 'none'; Pids = @(); Why = '' }
}

function Test-KeepaliveArgv([string[]]$argv, [string]$ScriptPath) {
  # True when a powershell.exe command line runs exactly this keepalive script.
  # Only powershell.exe's own options are read, up to its first -File: what follows that file belongs to the script.
  # Anything not understood (-Command, -EncodedCommand, abbreviations, ...) is "not the keepalive".
  if (-not $argv) { return $false }
  $switches = @('-noprofile', '-nologo', '-noninteractive', '-noexit', '-sta', '-mta')
  $valued = @('-executionpolicy', '-windowstyle', '-version', '-inputformat', '-outputformat', '-configurationname', '-psconsolefile')
  $k = 1
  while ($k -lt $argv.Count) {
    $a = $argv[$k].ToLowerInvariant()
    if ($a -eq '-file') { return ((($k + 1) -lt $argv.Count) -and ($argv[$k + 1] -ieq $ScriptPath)) }
    if ($switches -contains $a) { $k++; continue }
    if ($valued -contains $a) { $k += 2; continue }
    return $false
  }
  return $false
}
