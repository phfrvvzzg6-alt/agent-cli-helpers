#!/usr/bin/env python3
"""Snapshot files before a long refactor (by you or an agent), and put them back if it goes wrong.

Usage:
  python checkpoint.py save <task-id> <file> [<file> ...]
  python checkpoint.py restore <task-id> [--ts YYYYMMDD_HHMMSS]   # newest snapshot when --ts is left out
  python checkpoint.py list [<task-id>]
  python checkpoint.py --selftest

Snapshots go to <root>/.checkpoints/<task-id>/<timestamp>/ with a manifest.json.
<root> is CHECKPOINT_ROOT if set, otherwise the git work tree that contains the current folder,
otherwise the current folder. Only files inside <root> can be saved or restored.
Add .checkpoints/ to your .gitignore. Standard library only, Python 3.9 or later.
"""
import argparse
import datetime
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path



def _find_root():
    env = os.environ.get("CHECKPOINT_ROOT")
    if env:
        return Path(env).resolve()
    try:
        top = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, timeout=10)
        if top.returncode == 0 and top.stdout.strip():
            return Path(top.stdout.strip()).resolve()
    except (OSError, subprocess.SubprocessError):
        pass
    return Path.cwd().resolve()


ROOT = _find_root()
STORE = ROOT / ".checkpoints"


def cmd_save(task, files):
    resolved = []
    for f in files:
        p = Path(f).resolve()
        if not p.is_file():
            print("[FAIL] not a file: %s" % p)
            return 1
        if not p.is_relative_to(ROOT):
            print("[FAIL] outside the root %s: %s" % (ROOT, p))
            return 1
        resolved.append(p)
    ts = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
    dest = STORE / task / ts
    dest.mkdir(parents=True, exist_ok=True)
    manifest = []
    for i, p in enumerate(resolved):
        name = "%03d_%s" % (i, p.name)
        shutil.copy2(p, dest / name)
        manifest.append({"orig": str(p), "saved": name})
    (dest / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=1), encoding="utf-8")
    print("[OK] saved %d file(s) -> %s" % (len(manifest), dest))
    return 0


def _snapshots(task):
    d = STORE / task
    if not d.is_dir():
        return []
    return sorted(x for x in d.iterdir() if x.is_dir())


def cmd_restore(task, ts):
    snaps = _snapshots(task)
    if not snaps:
        print("[FAIL] no snapshot for task: %s" % task)
        return 1
    if ts:
        cand = [s for s in snaps if s.name == ts]
        if not cand:
            print("[FAIL] snapshot not found: %s (have: %s)"
                  % (ts, ", ".join(s.name for s in snaps)))
            return 1
        snap = cand[0]
    else:
        snap = snaps[-1]
    manifest = json.loads((snap / "manifest.json").read_text(encoding="utf-8"))
    for m in manifest:
        destination = Path(m["orig"])
        if not destination.resolve().is_relative_to(ROOT):
            raise ValueError("snapshot destination is outside this workspace: %s" % destination)
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(snap / m["saved"], destination)
        print("[OK] restored %s" % destination)
    print("[OK] restored %d file(s) from snapshot %s" % (len(manifest), snap.name))
    return 0


def cmd_list(task):
    if task:
        tasks = [task]
    elif STORE.is_dir():
        tasks = sorted(x.name for x in STORE.iterdir() if x.is_dir())
    else:
        tasks = []
    if not tasks:
        print("(no checkpoints)")
        return 0
    for t in tasks:
        for s in _snapshots(t):
            n = len(json.loads((s / "manifest.json").read_text(encoding="utf-8")))
            print("%s  %s  %d file(s)" % (t, s.name, n))
    return 0


def selftest():
    # save -> break the file -> restore, on a temporary file
    import tempfile
    task = "_selftest"
    ok = True
    with tempfile.TemporaryDirectory(dir=ROOT) as td:
        target = Path(td) / "target.py"
        target.write_text("ORIGINAL = 1\n", encoding="utf-8")
        if cmd_save(task, [str(target)]) != 0:
            ok = False
        target.write_text("BROKEN = (\n", encoding="utf-8")
        if cmd_restore(task, None) != 0:
            ok = False
        if target.read_text(encoding="utf-8") != "ORIGINAL = 1\n":
            print("[FAIL] restored content mismatch")
            ok = False
    shutil.rmtree(STORE / task, ignore_errors=True)
    print("[OK] selftest passed" if ok else "[FAIL] selftest failed")
    return 0 if ok else 1


def main():
    ap = argparse.ArgumentParser(description="checkpoint tool")
    ap.add_argument("--selftest", action="store_true")
    sub = ap.add_subparsers(dest="cmd")
    p_save = sub.add_parser("save")
    p_save.add_argument("task")
    p_save.add_argument("files", nargs="+")
    p_rest = sub.add_parser("restore")
    p_rest.add_argument("task")
    p_rest.add_argument("--ts", default=None)
    p_list = sub.add_parser("list")
    p_list.add_argument("task", nargs="?", default=None)
    args = ap.parse_args()
    if args.selftest:
        return selftest()
    if args.cmd == "save":
        return cmd_save(args.task, args.files)
    if args.cmd == "restore":
        return cmd_restore(args.task, args.ts)
    if args.cmd == "list":
        return cmd_list(args.task)
    ap.print_help()
    return 1


if __name__ == "__main__":
    sys.exit(main())
