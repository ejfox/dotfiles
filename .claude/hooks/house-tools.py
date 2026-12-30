#!/usr/bin/env python3
"""PreToolUse (Bash|Write|Edit): never blocks. Points agents at tools that already exist, and speaks up when they loop.

Cleaned copy, generated. Off by default: register it in ~/.claude/settings.json."""
import json
import os
import re
import sys
import time

STATE = os.path.expanduser("~/.claude/hooks/state/house-tools")
TOOLS = [
    ("audio levels", r"acompressor=|alimiter=|dynaudnorm|speechnorm|sidechaincompress|compand=|loudnorm=(?!.*print_format=json.*-f null)",
     r"vidkit|\blevel \S|yt-polish",
     "Voice levels, compression, limiting, ducking music: `level FILE [--bed MUSIC] [--lufs -16]` for raw talking, or "
     "`vidkit.levels` in a build script. A finished YouTube export: `yt-polish FILE`. No denoise, and no limiter "
     "release under 300 ms on a voice."),
    ("captions", r"drawtext=|\bsubtitles=|force_style=", r"vidkit",
     "Captions and labels on video: `vidkit.text` (`caption`, `label`, `cite`). the user's look is a halo, never drawtext, "
     "strokes or boxes."),
    ("transcription", r"WhisperModel\(|\bwhisperx [^|;]*\.\w|import whisper\b", r"vidkit",
     "Word timings and transcript checks: `vidkit.whisper` (`words`, `find`, `qc`), run on computah. Word ends come "
     "early, so cut with `audio.onset` and `audio.snap_end`."),
    ("cutout", r"chromakey=|colorkey=|\brembg\b|backgroundremover|MatAnyone|RobustVideoMatting|BiRefNet|selfie_segmentation", r"vidkit|\bcutout \S",
     "Cutting a person out of video: `cutout clip.mov [start end] [-o me.mov]`, or `vidkit.cutout` in a build script. computah "
     "does it, and a ProRes 4444 with a transparent background comes back. For one still photo, rembg is fine."),
]
FFMPEG = re.compile(r"(?:^|[\s|(\"'`/])ffmpeg[\"']?[\s,]")
MENU = ("Have you seen our recipes? You're running ffmpeg, and these already exist: `level` (even out and master talking, "
        "duck music), `yt-polish` (finished YouTube export), `cutout` (a person off their background), `over` (that cutout on top of anything), `tape` (VHS damage), `vidkit` (whole-word cuts, halo captions, loudness, speed ramps, "
        "datamosh, contact sheets, computah renders). Skills: best-of-excerpts (talking clips and verticals), beat-montage, ytp, "
        "supercut, web-capture, stem-split. A quick probe or convert is fine as is; for an edit, use one of these.")
HOME_OF_TOOLS = re.compile(r"/code/vidkit/|/\.claude/(hooks|skills)/|/bin/(level|yt-polish|cutout|over|tape)$|\.md$")
READING = re.compile(r"^\s*(rg|grep|git|cat|head|tail|sed -n|less|ls|find|bat|which|command -v|type|pgrep|ps|mdfind)\b")
TAIL = " Details: the `vidkit` skill. If it can't do what you need, extend it there rather than writing another copy."


WAITING = re.compile(r"\bsleep \d{2,}|\b(?:until|while|seq)\b.*\bsleep\b", re.S)
WAITS, ROUNDS = 3, 12


def loops(data, st):
    ti, tool = data.get("tool_input") or {}, data.get("tool_name")
    if tool == "Bash":
        st["ran"] = st.get("ran", 0) + 1
        if ti.get("run_in_background") or not WAITING.search(ti.get("command") or ""):
            return None
        n = st["waits"] = st.get("waits", 0) + 1
        if n < WAITS or (n - WAITS) % 10:
            return None
        return ("waiting", f"That's {n} times you've stopped to wait on something. Every look costs a turn. Start ONE background command "
                "(`run_in_background: true`) that ends when the job does, and you'll be told: `wait-for run.log 'DONE'`, "
                "`wait-for 'pc:renders\\x\\run.log' 'DONE' 90` for computah, `wait-for vps:/path.log 'built'`, `wait-for pid:4242`. "
                "It also stops on a crash. Meanwhile do other work, or end your turn.")
    path = ti.get("file_path") or ""
    if not path or path.endswith(".md"):
        return None
    f = st.setdefault("files", {}).setdefault(path, [0, -1])
    if f[1] == st.get("ran", 0):
        return None
    f[0], f[1] = f[0] + 1, st.get("ran", 0)
    if f[0] % ROUNDS:
        return None
    return ("rounds", f"Round {f[0]} of edit-and-run on {os.path.basename(path)}. Is it converging? Before the next edit: write down everything "
            "still wrong, fix it all in one batch, then check once. If the same problem has survived three tries, the approach is "
            "wrong: read the source or docs, try a different way, or tell the user what's stuck.")


def work_in(data):
    ti = data.get("tool_input") or {}
    if data.get("tool_name") == "Bash":
        parts = re.split(r"\n|;|&&|\|\|", ti.get("command") or "")
        return "\n".join(p for p in parts if not READING.match(p))
    if HOME_OF_TOOLS.search(ti.get("file_path") or ""):
        return ""
    return ti.get("content") or ti.get("new_string") or ""


