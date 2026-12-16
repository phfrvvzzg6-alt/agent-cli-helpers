# Claude Code・Codex 用の補助スクリプト集

[Claude Code](https://docs.anthropic.com/ja/docs/claude-code) と [OpenAI Codex CLI](https://github.com/openai/codex) を
毎日使う人、常時動いているマシンで使う人向けの、小さく独立した道具です。フォルダごとに単独で使えます。
詳しい説明は英語の [README.md](README.md) にあります。

| フォルダ | すること | 動く場所 |
|---|---|---|
| `hooks/` | エージェントが `.py` を書いた直後に構文を確かめ、誤りをエージェントに返す。`PY_CHECK_ENCODING=cp932` で、cp932 に無い文字も知らせる | Claude Code・Codex（Python 3.8 以上） |
| `checkpoint/` | 長い書き換えの前にファイルを保存し、失敗したら1行で戻す | Python 3.9 以上 |
| `agents/` | 読み取り専用で深く考える役と、定型作業を素早くこなす役のサブエージェント | Claude Code・Codex |
| `windows/claude_rc/` | Windows で `claude remote-control` をログオン時に起動し、動かし続ける | Windows 10/11 |
| `windows/cli_autoupdate/` | Claude Code（と WSL の Codex）を毎晩更新し、試しに通った版だけを使う。だめなら元の版に戻す | Windows（WSL は任意） |
| `linux/` | リモートコントロールを常駐させる systemd のユーザーサービスと、Linux 版の確認つき自動更新 | systemd のある Linux |

どれも管理者権限は要りません（`cli_autoupdate` の Codex を root で入れる手順だけは例外で、既定では切ってあります）。
CLI が表示した内容は記録しません（接続先の URL やアカウントが含まれることがあるため）。

## 入れ方の例

```powershell
# Windows: リモートコントロールの常駐
cd windows\claude_rc
powershell -NoProfile -ExecutionPolicy Bypass -File .\register_task.ps1 -Action install -WorkDir D:\projects -Name MYPC -Start

# Windows: 毎晩の自動更新（04:45）
cd ..\cli_autoupdate
powershell -NoProfile -ExecutionPolicy Bypass -File .\register_task.ps1 -Action install
```

```sh
# Linux
cp linux/codex-remote-keepalive.sh linux/cli-autoupdate.sh ~/.local/bin/ && chmod +x ~/.local/bin/*.sh
cp linux/systemd/* ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now claude-rc.service codex-rc.service cli-autoupdate.timer
```

設定ファイル: Windows は `%USERPROFILE%\ClaudeRemote\claude_rc.conf` と `%USERPROFILE%\CliAutoUpdate\cli_autoupdate.conf`、
Linux は `~/.config/cli-autoupdate.conf`（項目は台本の先頭に書いてあります）。

## ライセンス

MIT ライセンスです。[LICENSE](LICENSE) を見てください。
