#!/usr/bin/env python3
"""PostToolUse hook for Claude Code and Codex: check the Python files the agent just wrote.

What it does, for every .py file touched by Write / Edit / MultiEdit (Claude Code) or apply_patch (Codex):
  - compiles the whole file and reports a syntax error (compile() is used instead of py_compile,
    so no __pycache__ / .pyc files are left behind, which matters on shared or network folders)
  - optionally, when PY_CHECK_ENCODING is set (for example to cp932 for Japanese Windows),
    reports characters in the *added* lines that the encoding cannot represent.
    Only added lines are checked, so old characters in an existing file do not produce the same warning every time.

When it finds nothing it prints nothing and exits 0. When it finds a problem it writes one short line per file
to stderr and exits 2, which both tools hand back to the agent.

Hook input shapes (stdin JSON):
  Claude Code  Write      tool_input.file_path, tool_input.content
               Edit       tool_input.file_path, tool_input.new_string
               MultiEdit  tool_input.file_path, tool_input.edits[].new_string
  Codex        apply_patch  tool_input.command holds the patch text: "*** Add File: <path>",
                            "*** Update File: <path>", "*** Move to: <path>" lines, and added lines that start with "+".
                            Paths are absolute or relative to the hook's cwd. Codex's matcher "Write|Edit" also
                            matches apply_patch.

Standard library only. Python 3.8 or later.
"""
import json
import os
import sys

_PATCH_HEADS = ("*** Add File: ", "*** Update File: ", "*** Move to: ")


def targets(data):
    """Return [(path, added_text, is_full_text)] from the hook input (all file types, no duplicates, in order)."""
    tool_input = data.get("tool_input") or {}
    if not isinstance(tool_input, dict):
        return []
    path = tool_input.get("file_path")
    if isinstance(path, str) and path:
        added = tool_input.get("content")
        full = isinstance(added, str)
        if not isinstance(added, str):
            added = tool_input.get("new_string")
        if not isinstance(added, str):
            edits = tool_input.get("edits") or []
            added = "\n".join(e.get("new_string") or "" for e in edits if isinstance(e, dict))
        return [(path, added or "", full)]
    command = tool_input.get("command")
    if not isinstance(command, str) or "*** Begin Patch" not in command:
        return []
    cwd = data.get("cwd") or os.getcwd()
    order = []
    added = {}
    cur = None
    for line in command.splitlines():
        head = next((h for h in _PATCH_HEADS if line.startswith(h)), None)
        if head:
            p = line[len(head):].strip()
            cur = p if os.path.isabs(p) else os.path.join(cwd, p)
            if cur not in added:
                order.append(cur)
                added[cur] = []
        elif cur and line.startswith("+"):  # apply_patch has no "+++" header, so "+++" is an added line too
            added[cur].append(line[1:])
    return [(p, "\n".join(added[p]), False) for p in order]


def check_one(path, added, full=False, encoding=None):
    """Check one file and return a list of messages. None when the file is gone (deleted or moved away)."""
    try:
        with open(path, "rb") as f:
            src = f.read()
    except FileNotFoundError:
        return None
    except Exception as e:
        return ["cannot read: %r" % (e,)]
    msgs = []
    try:
        compile(src, path, "exec", dont_inherit=True)
    except SyntaxError as e:
        msgs.append("SYNTAX ERROR line %s: %s" % (e.lineno, e.msg))
    except Exception as e:
        msgs.append("compile failed: %r" % (e,))
    if encoding:
        bad_lines = 0
        chars = set()
        for line in added.splitlines():
            try:
                line.encode(encoding)
            except UnicodeEncodeError:
                bad_lines += 1
                for ch in line:
                    try:
                        ch.encode(encoding)
                    except UnicodeEncodeError:
                        chars.add("U+%04X" % ord(ch))
        if bad_lines:
            shown = " ".join(sorted(chars)[:5]) + (" and more" if len(chars) > 5 else "")
            where = "lines (whole file, as it was a Write)" if full else "added lines"
            msgs.append("%d %s contain characters that %s cannot encode: %s. "
                        "Fine in comments and docstrings; fix it in new output strings."
                        % (bad_lines, where, encoding, shown))
    return msgs


def main():
    try:
        data = json.load(sys.stdin)
    except Exception:
        return 0
    if not isinstance(data, dict):
        return 0
    encoding = os.environ.get("PY_CHECK_ENCODING", "").strip() or None
    if encoding:
        try:
            "".encode(encoding)
        except LookupError:
            sys.stderr.write("[py_check] unknown PY_CHECK_ENCODING %r; encoding check skipped\n" % encoding)
            encoding = None
    out = []
    for path, added, full in targets(data):
        if not path.endswith(".py"):
            continue
        msgs = check_one(path, added, full, encoding)
        if msgs:
            out.append("[py_check] %s: %s\n" % (path, " / ".join(msgs)))
    if out:
        sys.stderr.write("".join(out))
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