def matches(data):
    text = work_in(data)
    found = [(name, say) for name, hand, fine, say in TOOLS if re.search(hand, text) and not re.search(fine, text)]
    if not found and FFMPEG.search(text) and "vidkit" not in text:
        found = [("ffmpeg", MENU)]
    return found


def state_path(data):
    who = re.sub(r"[^A-Za-z0-9_-]", "", f"{data.get('session_id') or 'x'}-{data.get('agent_id') or 'main'}")
    return os.path.join(STATE, who + ".json")


def read_state(path):
    try:
        with open(path) as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return {}


def write_state(path, st):
    os.makedirs(STATE, exist_ok=True)
    if not os.path.exists(path):
        for f in os.scandir(STATE):
            if time.time() - f.stat().st_mtime > 3 * 86400 or (not f.name.endswith(".json") and time.time() - f.stat().st_mtime > 60):
                os.remove(f.path)
    tmp = f"{path}.{os.getpid()}"
    with open(tmp, "w") as fh:
        json.dump(st, fh)
    os.replace(tmp, path)


def test():
    bash = lambda c: dict(tool_name="Bash", tool_input=dict(command=c))
    write = lambda p, c: dict(tool_name="Write", tool_input=dict(file_path=p, content=c))
    hit = lambda d: [n for n, _ in matches(d)]
    assert hit(bash("ffmpeg -i a.wav -af acompressor=ratio=3,alimiter=limit=.9 b.wav")) == ["audio levels"]
    assert hit(write("/x/build.py", 'af = "loudnorm=I=-16"')) == ["audio levels"]
    assert hit(write("/x/build.py", "drawtext=text=hi")) == ["captions"]
    assert hit(write("/x/t.py", "m = WhisperModel('medium.en')")) == ["transcription"]
    assert hit(write("/x/m.py", "from rembg import remove")) == ["cutout"]
    assert hit(bash("ffmpeg -i a.mov -vf chromakey=green b.mov")) == ["cutout"]
    assert hit(bash("cutout take.mov 1:05 1:20 -o me.mov")) == []
    assert hit(bash("cd /x && ffmpeg -i a.mov b.mp4")) == ["ffmpeg"]
    assert hit(write("/x/cut.py", 'run(["ffmpeg", "-i", src])')) == ["ffmpeg"]
    assert hit(bash("ffmpeg -i a.mp4 -af loudnorm=I=-16:print_format=json -f null -")) == ["ffmpeg"]
    for quiet in (bash("rg -n 'acompressor=|alimiter=' ~/code"), bash("level a.m4a --lufs -16"), bash("ls -la"),
                  bash("which ffmpeg whisperx; rg ffmpeg ~/code; pgrep -lf 'blender|ffmpeg'"),
                  bash("cd ~/x && git commit -m 'drop drawtext= captions'"),
                  write("/x/b.py", "from vidkit import audio\nf = audio.loudnorm(p) + ',alimiter=limit=.8'"),
                  write("/Users/[^/]+/code/vidkit/vidkit/levels.py", "acompressor=ratio=3"), write("/x/notes.md", "acompressor=")):
        assert hit(quiet) == [], quiet
    st, said = {}, []
    wait = dict(tool_name="Bash", tool_input=dict(command="sleep 30; cat x.log"))
    for _ in range(14): said.append(loops(wait, st))
    assert [i + 1 for i, s in enumerate(said) if s] == [3, 13]
    assert not loops(dict(tool_name="Bash", tool_input=dict(command="until x; do sleep 5; done", run_in_background=True)), st)
    st, said, edit = {}, [], write("/x/a.py", "x")
    for _ in range(12): said.append(loops(edit, st)); loops(edit, st); loops(bash("python a.py"), st)
    assert [i + 1 for i, s in enumerate(said) if s] == [12], said
    print("house-tools ok")


def main():
    if os.path.exists(STATE + ".off"):
        return
    data = json.load(sys.stdin)
    path = state_path(data)
    st = read_state(path)
    told = st.setdefault("told", [])
    found = [(n, s) for n, s in matches(data) if n not in told]
    new = [n for n, _ in found]
    told += new
    loop = loops(data, st)
    write_state(path, st)
    text = []
    if found:
        line = "◆ " + " ".join(s for _, s in found)
        if new != ["ffmpeg"]:
            line = "◆ the user already has a tool for this. " + " ".join(s for _, s in found) + TAIL
        text.append(line)
    if loop:
        new.append(loop[0])
        text.append("◆ " + loop[1])
    if not text:
        return
    text = "\n".join(text)
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": text}}))
    log = os.path.expanduser("~/.local/share/usage-logs/claude/house-tools.jsonl")
    with open(log, "a") as fh:
        fh.write(json.dumps(dict(ts=int(time.time()), session=(data.get("session_id") or "")[:8], told=new)) + "\n")


if __name__ == "__main__":
    if "--test" in sys.argv:
        test()
        sys.exit(0)
    try:
        main()
    except Exception:
        pass
