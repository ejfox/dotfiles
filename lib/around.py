"""around: what the bigger screens already know, for pixel scenes.

    computah()        the ambient page's data.json on the PC, or skip. fresh(d, "planes", 600) -> its value or None
    private(lines)    drops money, relationship and excluded lines. The glass is on stream: use it on anything written by people
    agenda()          today's and the week's events, saved by busy-push (it holds the calendar permission)
"""
import json
import os
import subprocess
import time

from pixelkit import ascii, sh, skip

STATE = os.path.expanduser("~/.local/state/pixel")
FILTER = '. "$HOME/.dotfiles/lib/motd-private.sh"; strip_private | grep -viF -f "$HOME/.local/share/workbench/exclude.txt"'


def private(lines):
    """The lines that are fine to show. None at all if either word list can't be read."""
    if not os.path.getsize(os.path.expanduser("~/.local/share/workbench/exclude.txt")):
        return []
    r = subprocess.run(["bash", "-c", "set -o pipefail; " + FILTER], input="\n".join(lines) + "\n",
                       capture_output=True, text=True, timeout=5)
    if r.returncode or r.stderr:
        return []
    return [l for l in r.stdout.splitlines() if l.strip()]


def computah():
    raw = sh(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=4", "computah",
              "curl -s -m 5 http://localhost:7871/data.json"], timeout=12)
    try:
        return json.loads(raw)
    except ValueError:
        skip("the ambient page's service didn't answer")


def fresh(d, name, secs):
    part = d.get(name) or {}
    if time.time() - part.get("at", 0) > secs:
        return None
    return part.get("is")


def agenda():
    """[(start, end, title)] still to come, soonest first."""
    try:
        with open(f"{STATE}/agenda.json") as f:
            d = json.load(f)
    except (OSError, ValueError):
        skip("no agenda yet")
    if time.time() - d["at"] > 7200:
        skip("agenda is over 2 hours old")
    titles = set(private([e[2] for e in d["events"]]))
    return [(s, e, ascii(t)) for s, e, t in d["events"] if e > time.time() and t in titles]


def rex_tabs():
    """[(tab, active, [pane names])] in the first Rex session. Empty when Rex isn't running."""
    app = os.path.expanduser("~/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex")
    try:
        name = json.loads(sh([app, "ls", "--json"]))["sessions"][0]["label"]
        d = json.loads(sh([app, "window", "list", "-s", name, "--json"]))
    except (ValueError, KeyError, IndexError):
        return []
    tabs = [(w.get("label") or "tab", w["window_id"] == d["active_window_id"],
             [b.get("label") or "" for l in w["layers"] for b in l["blocks"]]) for w in d["windows"]]
    names = [t[0] for t in tabs] + [p for t in tabs for p in t[2] if p]
    fine = set(private(names)) if names else set()
    return [(t if t in fine else "tab", on, [p if p in fine else "" for p in panes]) for t, on, panes in tabs]
