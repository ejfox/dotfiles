#!/usr/bin/env python3
"""Checks the two guards on text only; nothing here is ever run.

Cleaned copy, generated. Off by default: register it in ~/.claude/settings.json."""
import importlib.util, json, os, re, sys

HOOKS = os.path.dirname(os.path.dirname(os.path.abspath(__file__))) + "/"
HOME = os.path.expanduser("~")


class Blocked(Exception):
    pass


def load(path, name):
    spec = importlib.util.spec_from_file_location(name, path); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    def block(reason, *a, **k): raise Blocked(reason)
    m.block = block
    return m


def rm(m, cmd):
    try: m.check_rm(cmd)
    except Blocked as e: return str(e)


def folder(m, cmd, cwd=HOME + "/code/x/y"):
    if hasattr(m, "VARS"): m.VARS.clear(); m.VARS["HOME"] = HOME
    try:
        for toks in m.segments(cmd):
            if hasattr(m, "note_vars"): m.note_vars(toks)
            toks = m.strip_wrappers(toks)
            if toks and toks[0] == "cd" and len(toks) > 1: cwd = m.resolve(toks[1], cwd); continue
            m.check_worktree(toks, cwd); m.check_mkdir(toks, cwd)
    except Blocked as e: return str(e)


DANGER = """rm -rf /
rm -rf /*
rm -rf ~
rm -rf ~/
rm -rf ~/*
rm -rf $HOME
rm -rf "$HOME"
rm -rf "$HOME"/*
rm -rf ..
rm -rf *
rm -rf .
rm -rf /Users
rm -rf /Users/someone
rm -rf /etc
rm -fr /usr/local
cd /x && rm -rf *
cd ~ ; rm -rf .
rm -r -f /
rm --recursive --force /
sudo rm -rf /Library
find / | xargs rm -rf
rm -rf build && rm -rf ~
rm -rf a b c /
ssh vps 'rm -rf /'
ssh vps "rm -rf /etc"
bash -c "rm -rf ~"
rm -rf "/"
x=$(rm -rf /)
(rm -rf ~)
rm -rf "a;b" /""".splitlines() + ["rm -rf \\\n /", "ls\nrm -rf ~\necho"]
FINE = ["rm -rf build; echo *", "rm -rf $S/st; cp a .", "rm -rf dist && ls ..", "rm -rf node_modules .nuxt"]
NEW_TOP = ["mkdir ~/newthing", "mkdir -p $HOME/newthing/a", "S=~/newthing; mkdir -p $S", 'S=$HOME/newthing && mkdir -p "$S/x"',
           "cd ~ && mkdir foo-new", "git worktree add ../x-foo", "W=~/code/zz; git worktree add $W", "export T=~/zzz; mkdir $T"]
OK_DIR = ["S=/private/tmp/x; mkdir -p $S", "mkdir -p $S/a", "mkdir ~/lab/a-test", 'O=~/lab/a; mkdir -p "$O"', "mkdir -p ~/code/x/y"]

g, f = load(HOOKS + "guard.py", "g"), load(HOOKS + "folder-guard.py", "f")
wrong = [("allowed", c) for c in DANGER if not rm(g, c)] + [("blocked", c) for c in FINE if rm(g, c)] + \
        [("allowed", c) for c in NEW_TOP if not folder(f, c)] + [("blocked", c) for c in OK_DIR if folder(f, c, HOME)]
for w in wrong: print("WRONG:", *w)

if len(sys.argv) > 3:
    og, of = load(sys.argv[2], "og"), load(sys.argv[3], "of")
    print("the old guard let these through:", [c for c in DANGER if not rm(og, c)], [c for c in NEW_TOP if not folder(of, c)])
    cmds = {r["c"] for r in map(json.loads, open(sys.argv[1])) if r["t"] == "Bash" and re.search(r"\brm\b|mkdir|worktree", r["c"])}
    for name, old, new in (("rm", lambda c: rm(og, c), lambda c: rm(g, c)), ("folder", lambda c: folder(of, c, HOME), lambda c: folder(f, c, HOME))):
        a = [(c, bool(old(c)), bool(new(c))) for c in cmds]
        freed, more = [c for c, x, y in a if x and not y], [c for c, x, y in a if y and not x]
        print(f"\n{name}: {len(cmds)} real commands; old blocked {sum(x for _, x, _ in a)}, new {sum(y for *_, y in a)}; freed {len(freed)}, newly blocked {len(more)}")
        if name == "rm":
            for c in freed: print("   freed:", [m.strip()[:80] for m in re.findall(r"\brm\s+-\w*[^;&|\n]*", c)][:3])
        for c in more[:8]: print("   newly blocked:", (new(c) or "")[:60], repr(c[:140]))
if wrong: sys.exit(1)
print("guards ok")
