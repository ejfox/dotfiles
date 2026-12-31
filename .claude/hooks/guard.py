#!/usr/bin/env python3
"""PreToolUse (Bash): blocks destructive commands, in-place shell edits, plain `open`, and unapproved releases.

Cleaned copy, generated. Off by default: register it in ~/.claude/settings.json."""
import json
import os
import re
import sys
import time

BLOCK_LOG = os.path.expanduser("~/.local/share/usage-logs/claude/blocks.jsonl")
_CMD = ""


def log_block(check, reason):
    try:
        os.makedirs(os.path.dirname(BLOCK_LOG), exist_ok=True)
        with open(BLOCK_LOG, "a") as f:
            f.write(json.dumps({"ts": time.strftime("%Y-%m-%dT%H:%M:%S"), "hook": "guard",
                                "check": check, "reason": reason[:200],
                                "cwd": os.getcwd(), "cmd": _CMD[:300]}) + "\n")
    except Exception:
        pass


def block(reason, check="destructive", tail=None):
    log_block(check, reason)
    print(f"BLOCKED by ~/.claude/hooks/guard.py: {reason}\n"
          + (tail or "This class of command requires the human to run it themselves "
             "(destructive-operations policy)."), file=sys.stderr)
    sys.exit(2)


def rm_targets(cmd):
    every = re.split(r"\s+", cmd)
    if re.search(r"\bxargs\b|-exec|\beval\b", cmd):
        return every
    out = []
    for m in re.finditer(r"\brm\s+([^;&|\n]*)", cmd.replace("\\\n", " ")):
        if m.group(1).count("'") % 2 or m.group(1).count('"') % 2:
            out += every
        out += re.split(r"\s+", m.group(1))
    return out + [t.strip("'\"()`") for t in out]


def check_rm(cmd):
    if not re.search(r"\brm\s+(-[a-zA-Z]*r[a-zA-Z]*f|-[a-zA-Z]*f[a-zA-Z]*r"
                     r"|-r\b.*\s-f\b|-f\b.*\s-r\b"
                     r"|--recursive\s+--force|--force\s+--recursive)", cmd):
        return
    dangerous = re.compile(
        r"""(?:^|\s)(
            /\s*$ | /\*? (?:\s|$) |            # / or /*
            ~/?\s*$ | ~/?\* |                  # ~, ~/, ~/*
            "?\$HOME"?/?\*?(?:\s|$) |          # $HOME variants
            \.\./?\s*$ |                       # ..
            \*\s*$ | \.\s*$ |                  # bare * or .
            /(?:Users|home|etc|var|usr|bin|sbin|Library|System|opt|private)
              (?:/[^/\s]+)?/?\s*$              # top-level system dirs, depth <= 2
        )""", re.VERBOSE)
    for target in rm_targets(cmd):
        if dangerous.search(" " + target + " "):
            block(f"recursive force-delete aimed at protected path ({target!r})")


def check_sql(cmd):
    if re.search(r"\b(psql|mysql|sqlite3|supabase|wrangler|turso|pg_restore)\b", cmd) \
            and re.search(r"\b(drop\s+(table|database|schema)|truncate)\b", cmd, re.IGNORECASE):
        block("SQL destruction through a db client — needs the user to literally "
              "type 'yes'")


def check_disk(cmd):
    if re.search(r"\bmkfs\b|\bdd\b[^|;]*\bof=/dev/|>\s*/dev/(sd|disk|rdisk)", cmd):
        block("raw disk write")


def check_secret_exfil(cmd):
    if re.search(r"\b(curl|wget|scp|rsync|nc|ncat)\b", cmd) \
            and re.search(r"(~/|\$HOME/|/Users/[^/]+/)\.(env|claude-secrets)\b", cmd):
        block("network command touching a local secrets file")


