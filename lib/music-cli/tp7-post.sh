#!/bin/zsh
# tp7-post.sh — post-pull integrity check, organize, and off-machine backup.
# Called by tp7-import.sh after every pull; safe (and useful) to run by hand.
#
#  1. INTEGRITY  truncated-download protection: a USB disconnect mid-transfer
#                leaves a wav whose RIFF header declares more bytes than exist.
#                Quarantine those — removing the name from latest/ (the
#                skip-existing ledger) makes the next connect re-pull them.
#  2. ORGANIZE   hardlink wavs into ~/tp7/by-date/YYYY-MM-DD/ (date parsed
#                from the TP-7's timestamped filenames; zero extra disk).
#                latest/recordings must keep its files — it is the dedupe
#                ledger against the device. Never move out of it, only link.
#  3. (removed 2026-10-29) The old R2 "backup" synced ALL of ~/tp7, memos
#                included, to the bucket behind the PUBLIC r2.ejfox.com domain the
#                moment a write key existed. It never succeeded; restic to computah
#                backs up ~/tp7. Nothing here uploads raw files.
#  4. MEMOS      `music tp7 memos` transcribes new spoken recordings into the
#                main vault's voicememos/, then embeds each one under "What
#                happened this week" in this week's note (created from the
#                template if missing). Verbatim; no summary. Recordings that
#                predate 2026-10-28 were seeded into the ledger as
#                "preexisting", so only new memos are touched.
#  5. PUBLISH    new jams → music.tools.ejfox.com (PUBLIC). The ONLY R2 write in
#                this pipeline. Every upload: its own notification with the public
#                URL + a row in the vault's music-published.md + an import.log line.
#                Memos never upload. See the step for the exact rules.
export PATH="/usr/local/bin:/opt/homebrew/bin:$HOME/bin:$PATH"
setopt extendedglob null_glob

TP7_ROOT="${TP7_ROOT:-$HOME/tp7}"
QUAR="$TP7_ROOT/quarantine"
BYDATE="$TP7_ROOT/by-date"
LOG="${HOME}/.local/share/music-cli/import.log"
JLOG_DIR="${HOME}/.local/share/usage-logs/music"
mkdir -p "$JLOG_DIR"

log()  { echo "[$(date '+%F %T')] post: $1" >> "$LOG"; }
jlog() {
  local evt="$1"; shift
  local extra="" kv
  for kv in "$@"; do extra+=",\"${kv%%=*}\":\"${kv#*=}\""; done
  echo "{\"ts\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\",\"src\":\"music\",\"evt\":\"$evt\"$extra}" \
    >> "$JLOG_DIR/$(date +%F).jsonl"
}

# --- 1. integrity: quarantine truncated wavs (actual bytes < RIFF declared) ---
quarantined=0
for f in "$TP7_ROOT"/*/recordings/*.wav "$TP7_ROOT"/*/recordings/*.WAV; do
  [[ -f "$f" ]] || continue
  actual=$(stat -f%z "$f" 2>/dev/null || echo 0)
  if [[ "$actual" -lt 44 ]]; then           # smaller than a bare RIFF+fmt header
    declared=99999999
  else
    riff=$(od -An -t u4 -j 4 -N 4 "$f" 2>/dev/null | tr -d ' ')
    [[ -z "$riff" ]] && riff=0
    [[ "$riff" -eq 4294967295 ]] && continue  # RF64/streaming sentinel — can't judge
    declared=$(( riff + 8 ))
  fi
  # exactly 8 bytes "short" = a writer that stored the file size (not size-8) in the RIFF field. The file is
  # complete; quarantining it caused an endless re-pull loop (2026-10-04). tp7-pull now verifies every download
  # against the device's size, so this check is a second line of defense for real truncations only.
  [[ $(( declared - actual )) -eq 8 ]] && continue
  if [[ "$actual" -lt "$declared" ]]; then
    mkdir -p "$QUAR"
    mv "$f" "$QUAR/"
    quarantined=$((quarantined+1))
    log "QUARANTINED truncated: ${f##*/} (actual=$actual declared=$declared)"
    jlog wav_quarantined file="${f##*/}" actual="$actual" declared="$declared"
  fi
