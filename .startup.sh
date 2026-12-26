#!/bin/bash
################################################################################
# ~/.startup.sh - Ultra-fast terminal startup with intelligent caching
################################################################################
# Robust, fault-tolerant MOTD with graceful degradation.
# If anything fails, skip it and keep going.
#
# TIMING: Cold ~4s (5 parallel fetchers, mirror API call) | Warm ~1-2s
################################################################################

# === SAFETY & CONFIG ===
set +e  # Don't exit on error - graceful degradation
exec 2>/dev/null  # Silence all stderr (remove for debugging)

# PRECACHE MODE (STARTUP_PRECACHE=1, launchd com.ejfox.motd-precache): warm
# every cache — fetchers, the mirror line, today's CIPHER oracle — silently,
# and skip the interactive side effects (morning ritual, watchers, pixel).
PRECACHE="${STARTUP_PRECACHE:-}"
[ -n "$PRECACHE" ] && exec >/dev/null

# PANE MODE (Rex or tmux): draw straight from the caches the precache job keeps
# warm. No network, no waiting, no morning prompt, no pixel scene.
PANE="${REX_BLOCK:-$TMUX}"
[ -n "$PRECACHE" ] && PANE=""

# Skip if zen mode active (the display, not the cache warming)
[ -z "$PRECACHE" ] && [ -f "/tmp/.zen-mode-state" ] && exit 0

# Ctrl-C to skip
trap 'exit 0' INT

# Cache setup
CACHE_DIR="/tmp/startup_cache"
CIPHER_CACHE="$HOME/.cache/cipher"
mkdir -p "$CACHE_DIR" "$CIPHER_CACHE" 2>/dev/null || exit 0

# Validate cache dir is writable
[ -w "$CACHE_DIR" ] || exit 0

# Cache TTLs (minutes)
TTL_STATS=30
TTL_TASKS=15
TTL_CALENDAR=15
TTL_MIRROR=15
TTL_NETWORK=1

# Source optional libs
source "$HOME/.dotfiles/lib/mystical-symbols.sh" 2>/dev/null || true

################################################################################
# UTILITIES
################################################################################

# Check if cache file is fresh (exists, non-empty, within TTL)
cache_ok() {
  local file="$1" ttl="$2"
  [ -f "$file" ] && [ -s "$file" ] && \
    [ -z "$(find "$file" -mmin +"$ttl" 2>/dev/null)" ]
}

# Safe read - returns empty if file missing/unreadable
safe_read() {
  [ -f "$1" ] && [ -r "$1" ] && cat "$1" 2>/dev/null
}

# Safe number extraction - returns 0 if not numeric
safe_num() {
  local val="$1"
  [[ "$val" =~ ^-?[0-9]+\.?[0-9]*$ ]] && echo "$val" || echo "0"
}

# Validate JSON file before reading
json_ok() {
  [ -f "$1" ] && [ -s "$1" ] && jq empty "$1" 2>/dev/null
}

# Safe JSON extraction with default
json_get() {
  local file="$1" path="$2" default="${3:-0}"
  if json_ok "$file"; then
    local val=$(jq -r "$path // empty" "$file" 2>/dev/null)
    [ -n "$val" ] && echo "$val" || echo "$default"
  else
    echo "$default"
  fi
}

# Atomic write - write to tmp then move (prevents partial reads)
atomic_write() {
  local file="$1" content="$2"
  local tmp="${file}.tmp.$$"
  echo "$content" > "$tmp" 2>/dev/null && mv "$tmp" "$file" 2>/dev/null
  rm -f "$tmp" 2>/dev/null
}

# Cleanup stale temp files older than 1 hour
cleanup_stale() {
  find "$CACHE_DIR" -name "*.tmp.*" -mmin +60 -delete 2>/dev/null &
}
cleanup_stale

################################################################################
# HEADER
################################################################################
# One grid: icon, label, then text, in a 12-column gutter.
# One accent (vulpes base_bright) for the icons; everything else is the terminal's own
# foreground, plain or dim, so it reads in dark and light mode.
PINK=$'\033[38;2;255;39;125m' DIM=$'\033[2m' BOLD=$'\033[1m' OFF=$'\033[0m'
GUTTER=12
read -r _ COLS < <(stty size </dev/tty)
WIDTH=$(( ${COLS:-80} < 78 ? ${COLS:-80} : 78 ))