def check_open(cmd):
    cmd = strip_heredocs(cmd, keep_if=r"\b(bash|sh|zsh|ssh)\b")
    if not re.search(r"\b(bash|sh|zsh)\s+(-\w+\s+)*-c\b|\bssh\b", cmd):
        cmd = re.sub(r"'[^']*'", "''", cmd)
    for m in re.finditer(r"(?:^|[;&|(`]|\$\()\s*(?:\w+=\S+\s+)*open(?=\s|$)([^;&|)`\n]*)", cmd, re.M):
        args = m.group(1)
        if re.search(r"(?:^|\s)-[a-zA-Z]*[gR]", args) or re.search(r"\s--(background|reveal)\b", args):
            continue
        block("plain `open` steals focus from the user's terminal", check="open",
              tail="Use `show <file>` (visual loops only; otherwise just describe it), "
                   "`open -g -a <App>` for apps, `open -g <url>` for URL schemes.")


SAFE_EDIT_DIRS = r"(/private)?/tmp/|/var/folders/|/scratchpad/"


def check_shell_edit(cmd):
    cmd = strip_heredocs(cmd, keep_if=r"\b(bash|sh|zsh|ssh)\b")
    tail = ("Edit existing files with the Edit tool (Write for new files). Remote files: "
            "copy local, Edit, scp back. Scratch/tmp files are exempt.")
    for m in re.finditer(r"\b(g?sed|perl|ruby)\b([^|;&\n]*?)\s-[a-zA-Z]*i\b[^|;&\n]*", cmd):
        if not re.search(SAFE_EDIT_DIRS, m.group(0)):
            block(f"in-place shell edit ({m.group(1)} -i)", check="shell-edit", tail=tail)
    for line in cmd.split("\n"):
        if "<<" not in line:
            continue
        for m in re.finditer(r"(?<![>&\d])>\s*['\"]?([~/\w.\-$]+)|\btee\s+(?!-a)['\"]?([~/\w.\-$]+)", line):
            raw = m.group(1) or m.group(2)
            path = os.path.expanduser(os.path.expandvars(raw))
            if os.path.isfile(path) and not re.search(SAFE_EDIT_DIRS, os.path.realpath(path)):
                block(f"heredoc overwrite of existing file {raw!r}", check="shell-edit", tail=tail)


def check_release(cmd):
    cmd = strip_heredocs(cmd, keep_if=r"\b(bash|sh|zsh|ssh)\b")
    if re.search(r"(?:^|[;&|(\s])HUMAN_GO=1\s", cmd):
        log_block("release-approved", "HUMAN_GO=1")
        return
    cmd = re.sub(r"(?:^|(?<=[;&|\n]))[ \t]*(?:rg|grep)\b(?:'[^']*'|\"[^\"$`]*\"|[^'\"$`();&|\n])*", " ", cmd)
    pats = [
        (r"\bgh\s+pr\s+merge\b", "merging a PR"),
        (r"\bgh\s+release\s+create\b", "creating a release"),
        (r"\b(npm|pnpm|yarn|bun)\s+publish\b|\bcargo\s+publish\b|\btwine\s+upload\b", "publishing a package"),
        (r"\bfastlane\b|\beas\s+(submit|update)\b|\baltool\b|\btestflight\b", "shipping a build to testers/stores"),
        (r"\b(vercel|netlify)\b[^;&|\n]*--prod\b", "deploying to production"),
        (r"\bgit\b[^;&|\n]*\bpush\b[^;&|\n]*\s(beta|stable|production|prod|release)(\s|$)", "pushing to a release branch"),
        (r"\bgit\b[^;&|\n]*\bpush\b[^;&|\n]*--tags\b", "pushing tags"),
        (r"discord(app)?\.com/api/webhooks|hooks\.slack\.com/", "posting to a channel"),
    ]
    for pat, what in pats:
        if re.search(pat, cmd, re.IGNORECASE):
            block(f"release gate: {what} needs the user's explicit go", check="release",
                  tail="Ask the user in one line. After their explicit yes, re-run the identical "
                       "command prefixed with HUMAN_GO=1.")
    repo = r"(?:(?:-R|--repo)[\s=]+\S+\s+)?"
    starts = (rf"\bgh\s+{repo}workflow\s+{repo}run\b|\bgh\s+{repo}run\s+{repo}rerun\b"
              r"|(?:\bgh\s+api\b|\bapi\.github\.com)[^;&|\n]*/(?:dispatches|rerun|rerun-failed-jobs)\b"
              r"|(?:^|[;&|(\n]|\b(?:bash|sh|zsh)\s)\s*[\w./~$-]*\bdeploy-beta\.sh\b")
    if re.search(starts, cmd.replace("\\\n", " ")):
        block("GitHub Actions builds cost money, so each one needs the user's yes", check="build",
              tail="First prove the change on computah or locally. Then ask the user with the platforms, the rough cost and "
                   "what was tested. After the yes, re-run with HUMAN_GO=1. One yes is one build: a retry is a new ask, "
                   "with the cause of the failure.")