done
if [[ $quarantined -gt 0 ]]; then
  osascript -e "display notification \"$quarantined truncated file(s) quarantined — will re-pull on next connect\" with title \"TP-7 import\" sound name \"Basso\"" 2>/dev/null
fi

# --- 2. organize: hardlink into by-date/YYYY-MM-DD/ ---
linked=0
for f in "$TP7_ROOT"/*/recordings/*.wav "$TP7_ROOT"/*/recordings/*.WAV; do
  [[ -f "$f" ]] || continue
  name="${f##*/}"
  if [[ "$name" =~ '^([0-9]{4}-[0-9]{2}-[0-9]{2})_' ]]; then
    d="$match[1]"
  else
    d=$(stat -f %Sm -t %Y-%m-%d "$f" 2>/dev/null) || continue
  fi
  dst="$BYDATE/$d/$name"
  if [[ -e "$dst" ]]; then
    [[ "$f" -ef "$dst" ]] && continue                     # already this inode
    if cmp -s "$f" "$dst"; then continue; fi              # same content elsewhere (legacy dup)
    dst="$BYDATE/$d/${name%.*}-dup.${name##*.}"           # same name, different audio — keep both
    [[ -e "$dst" ]] && continue
    jlog organize_collision file="$name" date="$d"
  fi
  mkdir -p "$BYDATE/$d"
  ln "$f" "$dst" 2>/dev/null && linked=$((linked+1))
done
[[ $linked -gt 0 ]] && { log "organized $linked file(s) into by-date/"; jlog organize_ok linked="$linked"; }

# --- 3. (removed 2026-10-29): no raw R2 sync; see header. restic to computah backs up ~/tp7. ---

# --- 4. memos: transcribe new speech -> vault, embed in this week's note ---
# Absolute path: $HOME/bin/music is a stale May copy without `tp7 memos`.
MUSIC="$HOME/.dotfiles/bin/music"
MLEDGER="$HOME/.local/share/music-cli/memos-ledger.tsv"
VAULT="$HOME/Library/Mobile Documents/iCloud~md~obsidian/Documents/ejfox"
if [[ -x "$MUSIC" ]]; then
  touch "$MLEDGER"
  before=$(wc -l < "$MLEDGER" | tr -d ' ')
  "$MUSIC" tp7 memos >/dev/null 2>>"$LOG" || { log "memos: transcribe FAILED"; jlog memos_fail; }
  new_notes=( ${(f)"$(tail -n +$((before+1)) "$MLEDGER" | awk -F'\t' '$2=="speech"{print $3}')"} )
  # each memo goes in the week it was RECORDED (note names start YYYY-MM-DD; the broken TP-7 clock is
  # already mapped to today by `music tp7 memos`), not the week it happened to be imported
  for n in $new_notes; do
    d="${${n:t}[1,10]}"
    wk=$(date -j -f %F "$d" +%G-%V 2>/dev/null) || wk=$(date +%G-%V)
    week="$VAULT/week-notes/$wk.md"
    if [[ ! -f "$week" ]]; then
      sed "s/{{date:YYYY-WW}}/$wk/g" "$VAULT/templates/weekly.md" > "$week"
      log "memos: created week note $wk from template"
    fi
    embed="![[voicememos/${${n:t}%.md}]]"
    grep -qF "$embed" "$week" && continue
    # template weeks: insert above "## What I made" (the human section). Other layouts (e.g. the
    # reconstructed backfill weeks): append under an "## In my own words" heading, added once.
    if grep -q '^## What I made' "$week"; then
      E="$embed" awk '/^## What I made/ && !done {printf "%s\n\n", ENVIRON["E"]; done=1} {print}' "$week" > "$week.tmp" && mv "$week.tmp" "$week"
    else
      grep -q '^## In my own words' "$week" || print -- $'\n## In my own words (TP-7 memos)\n' >> "$week"
      print -- "$embed" >> "$week"
    fi
    # read it back: macOS can refuse the vault to launchd, and this used to log success anyway (2026-12-24)
    if grep -qF "$embed" "$week"; then
      log "memos: ${n:t} -> week-notes/$wk.md"
      jlog memos_ok week="$wk"
    else
      memo_fails=$(( ${memo_fails:-0} + 1 ))
      log "memos: FAILED to embed ${n:t} in week-notes/$wk.md"
      jlog memos_embed_fail week="$wk"
    fi
  done
  if (( ${memo_fails:-0} )); then
    osascript -e "display notification \"$memo_fails memo(s) transcribed but not added to the week note. Tell Claude.\" with title \"TP-7 import\" sound name \"Basso\"" 2>/dev/null
  fi