# row <icon> <label> [style]: prints stdin beside the label, wrapped to the column.
# Placed by cursor column because icon widths vary between fonts.
row() {
  local icon="$1" label="$2" style="$3" line
  LC_ALL=en_US.UTF-8 /usr/bin/fold -s -w $((WIDTH - GUTTER)) | while IFS= read -r line; do
    printf '%s%s%s\033[4G%s%s%s\033[%dG%s%s%s\n' "$PINK" "$icon" "$OFF" "$DIM" "$label" "$OFF" \
      $((GUTTER + 1)) "$style" "$line" "$OFF"
    icon="" label=""
  done
}

if [ -z "$PRECACHE" ]; then
  today_long=$(date '+%A, %B %-d')
  printf '\n%s%s%s  %s%s%s\033[%dG%s%s%s\n' "$BOLD" "$today_long" "$OFF" \
    "$PINK" "$(get_moon_icon)" "$OFF" $((WIDTH - 4)) "$DIM" "$(date '+%H:%M')" "$OFF"
  printf '%s%s%s\n\n' "$DIM" "$(printf '─%.0s' $(seq "$WIDTH"))" "$OFF"
fi


################################################################################
# NETWORK CHECK (gates API calls)
################################################################################
if [ -n "$PANE" ] || cache_ok "$CACHE_DIR/network" $TTL_NETWORK; then
  ONLINE=$(safe_read "$CACHE_DIR/network")
else
  timeout 1 curl -fsSL -o /dev/null https://1.1.1.1 2>/dev/null && ONLINE=0 || ONLINE=1
  atomic_write "$CACHE_DIR/network" "$ONLINE"
fi
ONLINE=$(safe_num "$ONLINE")

################################################################################
# BACKGROUND FETCHERS (parallel, non-blocking)
################################################################################