DB_CLIENT = r"\b(psql|mysql|sqlite3|supabase|wrangler|turso|pg_restore)\b"


def check_kill(cmd):
    cmd = strip_heredocs(cmd, keep_if=r"\b(bash|sh|zsh)\b")
    if re.search(r"\bssh\b", cmd) and not re.search(r"\b(pkill|killall)\b[^\n]*\bssh\b", cmd):
        return
    if not re.search(r"\b(bash|sh|zsh)\s+(-\w+\s+)*-c\b", cmd):
        cmd = re.sub(r"'[^']*'|\"[^\"$`]*\"", "''", cmd)
    by_name = re.search(r"(?:^|[;&|({`'\"]|\$\(|\b(?:then|do|else|sudo|exec|xargs|nohup)\s)\s*(?:/usr/bin/)?(?:pkill|killall)(?=\s|$)", cmd, re.M)
    piped = re.search(r"\bpgrep\b[^\n]*\bkill\b|\bkill\b[^\n;]*\bpgrep\b", cmd)
    everything = re.search(r"\bkill\s+(?:-\w+\s+)*(?:--\s+)?-1(?=\s*(?:$|[;&|]))", cmd, re.M)
    if by_name or piped or everything:
        block("killing processes by name can take down the user's windows and other sessions", check="kill",
              tail="Save the PID when you start something (`echo $! > x.pid`), look at it (`ps -p PID -o command`), then `kill PID`.")


def strip_heredocs(cmd, keep_if=None):
    lines, out, i = cmd.split("\n"), [], 0
    while i < len(lines):
        line = lines[i]
        out.append(line)
        m = re.search(r"<<-?\s*['\"]?(\w+)['\"]?", line)
        if m and not (keep_if and re.search(keep_if, line)):
            end = m.group(1)
            i += 1
            while i < len(lines) and lines[i].strip() != end:
                i += 1
            if i < len(lines):
                out.append(lines[i])
        i += 1
    return "\n".join(out)


def check_force_push(cmd):
    cmd = strip_heredocs(cmd)
    if not re.search(r"\bgit\b[^|;&]*\bpush\b", cmd):
        return
    if re.search(r"\bpush\b[^|;&]*(\s-[a-zA-Z]*f[a-zA-Z]*(?=\s|$)|\s--force(?![-\w]))", cmd):
        block("git push --force / -f rewrites shared history — use --force-with-lease, "
              "or the user runs it after a literal 'yes'")
    if re.search(r"\bpush\b[^|;&]*\s\+[\w/.-]+", cmd):
        block("git push +refspec is a force-push")


def check_sql_delete(cmd):
    cmd = strip_heredocs(cmd, keep_if=DB_CLIENT)
    if not re.search(DB_CLIENT, cmd):
        return
    if re.search(r"\bdelete\s+from\b", cmd, re.IGNORECASE):
        block("DELETE through a db client — the user runs deletes themselves "
              "after typing a literal 'yes'")