else
  log "memos skipped: $MUSIC missing"
fi

# --- 5. publish: new TP-7 jams -> music.tools.ejfox.com (PUBLIC) ---
# Auto-publish every new jam (2026-10-29), and be very clear about every single file ever
# uploaded: no secret uploads. So this is the ONLY R2 write in the pipeline, and every
# upload gets: its own notification with the public URL, a row in the vault's music-published.md,
# and an import.log line. A failed upload notifies too.
# What qualifies: recordings that arrived in THIS run (new ledger lines) judged "instrumental" by step 4,
# at least 30 s long, and passing every privacy layer below: not from the TP-7's memo folder, never
# judged speech/noise, no voicememos note, and a WHOLE-FILE transcription with <= 12 real words.
# Anything that fails the last check is HELD (publish-held.tsv + notification), never auto-retried.
PUBLOG="$VAULT/music-published.md"
PLEDGER="$HOME/.local/share/music-cli/published.tsv"   # wav <TAB> r2 key <TAB> published at
# plain notification. (A Hammerspoon click-to-open version hung forever in `hs -c`, blocking the
# whole run for 28 min on 2026-10-29; the list's ✕ remove links still go through Hammerspoon.)
pnotify() { osascript -e "display notification \"$1\" with title \"TP-7 → music.tools (public)\" sound name \"$2\"" 2>/dev/null; }
# persistent: a notification is easy to miss when EJ is away, so every publish/hold also leaves a
# Things to-do in Today that stays until he checks it off.
things_todo() {   # $1 title, $2 notes
  local q=$(python3 -c 'import sys, urllib.parse as u; print(u.urlencode({"title": sys.argv[1], "notes": sys.argv[2], "when": "today"}, quote_via=u.quote))' "$1" "$2")
  open -g "things:///add?$q" 2>/dev/null
}
r2_put() {   # $1 local mp3, $2 key. wrangler's existing Cloudflare login; no extra R2 token.
  # launchd runs us from /, and wrangler 4.9x writes .wrangler/cache in its cwd ("Missing /.wrangler/cache",
  # 2026-11-17). Run it from a writable dir; $1 is made absolute first so the cd can't break it.
  local f="${1:A}"
  ( cd "$HOME/.local/share/music-cli" && wrangler r2 object put "ejfox-personal/$2" --file "$f" --content-type audio/mpeg --remote ) >/dev/null 2>>"$LOG"
}
# Two inputs = one 4-channel wav: 1+2 are the first input's L/R, 3+4 the second's. ffmpeg guesses "4.0"
# surround and folds the second input to mono, so mix the pairs evenly. Kept outside ~/tp7 so the
# archive doesn't upload it. Prints the path to use; other files pass straight through.
MIXDIR="$HOME/Music/tp7-multitrack"
both_mix() {   # $1 wav
  local ch=$(ffprobe -v error -select_streams a:0 -show_entries stream=channels -of csv=p=0 "$1" 2>>"$LOG")
  [[ "$ch" == <1-> ]] || return 1   # can't tell how many inputs: fail, never upload a guess
  [[ "$ch" == 4 ]] || { print -r -- "$1"; return 0; }
  local out="$MIXDIR/${1:t:r}-both.wav"
  if [[ ! -s "$out" ]]; then
    mkdir -p "$MIXDIR"
    nice -n 19 ffmpeg -loglevel error -y -i "$1" -af 'pan=stereo|c0=0.5*c0+0.5*c2|c1=0.5*c1+0.5*c3' \
      -c:a pcm_s24le -f wav "$out.partial" </dev/null 2>>"$LOG" && mv "$out.partial" "$out" || { rm -f "$out.partial"; return 1; }
  fi
  print -r -- "$out"
}
if [[ -x "$MUSIC" && -n "${before:-}" ]]; then
  # every new two-input recording gets a mix to listen to, published or not
  for base in ${(f)"$(tail -n +$((before+1)) "$MLEDGER" | cut -f1)"}; do
    [[ -f "$TP7_ROOT/latest/recordings/$base" ]] || continue
    both_mix "$TP7_ROOT/latest/recordings/$base" >/dev/null || log "MIX FAILED $base"
  done
  PENDING="$HOME/.local/share/music-cli/publish-pending.txt"   # failed uploads, retried every run
  touch "$PLEDGER" "$PENDING"
  HELD="$HOME/.local/share/music-cli/publish-held.tsv"   # wav <TAB> words heard <TAB> when; never auto-retried
  touch "$HELD"
  jams=( ${(fu)"$( { tail -n +$((before+1)) "$MLEDGER" | awk -F'\t' '$2=="instrumental"{print $1}'; cat "$PENDING"; } )"} )
  for base in $jams; do
    wav="$TP7_ROOT/latest/recordings/$base"
    [[ -f "$wav" ]] || continue
    # --- privacy layers (never leak private notes and voice memos) ---
    [[ -e "$TP7_ROOT/cli-memo/$base" ]] && continue                          # TP-7 memo folder: never
    awk -F'\t' -v b="$base" '$1==b && $2!="instrumental"{f=1} END{exit !f}' "$MLEDGER" && continue  # ever judged speech/noise
    awk -F'\t' -v b="$base" '$1==b{f=1} END{exit !f}' "$HELD" && continue     # held for EJ: never auto-retry
    awk -F'\t' -v b="$base" '$1==b{f=1} END{exit !f}' "$PLEDGER" && continue  # already published
    [[ "$base" =~ '^([0-9]{4}-[0-9]{2}-[0-9]{2})_([0-9]{2})([0-9]{2})' ]] || continue
    d="$match[1]"; hhmm="$match[2]$match[3]"
    secs=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$wav" 2>/dev/null)
    secs=${secs%.*}
    (( ${secs:-0} >= 30 )) || continue
    grep -rqF -- "${base%.*}" "$VAULT/voicememos" 2>>"$LOG"
    case $? in
      0) continue ;;   # has a transcript note
      1) ;;            # read every note, no match
      *) log "PUBLISH DEFERRED $base: couldn't read voicememos/ to check it's private (will retry next plug-in)"
         jlog publish_fail wav="$base" why="voicememos unreadable"
         pnotify "NOT published: $base. Couldn't read your voice memos to check it's private; retrying next plug-in." "Basso"
         grep -qxF "$base" "$PENDING" || print -- "$base" >> "$PENDING"
         continue ;;
    esac
    # last gate: the whole-file word count step 4 recorded (ledger column 4). Missing, unchecked,
    # or 5+ real words = held, not published. (Replaces a second whisper pass, 2026-10-31.)
    heard=$(awk -F'\t' -v b="$base" '$1==b{w=$4} END{print w}' "$MLEDGER")
    if [[ "$heard" != <-> ]] || (( heard >= 5 )); then
      printf '%s\t%s\t%s\n' "$base" "${heard:-unchecked}" "$(date '+%F %H:%M')" >> "$HELD"
      log "HELD (not published) $base: talking detected (${heard:-unchecked} words)"
      jlog publish_held wav="$base" words="${heard:-unchecked}"
      pnotify "Held, NOT published: $base has talking in it (${heard:-?} words). Tell Claude if it's fine to post." "Basso"
      things_todo "Held rec ${base[1,10]}" \
        "$base: ${heard:-?} words heard. It stays private unless you tell Claude to publish it."
      grep -vxF "$base" "$PENDING" > "$PENDING.tmp"; mv "$PENDING.tmp" "$PENDING"
      continue
    fi
    # real recording date: the TP-7 clock ran exactly 14001 days fast until it was set
    (( ${d[1,4]} > $(date +%Y) )) && d=$(date -j -v-14001d -f %F "$d" +%F)
    key="music/tp7/${d}-${hhmm}.mp3"
    n=2
    head_ok=0
    while true; do
      http_code=$(curl -s -o /dev/null -w '%{http_code}' -m 10 -I "https://r2.ejfox.com/$key")
      if [[ "$http_code" == 404 ]]; then
        head_ok=1
        break
      elif [[ "$http_code" == 200 ]]; then
        key="music/tp7/${d}-${hhmm}-$n.mp3"; n=$((n+1))                        # never overwrite
      else
        log "PUBLISH DEFERRED $base: HEAD $key returned HTTP ${http_code:-000} (won't risk overwrite; will retry next plug-in)"
        jlog publish_fail wav="$base" key="$key" http="${http_code:-000}"
        pnotify "NOT published: $base. Could not verify R2 key (HTTP ${http_code:-000}); retrying next plug-in." "Basso"
        grep -qxF "$base" "$PENDING" || print -- "$base" >> "$PENDING"
        break
      fi
    done
    (( head_ok )) || continue
    url="https://r2.ejfox.com/$key"
    len=$(printf '%d:%02d' $((secs / 60)) $((secs % 60)))
    mp3="/tmp/tp7-publish-$$.mp3"
    if src=$(both_mix "$wav") && ffmpeg -loglevel error -y -i "$src" -codec:a libmp3lame -b:a 320k "$mp3" </dev/null && r2_put "$mp3" "$key"; then
      now=$(date '+%F %H:%M')
      printf '%s\t%s\t%s\n' "$base" "$key" "$now" >> "$PLEDGER"
      if [[ ! -f "$PUBLOG" ]]; then
        print -- "# Music published to music.tools.ejfox.com" > "$PUBLOG"
        print -- "" >> "$PUBLOG"
        print -- "Every file the TP-7 pipeline has ever uploaded. These are PUBLIC. Written by tp7-post.sh; nothing uploads without a row here." >> "$PUBLOG"
        print -- "Listen, and if one shouldn't be up, click **✕ remove**: it comes down from R2, the row gets struck, and that recording is never uploaded again." >> "$PUBLOG"
        print -- "" >> "$PUBLOG"
        print -- "| published | recorded | length | listen | remove | source wav |" >> "$PUBLOG"
        print -- "|---|---|---|---|---|---|" >> "$PUBLOG"
      fi
      print -- "| $now | $d ${hhmm[1,2]}:${hhmm[3,4]} | $len | [▶ listen]($url) | [✕ remove](hammerspoon://tp7-unpublish?key=$key) | $base |" >> "$PUBLOG"
      log "PUBLISHED (public) $base -> $url ($len)"
      jlog published wav="$base" key="$key" len="$len"
      pnotify "Published $d ${hhmm[1,2]}:${hhmm[3,4]} jam ($len). Listen or remove: music-published.md in your vault." "Glass"
      things_todo "Jam $(date -j -f %F "$d" '+%b %-d') $(date -j -f %H%M "$hhmm" '+%-I:%M%p' | tr -d M | tr AP ap) ok?" \
        "Listen: $url"$'\n'"Remove: hammerspoon://tp7-unpublish?key=$key"$'\n'"Full list: music-published.md in the vault"
      grep -vxF "$base" "$PENDING" > "$PENDING.tmp"; mv "$PENDING.tmp" "$PENDING"
    else
      log "PUBLISH FAILED $base (nothing went public; will retry next plug-in)"
      jlog publish_fail wav="$base"
      pnotify "NOT published: $base. Upload failed, nothing went public. Retrying next plug-in." "Basso"
      grep -qxF "$base" "$PENDING" || print -- "$base" >> "$PENDING"
    fi
    rm -f "$mp3"
  done
fi

# 6. ARCHIVE  copy anything new to the PRIVATE ejfox-archive bucket (2026-11-18: archive
#             automatically, more regularly). Detached so the import isn't held up by the upload.
/bin/zsh "$HOME/.local/share/music-cli/tp7-archive.sh" </dev/null >/dev/null 2>&1 &!
