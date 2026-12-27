#!/usr/bin/env python3
"""PreToolUse (Bash): blocks worktrees outside their repo and new folders at the top of ~.

Cleaned copy, generated. Off by default: register it in ~/.claude/settings.json."""
import json
import os
import re
import shlex
import sys

HOME = os.path.expanduser("~")
OFF = os.path.join(HOME, ".claude/hooks/state/folder-guard.off")
TABLE = ("See 'Where things go' in ~/.claude/CLAUDE.md: experimental code -> "
         "~/lab/YYYY-MM-DD-slug/, experimental video -> ~/Movies/lab/YYYY-MM-DD-slug/, "
         "worktrees -> <repo>/.worktrees/<slug>/, temp output -> the session scratchpad.")
ALLOWED_TOP = set()
OK_WT = re.compile(r"/(\.worktrees|\.claude/worktrees)/")
TEMP = ("/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/")


def block(reason):
    print(f"BLOCKED by ~/.claude/hooks/folder-guard.py: {reason}\n{TABLE}", file=sys.stderr)
    sys.exit(2)


VARS = {}


def expand(path):
    return re.sub(r"\$\{?([A-Za-z_]\w*)\}?", lambda m: VARS.get(m.group(1), m.group(0)), path)


def resolve(path, cwd):
    path = os.path.expanduser(expand(path))
    if not os.path.isabs(path):
        path = os.path.join(cwd, path)
    return os.path.normpath(path)


WRAPPERS = {"env", "command", "builtin", "exec", "nohup", "sudo", "time"}


def segments(cmd):
    lex = shlex.shlex(cmd.replace("\n", " ; "), posix=True, punctuation_chars=";&|")
    lex.whitespace_split = True
    lex.commenters = ""
    cur = []
    try:
        for tok in lex:
            if tok and set(tok) <= set(";&|"):
                if cur:
                    yield cur
                cur = []
            else:
                cur.append(tok)
    except ValueError:
        pass
    if cur:
        yield cur


def note_vars(toks):
    for t in toks:
        if t in ("export", "local"):
            continue
        m = re.match(r"^([A-Za-z_]\w*)=(.*)$", t, re.S)
        if not m:
            break
        VARS[m.group(1)] = os.path.expanduser(expand(m.group(2)))


def strip_wrappers(toks):
    while toks and (re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", toks[0])
                    or os.path.basename(toks[0]) in WRAPPERS):
        toks = toks[1:]
    if toks:
        toks = [os.path.basename(toks[0])] + toks[1:]
    return toks


def check_worktree(toks, cwd):
    if not toks or toks[0] != "git":
        return
    base, i = cwd, 1
    while i < len(toks) and toks[i].startswith("-"):
        if toks[i] == "-C" and i + 1 < len(toks):
            base = resolve(toks[i + 1], base)
            i += 2
        elif toks[i] in ("-c", "--git-dir", "--work-tree", "--namespace") and i + 1 < len(toks):
            i += 2
        else:
            i += 1
    if toks[i:i + 2] != ["worktree", "add"]:
        return
    args, skip, rest = [], False, toks[i + 2:]
    for j, t in enumerate(rest):
        if skip:
            skip = False
            continue
        if t == "--":
            args.extend(rest[j + 1:])
            break
        if t in ("-b", "-B", "--reason"):
            skip = True
            continue
        if t.startswith("-"):
            continue
        args.append(t)
    if not args:
        return
    target = resolve(args[0], base) + "/"
    if OK_WT.search(target) or target.startswith(TEMP):
        return
    block(f"worktree target {target.rstrip('/')} is outside the repo. "
          "Use <repo>/.worktrees/<slug> (and add .worktrees/ to .git/info/exclude).")


def check_mkdir(toks, cwd):
    if not toks or toks[0] != "mkdir":
        return
    ops, skip, opts_done = [], False, False
    for t in toks[1:]:
        if skip:
            skip = False
            continue
        if not opts_done and t == "--":
            opts_done = True
            continue
        if not opts_done and t in ("-m", "--mode"):
            skip = True
            continue
        if not opts_done and t.startswith("-"):
            continue
        ops.append(t)
    for t in ops:
        p = resolve(t, cwd)
        if p.startswith(HOME + "/"):
            top = os.path.join(HOME, p[len(HOME) + 1:].split("/")[0])
            if os.path.basename(top) in ALLOWED_TOP:
                continue
            if re.search(r"[$`*?{(]", os.path.basename(top)):
                continue
            if not os.path.exists(top):
                block(f"new top-level dir {top} in ~.")


def main():
    if os.path.exists(OFF):
        return
    try:
        data = json.load(sys.stdin)
    except Exception:
        return
    cmd = (data.get("tool_input") or {}).get("command") or ""
    cwd = data.get("cwd") or os.getcwd()
    VARS["HOME"] = HOME
    for toks in segments(cmd):
        note_vars(toks)
        toks = strip_wrappers(toks)
        if toks and toks[0] == "cd" and len(toks) > 1:
            cwd = resolve(toks[1], cwd)
            continue
        check_worktree(toks, cwd)
        check_mkdir(toks, cwd)


if __name__ == "__main__":
    main()