fetch_stats() {
  cache_ok "$CACHE_DIR/stats" $TTL_STATS && return 0
  [ "$ONLINE" -eq 0 ] || return 0

  local mt rt stats
  # TODO: ejfox.com/api/monkeytype returns {"typingStats":null} — upstream broken (May 2026)
  mt=$(timeout 2 curl -fsSL https://ejfox.com/api/monkeytype 2>/dev/null | jq -r '.typingStats.bestWPM // empty' 2>/dev/null)
  rt=$(timeout 2 curl -fsSL https://ejfox.com/api/rescuetime 2>/dev/null | jq -r '.week.summary.productive | "\(.time.hoursDecimal | round)h"' 2>/dev/null | grep '^[0-9]')

  [ -n "$mt" ] && mt=$(printf '%.0f' "$mt")
  stats="${rt:+$rt productive   }${mt:+$mt wpm}"
  [ -n "$stats" ] && atomic_write "$CACHE_DIR/stats" "$stats"
}

# My commits per day for 14 days, all local repos: one bar a day, then today's count.
# Local git, because ejfox.com/api/github stops at 15 commits per repo.
fetch_commits() {
  cache_ok "$CACHE_DIR/commits" $TTL_STATS && return 0
  local g line
  line=$(for g in "$HOME"/code/*/.git "$HOME/.dotfiles/.git"; do
    [ -d "$g" ] && git --git-dir="$g" log --branches --since="14 days ago" --author='ejfox\|EJ Fox' \
      --invert-grep --grep='^live-snapshot' --date=format:%Y-%m-%d --format=%cd
  done | awk -v days="$(for i in 13 12 11 10 9 8 7 6 5 4 3 2 1 0; do /bin/date -v-${i}d +%F; done | tr '\n' ' ')" '
    { n[$1]++ }
    END { split("▁ ▂ ▃ ▄ ▅ ▆ ▇ █", bar, " "); c = split(days, d, " ")
          for (i = 1; i <= c; i++) if (n[d[i]] > max) max = n[d[i]]
          if (!max) exit
          for (i = 1; i <= c; i++) {
            if (n[d[i]]) printf "%s", bar[1 + int(7 * n[d[i]] / max + 0.5)]
            else printf "·"
          }
          printf " %d\n", n[d[c]] }')
  [ -n "$line" ] && atomic_write "$CACHE_DIR/commits" "$line"
}

fetch_tasks() {
  cache_ok "$CACHE_DIR/tasks" $TTL_TASKS && return 0

  local tasks
  if [ -n "$PRECACHE" ]; then
    # launchd precache: ask Things over AppleEvents, never read its database. things-cli
    # reads Things' Group Container, and under this job (program = gtimeout) macOS re-asks
    # "gtimeout would like to access data from other apps" every run; gtimeout's
    # AppleEvents grant for Things is permanent. Only if Things is open: never launch it.
    pgrep -xq Things3 || return 0
    tasks=$(osascript -e 'tell application "Things3" to set n to name of to dos of list "Today"' \
      -e 'set AppleScript'"'"'s text item delimiters to linefeed' -e 'n as text' 2>/dev/null | head -3)
  else
    command -v things-cli >/dev/null || return 0
    # things-cli prints "- Title (2026-10-08 | Anytime)"; keep the title only.
    # (things.sh, used here since 2025-12, no longer exists, so FOCUS was blank.)
    tasks=$(things-cli today 2>/dev/null | sed -E 's/^- //; s/ +\([^()]*\|[^()]*\)$//' | head -3)
  fi
  [ -z "$tasks" ] && return 0

  echo "$tasks" | sed 's/^/  /' > "$CACHE_DIR/tasks.tmp.$$" && \
    mv "$CACHE_DIR/tasks.tmp.$$" "$CACHE_DIR/tasks"
}

fetch_calendar() {
  cache_ok "$CACHE_DIR/calendar" $TTL_CALENDAR && return 0
  command -v icalBuddy >/dev/null || return 0

  # -ps "/ /" makes icalBuddy emit each event on ONE line ("13:30 - 14:30 Lunch").
  # All-day events have no time (blank datetime via -df "") so they get an
  # "all day" prefix instead. The old `paste -d ' ' - -` two-line collapse
  # mispaired all-day titles with the NEXT event's time.
  icalBuddy -f -nc -nrd -npn -n -iep "datetime,title" -po "datetime,title" -ps "/ /" -tf "%H:%M" -df "" -b "" \
    eventsToday 2>/dev/null | \
    LC_ALL=C sed 's/\x1b\[[0-9;]*m//g' | \
    tr -cd '\11\12\15\40-\176' | \
    grep -v '^[[:space:]]*$' | \
    sed 's/^[[:space:]]*//' | \
    sed -E '/^[0-9]{1,2}:[0-9]{2}/!s/^/all day       /' | \
    grep -vE '^[0-9]{1,2}:[0-9]{2} - [0-9]{1,2}:[0-9]{2}[[:space:]]+Meeting$' | \
    awk '!seen[$0]++' | head -4 | \
    sed 's/^/  /' > "$CACHE_DIR/calendar.tmp.$$" && \
    mv "$CACHE_DIR/calendar.tmp.$$" "$CACHE_DIR/calendar"
}


fetch_mirror_data() {
  [ "$ONLINE" -eq 0 ] || return 0

  if ! cache_ok "$CACHE_DIR/rescuetime.json" 30; then
    timeout 3 curl -fsSL https://ejfox.com/api/rescuetime > "$CACHE_DIR/rescuetime.json.tmp.$$" 2>/dev/null && \
      json_ok "$CACHE_DIR/rescuetime.json.tmp.$$" && \
      mv "$CACHE_DIR/rescuetime.json.tmp.$$" "$CACHE_DIR/rescuetime.json"
    rm -f "$CACHE_DIR/rescuetime.json.tmp.$$" 2>/dev/null
  fi

  if ! cache_ok "$CACHE_DIR/github.json" 30; then
    timeout 3 curl -fsSL https://ejfox.com/api/github > "$CACHE_DIR/github.json.tmp.$$" 2>/dev/null && \
      json_ok "$CACHE_DIR/github.json.tmp.$$" && \
      mv "$CACHE_DIR/github.json.tmp.$$" "$CACHE_DIR/github.json"
    rm -f "$CACHE_DIR/github.json.tmp.$$" 2>/dev/null
  fi
}

# Launch all fetchers in parallel
if [ -z "$PANE" ]; then
  fetch_stats &
  [ -n "$PRECACHE" ] && fetch_commits &   # ~5s of git: background job only
  fetch_tasks &
  fetch_calendar &
  fetch_mirror_data &
fi

# Bounded wait: poll children until done or 5s deadline, then kill stragglers.
# (Plain `timeout 5 wait` is a no-op — `wait` runs in a child shell with no jobs.)
deadline=$(($(date +%s) + ${PRECACHE:+2}5))   # 25s in the background job
while [ -n "$(jobs -rp)" ]; do
  [ "$(date +%s)" -ge "$deadline" ] && {
    kill $(jobs -rp) 2>/dev/null
    break
  }
  sleep 0.1
done
wait 2>/dev/null || true

################################################################################
# DISPLAY
################################################################################

# The day so far, printed under the poem.
show_day() {
  local now=$(date +%H:%M)
  cache_ok "$CACHE_DIR/tasks" 90 && sed 's/^ *//; s/ *$//' "$CACHE_DIR/tasks" | row "" focus
  # One line: ● happening now, 13:30 coming up, ○ all day. Finished events drop off.
  cache_ok "$CACHE_DIR/calendar" 90 && sed 's/^ *//' "$CACHE_DIR/calendar" | awk -v now="$now" '
    /^[0-9]+:[0-9]+ - / { start = $1; end = $3; if (end > start && end <= now) next
                          sub(/^[^ ]+ - [^ ]+ +/, "")
                          if (start <= now) start = "●"
                          timed = timed start " " $0 "   "; next }
    { sub(/^all day +/, ""); allday = allday "○ " $0 "   " }
    END { if (timed allday != "") print timed allday }' | row "" today
  echo ""
  local stats="" commits=""
  cache_ok "$CACHE_DIR/stats" 90 && stats=$(safe_read "$CACHE_DIR/stats")
  cache_ok "$CACHE_DIR/commits" 90 && commits="$(safe_read "$CACHE_DIR/commits") commits today"
  [ -n "$stats$commits" ] && echo "$commits${commits:+   }$stats" | row "" week "$DIM"
}

################################################################################
# ORACLE - 2-4 lines of poetry woven from real life (the 2024 video's MOTD)
################################################################################
# Revived 2026-10-20. The 2025 I Ching oracle called /opt/homebrew/bin/llm
# (not on this Intel Mac) inline with a 6s timeout, then was cut in the
# April slim-down. Now it's like the mirror: generate in the background via
# the claude CLI, shell only displays the cache. Regenerates hourly; a poem
# up to 6h old still shows.
TTL_ORACLE=60

make_oracle() {
  local ctx_file="$CIPHER_CACHE/context.txt"
  [ -s "$ctx_file" ] || return 0
  local claude_bin=$(command -v claude || echo "$HOME/.claude/local/claude")
  [ -x "$claude_bin" ] || return 0

  local hex="" hex_name="" hex_wisdom="" moon=""
  if declare -f get_daily_hexagram >/dev/null; then
    hex=$(get_daily_hexagram); hex_name=$(get_daily_hexagram_name)
    hex_wisdom=$(get_daily_hexagram_wisdom); moon=$(get_moon_name)
  fi
  source "$HOME/.dotfiles/lib/motd-private.sh" || return 0

  # The poem gets what he made and what he said, never his tasks or calendar:
  # fed a to-do list, it writes a to-do list (2026-12-26).
  local ctx=$(strip_private < "$ctx_file")
  local made=$(sed -n '/^Shipped/,/^GitHub:/p' <<<"$ctx" | sed '1d;$d' | grep -v 'live-snapshot')
  local said=$(sed -n '/^Mastodon:/,$p' <<<"$ctx" | sed 's/^Mastodon: *//')
  [ -n "$made$said" ] || return 0
  local last=$(safe_read "$CIPHER_CACHE/last-poem.txt")

  local prompt="Write a tiny poem for the top of a terminal. The one reader is a hacker-journalist in the Hudson Valley who makes maps, tools and videos. He sees it every time he opens a shell, and it should make him stop for a second.

$(date '+%A, %B %-d, %-I %p'). The moon is $moon. The day's I Ching theme: $hex_name.

What he has been making:
$made

What he has been saying out loud:
$said

The last poem, so choose a different subject and image:
${last:-none}

Find the one thing in there that is secretly beautiful and write about that. A commit message is often already half a poem. Leave the rest out.

- 3 or 4 short lines, each under 48 characters, all lowercase, almost no punctuation
- plain words, real things, one image that turns at the end
- let it breathe: no lists, no names of more than one project, no explaining, no advice
- do not mention tasks, schedules, productivity or what is unfinished
- $MOTD_PRIVATE_RULE
- only the poem, no title, no quotation marks, no em dashes"

  local poem=$(cd /tmp && printf '%s' "$prompt" | \
    timeout 60 "$claude_bin" -p --model claude-opus-5-6 --output-format text 2>/dev/null | \
    grep -v '^[[:space:]]*$' | sed 's/\*\*//g; s/`//g; s/^[[:space:]]*//; s/[[:space:]]*$//' | head -4)

  # 2+ lines or it isn't the poem (guards against a one-line refusal/error)
  [ "$(printf '%s\n' "$poem" | grep -c .)" -ge 2 ] || return 0
  atomic_write "$CACHE_DIR/oracle" "$poem"
  atomic_write "$CIPHER_CACHE/last-poem.txt" "$poem"
  atomic_write "$CACHE_DIR/oracle.head" "${hex:-poem}"
}

surface_oracle() {
  if ! cache_ok "$CACHE_DIR/oracle" $TTL_ORACLE; then
    local lock="$CACHE_DIR/oracle.lock"
    find "$lock" -maxdepth 0 -mmin +3 -exec rmdir {} \; 2>/dev/null
    if mkdir "$lock" 2>/dev/null; then
      if [ -n "$PRECACHE" ]; then
        make_oracle; rmdir "$lock"
      else
        ( make_oracle; rmdir "$lock" ) >/dev/null 2>&1 &
        disown 2>/dev/null
      fi
    fi
  fi
  [ -n "$PRECACHE" ] && return 0

  cache_ok "$CACHE_DIR/oracle" 360 || return 0
  row "$(safe_read "$CACHE_DIR/oracle.head")" < "$CACHE_DIR/oracle"
  printf '\n\n'
}
surface_oracle
[ -z "$PRECACHE" ] && show_day

################################################################################
# MIRROR - Ambient observation (25% chance, always late night)
################################################################################
# make_mirror writes the line to the cache; the shell only ever DISPLAYS the
# cache. Generating goes through the claude CLI (~5s+), so an interactive shell
# kicks it off in the background for the next terminal and precache mode runs
# it inline. (Was a raw-API call on ANTHROPIC_API_KEY, which ~/.env no longer
# has, so the mirror had been silently blank.)
make_mirror() {
  # Need rich context (cipher-daily caches it as a side effect of running).
  # Skip if context is stale — cipher-daily runs daily, so >24h means something
  # failed and the mirror would otherwise riff on yesterday's reality.
  local cipher_context_file="$CIPHER_CACHE/context.txt"
  [ -s "$cipher_context_file" ] || return 0
  local context_age=$(( ($(date +%s) - $(stat -f %m "$cipher_context_file" 2>/dev/null || echo 0)) / 3600 ))
  [ "$context_age" -gt 24 ] && return 0

  local claude_bin=$(command -v claude || echo "$HOME/.claude/local/claude")
  [ -x "$claude_bin" ] || return 0

  source "$HOME/.dotfiles/lib/motd-private.sh" || return 0
  local rich_context=$(safe_read "$cipher_context_file" | strip_private)
  local prompt="You are CIPHER, the ambient voice in this terminal. Think Spider Jerusalem with a Unix shell: gonzo, observant, allergic to bullshit, weirdly affectionate toward the human at the keyboard.

The user is a hacker-journalist. Below is a snapshot of his digital life right now. Surface ONE specific weird true observation. 8-12 words. Plain text only (no markdown, no asterisks, no backticks).

The good ones notice something OTHERS would miss — a contradiction, a small pattern, a juxtaposition between two unrelated signals. Specific beats clever. No fortune cookies. No moralizing. No advice. No invented trends.

$rich_context

$MOTD_PRIVATE_RULE

$MOTD_TRUE_RULE

ONE line. Land it."

  local wisdom=$(cd /tmp && printf '%s' "$prompt" | \
    timeout 45 "$claude_bin" -p --model claude-haiku-4-5-20251001 --output-format text 2>/dev/null | \
    grep -v '^[[:space:]]*$' | head -1 | sed 's/\*\*//g; s/`//g; s/[[:space:]]*$//')

  [ -n "$wisdom" ] && atomic_write "$CACHE_DIR/mirror" "$wisdom"
}

surface_mirror() {
  if ! cache_ok "$CACHE_DIR/mirror" $TTL_MIRROR; then
    # one generator at a time (mkdir is atomic); stale lock = >2 min
    local lock="$CACHE_DIR/mirror.lock"
    find "$lock" -maxdepth 0 -mmin +2 -exec rmdir {} \; 2>/dev/null
    if mkdir "$lock" 2>/dev/null; then
      if [ -n "$PRECACHE" ]; then
        make_mirror; rmdir "$lock"
      else
        ( make_mirror; rmdir "$lock" ) >/dev/null 2>&1 &
        disown 2>/dev/null
      fi
    fi
  fi
  [ -n "$PRECACHE" ] && return 0

  local hour=$(date +%H)
  hour=$((10#$hour))

  # Probability: 25% normally, 100% late night
  local chance=4
  [ "$hour" -ge 23 ] || [ "$hour" -lt 5 ] && chance=1
  [ $((RANDOM % chance)) -ne 0 ] && return 0

  cache_ok "$CACHE_DIR/mirror" 120 && {   # a few-hours-old observation still lands
    row "" mirror "$DIM" < "$CACHE_DIR/mirror"
  }
}
surface_mirror

################################################################################
# CIPHER DAILY - Morning priorities (launchd at 7am, fallback here)
################################################################################
today=$(date +%Y-%m-%d)
cipher_file="$CIPHER_CACHE/daily.txt"
cipher_date="$CIPHER_CACHE/daily.date"

# Generate if missing (laptop was asleep at 7am). Inline in precache mode:
# launchd kills a job's leftover background children when it exits.
if [ "$(safe_read "$cipher_date")" != "$today" ] && command -v cipher-daily >/dev/null; then
  if [ -n "$PRECACHE" ]; then cipher-daily &>/dev/null
  else cipher-daily &>/dev/null & fi
fi

# Display if available
if [ -z "$PRECACHE" ] && [ -s "$cipher_file" ] && [ "$(safe_read "$cipher_date")" = "$today" ]; then
  sed -E 's/^[0-9]+[.)] *//; s/\.$//' "$cipher_file" | row "" cipher "$DIM"
fi

# Precache mode stops here: everything below is for a human at a terminal.
[ -n "$PRECACHE" ] && exit 0

################################################################################
# MORNING RITUAL - CIPHER's 12 ranked pomodoros, pick 3 (bin/morning-ritual)
################################################################################
# First terminal of the day, before noon, asks first. Enter = run it; any
# other key = skip today; no answer in 8s = ask again at the next terminal.
# Its UI goes to stderr, which this script silences, so point it at the tty.
ritual_mark="/tmp/morning_ritual/last_run"
if [ -z "$PANE" ] && [ -t 0 ] && [ -t 1 ] && [ "$((10#$(date +%H)))" -lt 12 ] \
    && [ "$(safe_read "$ritual_mark")" != "$today" ] && command -v morning-ritual >/dev/null; then
  printf '\n\033[38;2;255;39;125mritual\033[0m    pick today\'\''s three? \033[2m[enter] go · [any key] not today · 8s\033[0m '
  if read -r -s -n 1 -t 8 key; then
    echo ""
    if [ -z "$key" ]; then
      morning-ritual 2>/dev/tty
    else
      mkdir -p "${ritual_mark%/*}" && echo "$today" > "$ritual_mark"
    fi
  else
    echo ""
  fi
fi

################################################################################
# TIP
################################################################################
[ -f "$HOME/.dotfiles/docs/tips.txt" ] && {
  sort -R "$HOME/.dotfiles/docs/tips.txt" | head -1 | row "" tip "$DIM"
}

################################################################################
# BACKGROUND SERVICES
################################################################################
# Start appearance watcher if not running
pgrep -qf "appearance-watcher" || { appearance-watcher &>/dev/null & disown; }

################################################################################
# PIXEL CANVAS — fire a fresh scene if the device is on the network.
# Silent + non-blocking. Backgrounded so it never delays the shell.
################################################################################
[ -z "$PANE" ] && command -v pixel >/dev/null && {
  ( PIXEL_VIA=shell pixel greeting &>/dev/null & disown )
}