DISCORD = re.compile(r"^https?://([\w-]+\.)*discord(app)?\.com(/|$)")
SEARCH = re.compile(r"^\s*(from|in|has|mentions|before|after|during|pinned|authorType)\s?:")
SAFE_KEYS = {"escape", "esc", "pageup", "pagedown", "home", "end", "up", "down", "left", "right", "arrowup",
             "arrowdown", "arrowleft", "arrowright", "backspace", "delete", "cmd+a", "cmd+f"}
SAFE_JS = re.compile(r"^[\s(]*document\.activeElement(\.(tagName|getAttribute\(['\"][\w-]+['\"]\)))?"
                     r"(\s*\|\|\s*['\"]\w*['\"])?[\s);]*$")


SAFE_CLICK = re.compile(r"^((combobox|searchbox|textbox) Search\b.*|option .*|treeitem .*|tab .*|link (?!.*\b(voice|stage)\b).*"
                        r"|button (Jump|Next|Previous|Back|Close|Clear search|Page \d+|\d+|Show Member List|Hide Member List|Pinned Messages|Threads|Jump to Present))$", re.I)


def browser_state(transcript):
    urls, refs = {}, {}
    try:
        with open(transcript, "rb") as f:
            f.seek(max(0, os.path.getsize(transcript) - 8_000_000))
            lines = f.read().decode("utf-8", "ignore").split("\n")
    except Exception:
        return urls, refs
    for line in lines:
        if '"tool_result"' not in line:
            continue
        for role, name, ref in re.findall(r'(?:\\n|")\s*([a-z]+)(?: \\"((?:(?!\\"|\\n).)*)\\")? \[(ref_\d+)\]', line):
            refs[ref] = f"{role} {name}".strip()
        if "tabId" not in line:
            continue
        for tab, url in re.findall(r'tabId (\d+): \\"(?:(?!tabId \d).)*?\\" \(\\"([a-z-]+:[^"\\]+)', line) \
                + re.findall(r'\\"tabId\\":\s*(\d+)(?:(?!tabId).)*?\\"url\\":\s*\\"([^"\\]+)', line):
            urls[int(tab)] = url
    return urls, refs


def discord_send(tool, args, urls, refs):
    steps = [(tool, args)]
    if tool == "browser_batch":
        steps = [(s.get("name", "").split("__")[-1], s.get("input") or {}) for s in args.get("actions") or [] if isinstance(s, dict)]
    urls = dict(urls)
    for name, a in steps:
        tab = a.get("tabId")
        if name == "navigate":
            url = str(a.get("url", ""))
            if url not in ("back", "forward"):
                if "://" not in url:
                    url = "https://" + url
                for t in [tab] if tab else list(urls) + [None]:
                    urls[t] = url
            continue
        if not DISCORD.match(urls.get(tab, urls.get(None, ""))):
            continue
        act, text = a.get("action"), str(a.get("text", ""))
        if name in ("form_input", "file_upload", "upload_image"):
            return f"{name} on a Discord page"
        if name == "javascript_tool" and not SAFE_JS.match(text):
            return "running a script on a Discord page"
        if act == "key" and not all(k.lower() in SAFE_KEYS for k in text.split()):
            return f"pressing {text!r} on a Discord page"
        if act == "type" and ("\n" in text or "\r" in text or not SEARCH.match(text)):
            return "typing on a Discord page"
        if "click" in str(act):
            if not a.get("ref"):
                return "clicking a spot on a Discord page (run read_page, then click by ref, so the button's real name can be checked)"
            if not SAFE_CLICK.match(refs.get(a["ref"], "")):
                return f"clicking {refs.get(a['ref'], 'something read_page has not named')!r} on a Discord page"
    return None


