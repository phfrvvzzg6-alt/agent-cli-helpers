# Claude Code & Codex helper scripts

Small, independent tools for people who run [Claude Code](https://docs.anthropic.com/en/docs/claude-code) and
[OpenAI Codex CLI](https://github.com/openai/codex) every day, including on always-on machines.
Each folder stands alone: take only what you need.

日本語の説明は [README.ja.md](README.ja.md) にあります。

| Folder | What it does | Runs on |
|---|---|---|
| [`hooks/`](#hooks-python-syntax-check) | After the agent writes a `.py` file, report syntax errors back to it (and, optionally, characters your encoding cannot hold) | Claude Code, Codex; any OS with Python 3.8+ |
| [`checkpoint/`](#checkpoint-snapshot-and-restore) | Snapshot files before a long refactor and put them back in one command | Any OS with Python 3.9+ |
| [`agents/`](#agents) | Two subagent prompts: a read-only deep reasoner and a fast mechanical worker | Claude Code, Codex |
| [`windows/claude_rc/`](#windows-keep-claude-remote-control-running) | Keep `claude remote-control` running on a Windows PC, started at logon | Windows 10/11, PowerShell 5.1 |
| [`windows/cli_autoupdate/`](#windows-nightly-cli-update-with-checks) | Nightly update of Claude Code (and Codex in WSL) that keeps a new version only if it passes a check, and rolls back otherwise | Windows + optional WSL |
| [`linux/`](#linux-remote-control-services-and-nightly-update) | systemd user services for remote control, and the Linux version of the checked nightly update | Linux with systemd |

None of the scripts need root or administrator rights (one optional step in `cli_autoupdate` does; it is off by default).
None of them log what the CLIs print, because that output can contain connection URLs or account details.

## hooks: Python syntax check

`hooks/py_check.py` is a `PostToolUse` hook. When the agent writes or edits a `.py` file, it compiles the file
and, if there is a syntax error, hands one short line back to the agent so it fixes it right away.
It prints nothing when all is well. It does not create `__pycache__`.

It understands Claude Code's `Write` / `Edit` / `MultiEdit` and Codex's `apply_patch`.

Set `PY_CHECK_ENCODING` (for example `cp932` on Japanese Windows) to also warn about characters in the
*added* lines that the encoding cannot represent.

**Claude Code:** copy `hooks/py_check.py` to `.claude/hooks/` in your project and merge
[`examples/claude-settings.json`](examples/claude-settings.json) into `.claude/settings.json`.

**Codex:** copy it to `~/.codex/hooks/` and merge [`examples/codex-hooks.json`](examples/codex-hooks.json) into your Codex hooks file.

## checkpoint: snapshot and restore

```sh
python checkpoint/checkpoint.py save my-refactor src/a.py src/b.py
# ... the refactor goes wrong ...
python checkpoint/checkpoint.py restore my-refactor       # newest snapshot
python checkpoint/checkpoint.py list
python checkpoint/checkpoint.py --selftest
```

Snapshots go to `.checkpoints/` at the root of the git work tree you are in (or `CHECKPOINT_ROOT`).
Only files inside that root can be saved or restored. Add `.checkpoints/` to `.gitignore`.
Handy to give to an agent: "save a checkpoint before you start, restore it if the tests fail".

## agents

- `agents/claude/deep-reasoner.md` and `agents/codex/deep-reasoner.toml`: read-only investigation, design and
  root-cause analysis; reports a conclusion first, then evidence, alternatives and open risks.
- `agents/claude/fast-worker.md`: renames, formatting, test runs, repetitive edits; verifies before it reports,
  and stops when a design decision is needed.

Copy the `.md` files to `.claude/agents/` (or `~/.claude/agents/`), and the `.toml` to Codex's agents folder.
The prompts are written in Japanese with English descriptions; both models follow them in any language.

## Windows: keep Claude remote control running

`windows/claude_rc/` keeps `claude remote-control` running for one folder, so you can reach that PC from the
Claude app at any time. A Task Scheduler task starts it at logon (not elevated, so it sees your mapped drives).

What it is careful about:
- it never starts a second server while one is running, or while it cannot tell;
- it restarts the server it started when the Claude CLI updates itself, and never ends a server it did not start;
- it backs off after repeated quick failures and records only whether you are logged in (never the account);
- it always uses `--permission-mode default`.

```powershell
cd windows\claude_rc
powershell -NoProfile -ExecutionPolicy Bypass -File .\register_task.ps1 -Action install -WorkDir D:\projects -Name MYPC -Start
powershell -NoProfile -ExecutionPolicy Bypass -File .\register_task.ps1            # status
powershell -NoProfile -ExecutionPolicy Bypass -File .\register_task.ps1 -Action uninstall
```

Files are copied to `%USERPROFILE%\ClaudeRemote` (sha256 checked); settings go to `claude_rc.conf` there.
Tests: `powershell -NoProfile -ExecutionPolicy Bypass -File .\test\test_keepalive.ps1` (uses a fake `claude`).

## Windows: nightly CLI update with checks

`windows/cli_autoupdate/` updates Claude Code every night and keeps the new version only if a one-line
conversation works with it; otherwise the previous version is put back with the same file time, so the
remote-control keepalive sees no change. A version that fails three times is skipped.
Nothing is done while a remote-control conversation is running or was used within the last hour.

For Codex installed in WSL, the newest npm release (at least 24 hours old) is installed side by side in the WSL
home folder and has to pass a conversation check there. Only then, and only when you set
`CODEX_ROOT_INSTALL=on` in `%USERPROFILE%\CliAutoUpdate\cli_autoupdate.conf`, is it installed globally with
`npm install -g` as root in WSL. That is the only command any script here runs as root.

```powershell
cd windows\cli_autoupdate
powershell -NoProfile -ExecutionPolicy Bypass -File .\register_task.ps1 -Action install   # daily at 04:45
```

Set `SERVER_NAME=` in the same settings file if your remote-control server's `--name` is not the computer name.
Tests: `test\test_windows.ps1` (Windows, stand-ins only) and `test/test_codex_check.sh` (WSL or Linux).

## Linux: remote control services and nightly update

- `linux/systemd/claude-rc.service`: keeps `claude remote-control` running (user service).
- `linux/codex-remote-keepalive.sh` + `linux/systemd/codex-rc.service`: keeps the Codex remote-control daemon running.
  If an auto-updated daemon release cannot run on your CPU (it has happened: SIGILL on a CPU without AVX), it switches
  back to the newest release that runs.
- `linux/cli-autoupdate.sh` + `linux/systemd/cli-autoupdate.{service,timer}`: nightly update of Claude Code and
  the Codex CLI (user install under `~/.local`). Codex is downloaded from GitHub releases and its sha256 is checked
  against the release digest, then it must run on this CPU, read and write the work folder in its sandbox, and pass a
  one-line conversation, before `~/.local/bin/codex` is switched to it. The previous version is kept for rollback.
  Settings: `~/.config/cli-autoupdate.conf` (see the top of the script).

```sh
cp linux/codex-remote-keepalive.sh linux/cli-autoupdate.sh ~/.local/bin/ && chmod +x ~/.local/bin/*.sh
cp linux/systemd/* ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now claude-rc.service codex-rc.service cli-autoupdate.timer
loginctl enable-linger "$USER"     # keep them running while you are logged out
~/.local/bin/cli-autoupdate.sh status
```

Needs `curl`, `jq` and `flock`. Codex packages are picked by `uname -m`; x86_64 is the tested one.

## Contributing

Issues and pull requests are welcome. Please keep each tool standalone, ASCII-only for PowerShell files
(Windows PowerShell 5.1 reads BOM-less files as ANSI), and add or update the tests next to the tool.

## License

MIT. See [LICENSE](LICENSE).
