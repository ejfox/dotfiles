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


DB_CLIENT = r"\b(psql|mysql|sqlite3|supabase|wrangler|turso|pg_restore)\b"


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


def main():
    try:
        data = json.load(sys.stdin)
    except Exception:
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
    check_shell_edit(cmd)
    check_release(cmd)
    sys.exit(0)


if __name__ == "__main__":
    main()