def check_discord_browser(data):
    args = data.get("tool_input") or {}
    global _CMD
    _CMD = data["tool_name"].split("__")[-1]
    why = discord_send(_CMD, args, *browser_state(data.get("transcript_path") or ""))
    if why:
        block(f"{why}: the user's Chrome is signed in as the user, and nothing goes out on Discord as the user", check="discord",
              tail="Send it from your bot's account, after the user's yes for that message. To search, type a query that "
                   "starts with from: or in:, run read_page, and click the suggestion by ref. Don't press Enter. "
                   "To open a channel, navigate to its address.")


def check_discord_curl(cmd):
    cmd = strip_heredocs(cmd, keep_if=r"\b(bash|sh|zsh|ssh)\b")
    for part in re.findall(r"\b(?:curl|http|xh|wget)\b[^;|\n]*(?:\\\n[^;|\n]*)*", cmd):
        if re.search(r"discord(app)?\.com/api/", part) and "/webhooks" not in part and "Authorization: Bot " not in part \
                and re.search(r"-X\s*['\"]?(POST|PUT|PATCH|DELETE)|--request|\s(-d|--data\S*|--json|-F|--form)\b|\b(POST|PUT|PATCH|DELETE)\b", part):
            block("writing to Discord without a bot token would go out as the user", check="discord",
                  tail="Send it from your bot's account, after the user's yes for that message.")


def discord_script(text):
    if re.search(r"discord\.py-self|discord\.js-selfbot|\bselfcord\b|\bselfbot\s*=\s*True", text):
        return "a library that logs in to Discord as a person"
    if re.search(r"Local Storage", text) and re.search(r"leveldb", text) and re.search(r"discord", text, re.I):
        return "reading the Discord login out of an app's storage"
    if re.search(r"\bosascript\b|System Events|\bcliclick\b", text) and re.search(r"discord", text, re.I) \
            and re.search(r"\bkeystroke\b|\bkey code\b|\bclick\b", text):
        return "typing or clicking in the Discord app"
    if re.search(r"discord(app)?\.com/api|discord(app)?\.com['\"]", text) and re.search(r"\bchannels\b", text) \
            and re.search(r"authorization", text, re.I) and not re.search(r"\bBot\b", text):
        return "calling Discord's message API without a bot token"
    return None


def check_discord_script(cmd, cwd):
    cmd_dirs = [cwd or "."] + [os.path.expanduser(d.strip("'\"")) for d in re.findall(r"\bcd\s+([^\s;&|]+)", cmd)]
    texts = [cmd]
    for name in set(re.findall(r"[~\w./@+-]+\.(?:py|js|mjs|cjs|ts|sh|rb|applescript|scpt)\b", cmd)):
        for d in cmd_dirs:
            path = os.path.realpath(os.path.join(d, os.path.expanduser(name)))
            if os.path.isfile(path) and os.path.getsize(path) < 1_000_000 and "/.claude/hooks/" not in path:
                with open(path, errors="ignore") as f:
                    texts.append(f.read())
                break
    for text in texts:
        why = discord_script(text)
        if why:
            block(f"{why} would go out as the user", check="discord",
                  tail="Send it from your bot's account, after the user's yes for that message.")


def main():
    try:
        data = json.load(sys.stdin)
    except Exception:
        sys.exit(0)
    if str(data.get("tool_name")).startswith("mcp__claude-in-chrome__"):
        check_discord_browser(data)
        sys.exit(0)
    if data.get("tool_name") != "Bash":
        sys.exit(0)
    cmd = (data.get("tool_input") or {}).get("command", "")
    if not cmd:
        sys.exit(0)
    global _CMD
    _CMD = cmd
    check_rm(cmd)
    check_sql(cmd)
    check_force_push(cmd)
    check_sql_delete(cmd)
    check_disk(cmd)
    check_secret_exfil(cmd)
    check_open(cmd)
    check_kill(cmd)
    check_shell_edit(cmd)
    check_discord_curl(cmd)
    check_discord_script(cmd, data.get("cwd"))
    check_release(cmd)
    sys.exit(0)


if __name__ == "__main__":
    main()
