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

def curl(cmd):
    try: g.check_discord_curl(cmd)
    except Blocked as e: return str(e)


def act(action, text="", **k): return ("computer", {"action": action, "text": text, "tabId": 1, **k})
def batch(*steps): return ("browser_batch", {"actions": [{"name": n, "input": i} for n, i in steps]})
def go(url): return ("navigate", {"url": url, "tabId": 1})


D, E = "https://discord.com/channels/1/2", "https://example.com/"
SENDS = [(act("type", "hello"), D), (act("key", "Enter"), D), (act("key", "Return"), D), (act("type", "from: me\n"), D), (act("key", "Down Enter"), D),
         (batch(go(D), act("type", "hi")), E), (batch(act("type", "hi"), go(E)), D), (batch(go("discord.com/app"), act("key", "Enter")), E),
         (("javascript_tool", {"text": "document.activeElement.click()", "tabId": 1}), D), (("form_input", {"value": "x", "tabId": 1}), D),
         (("file_upload", {"tabId": 1}), D), (act("type", "hi"), "https://ptb.discord.com/x"), (act("left_click", coordinate=[900, 740]), D),
         (act("left_click_drag", coordinate=[9, 9]), D)] + [(act("left_click", ref=r, action_summary="Opens a menu"), D) for r in ("ref_2", "ref_3", "ref_4", "ref_5", "ref_99")]
REFS = {"ref_1": "combobox Search My Server", "ref_2": "button Open GIF Picker", "ref_3": "button Add Reaction", "ref_4": "textbox Message #rules",
        "ref_5": "link Studio (voice channel)", "ref_6": "button Jump", "ref_7": "option from: someone AI", "ref_8": "link general (text channel)"}
READS = [(act("screenshot"), D), (act("scroll"), D), (act("type", "from: someone AI"), D), (act("key", "Escape"), D), (act("type", "hello"), E),
         (act("key", "Enter"), E), (act("left_click", coordinate=[9, 9]), E), (batch(go(E), act("type", "hi")), D),
         (("javascript_tool", {"text": "(document.activeElement.getAttribute('aria-label')||'none')", "tabId": 1}), D), (("get_page_text", {"tabId": 1}), D),
         (act("type", "hi"), "https://notdiscord.com/"), (act("key", "Enter"), "https://example.com/?u=https://discord.com/")]
READS += [(act("left_click", ref=r), D) for r in ("ref_1", "ref_6", "ref_7", "ref_8")]
wrong += [("allowed", s) for s, u in SENDS if not g.discord_send(*s, {1: u}, REFS)] + [("blocked", s) for s, u in READS if g.discord_send(*s, {1: u}, REFS)]
API = "https://discord.com/api/v10/channels/1/messages"
AS_ME = [f"requests.post('{API}', headers={{'Authorization': tok}})", "import selfcord", "glob('Chrome/Default/Local Storage/leveldb/*') # discord token",
         "osascript -e 'tell application \"Discord\" to activate' -e 'tell application \"System Events\" to keystroke \"hi\"'"]
AS_BOT = [f"fetch('{API}', {{headers: {{Authorization: `Bot ${{t}}`}}}})", "fetch('https://discord.com/api/users/@me', {headers: {Authorization: `Bearer ${t}`}})",
          f"echo {API}", "osascript -e 'display notification \"discord is down\"'"]
wrong += [("allowed", c) for c in AS_ME if not g.discord_script(c)] + [("blocked", c) for c in AS_BOT if g.discord_script(c)]
wrong += [("allowed", c) for c in [f"curl -X POST {API} -H 'Authorization: abc' -d '{{}}'", f"curl {API} --json '{{}}'"] if not curl(c)] + \
         [("blocked", c) for c in [f"curl {API}", f"curl -X POST {API} -H 'Authorization: Bot abc' -d x", "rg 'discord.com/api' ."] if curl(c)]


def kill(cmd):
    try: g.check_kill(cmd)
    except Blocked as e: return str(e)


BY_NAME = ['pkill -f "worker.py run" -u $USER -n', "sleep 1; pkill node", "killall Dock", "sudo pkill -9 x", "x && /usr/bin/pkill -f y", "pgrep -f x | xargs kill",
           "kill $(pgrep -f x)", "kill -9 -1", "bash -c 'pkill x'", "if true; then pkill x; fi", "touch S; pkill -f a 2>/dev/null; ps", "bash <<'E'\npkill x\nE"]
BY_PID = ["kill 123", "kill $(cat x.pid)", "kill -9 123", "pgrep -fl worker", "rg 'pkill|killall' .", 'git commit -m "no more pkill"', "cat > n.md <<'E'\npkill x\nE",
          "ssh vps 'pkill -f x'", "ps -p 1 -o command", 'echo "never run pkill -f"', "kill -0 123", "man pkill"]
wrong += [("allowed", c) for c in BY_NAME if not kill(c)] + [("blocked", c) for c in BY_PID if kill(c)]


def release(cmd):
    log, g.log_block = g.log_block, lambda *a: None
    try: g.check_release(cmd)
    except Blocked as e: return str(e)
    finally: g.log_block = log


BUILDS = ["gh workflow run build.yml --ref beta -f platforms=mac", "cd x && gh workflow run build.yml", "gh -R a/b workflow run 1", "gh workflow -R a/b run 1",
          "gh run rerun 123 --failed", "gh run -R a/b rerun 123", "gh workflow \\\n  run build.yml", "bash -c 'gh workflow run x.yml'",
          "gh api -X POST repos/a/b/actions/workflows/1/dispatches -f ref=beta", "gh api -X POST repos/a/b/actions/runs/1/rerun-failed-jobs",
          "curl -X POST https://api.github.com/repos/a/b/dispatches -d '{}'", "for i in 1 2; do gh workflow run x; done",
          "bash scripts/deploy-beta.sh", "cd next-app-2 && ./scripts/deploy-beta.sh"]
NO_BUILD = ["HUMAN_GO=1 gh workflow run build.yml --ref beta", "gh workflow list", "gh workflow view build.yml", "gh run list --workflow build.yml", "gh run view 1 --log",
            "gh run watch 1", "gh run cancel 1", "gh run download 1", "rg 'gh workflow run' docs", "gh api repos/a/b/actions/runs/1/jobs",
            "cat >> n.md <<'E'\ngh workflow run build.yml\nE", "npm run build", "git push origin agent/1-x", "cat scripts/deploy-beta.sh", "git diff -- scripts/deploy-beta.sh"]
wrong += [("allowed", c) for c in BUILDS if not release(c)] + [("blocked", c) for c in NO_BUILD if release(c)]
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
