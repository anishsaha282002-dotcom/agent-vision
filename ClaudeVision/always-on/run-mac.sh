#!/bin/bash
# Glasses Claude Code session on a Mac, started at login and kept alive by launchd
# (see com.visionclaude.session.plist.example). Runs in a private tmux server, because
# Claude Code needs a real terminal. Watch it:  tmux -L visionclaude attach -t visionclaude
# (detach with Ctrl-B then D).
#
# Claude Code asks you to confirm development channels on every launch. This script
# answers that one prompt, and only that prompt: the screen must show the exact
# "Loading development channels" warning for server:visionclaude. Anything else is
# left alone. Only use it while the channel server (ClaudeVision/channel/server.ts)
# is code you trust.
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
LOG="$HOME/Library/Logs/visionclaude-launcher.log"
export PATH="$HOME/.local/bin:$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
T="tmux -L visionclaude"
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

cd "$REPO/session" || { log "no session folder, run ./setup.sh first"; exit 1; }
command -v tmux >/dev/null || { log "tmux not installed (brew install tmux)"; exit 1; }

# Depth chosen in the app (Fast / Balanced / Deep). Passed as launch options so it applies to
# this session only and never changes your own Claude Code defaults.
case "$(cat "$HOME/.claude/channels/visionclaude/claude-tier" 2>/dev/null)" in
  fast) MODEL=haiku; EFFORT=low ;;
  deep) MODEL=opus;  EFFORT=high ;;
  *)    MODEL=sonnet; EFFORT=medium ;;
esac

# One conversation for every launch: the same session id is resumed after a restart, a depth
# change or a reboot, and it shows up as "AGENT Vision - Claude Session" in /resume.
SESSION_NAME="AGENT Vision - Claude Session"
SID_FILE="$HOME/.claude/channels/visionclaude/claude-session-id"
mkdir -p "$(dirname "$SID_FILE")"
[ -s "$SID_FILE" ] || uuidgen | tr 'A-Z' 'a-z' > "$SID_FILE"
SID="$(tr -d '[:space:]' < "$SID_FILE")"
if find "$HOME/.claude/projects" -name "$SID.jsonl" -print -quit 2>/dev/null | grep -q .; then
  SESSION_ARGS="--resume $SID"
else
  SESSION_ARGS="--session-id $SID"
fi

# Start clean: an old session would hold the port.
$T kill-session -t visionclaude 2>/dev/null
pkill -f "claude .*--dangerously-load-development-channels server:visionclaude" 2>/dev/null
sleep 2

$T new-session -d -s visionclaude -x 200 -y 50 \
  "caffeinate -i claude --name '$SESSION_NAME' $SESSION_ARGS --model $MODEL --effort $EFFORT --dangerously-load-development-channels server:visionclaude"
log "started tmux session visionclaude ($MODEL, $EFFORT effort)"

pane() { $T capture-pane -p -t visionclaude 2>/dev/null; }
is_prompt() {  # the exact development-channels warning for server:visionclaude
  local t; t="$(pane)"
  printf '%s' "$t" | grep -q "Loading development channels" \
    && printf '%s' "$t" | grep -q "Channels: server:visionclaude" \
    && printf '%s' "$t" | grep -q "I am using this for local development"
}

answered=0
for i in $(seq 1 90); do
  sleep 1
  if is_prompt; then
    # Claude prints the warning slightly before it reads keys, so the first Enter can be
    # lost. Send it, then check the prompt is gone; resend (max 6 times) if it is not.
    sleep 2
    for try in 1 2 3 4 5 6; do
      $T send-keys -t visionclaude Enter
      answered=$try
      log "confirmed the development-channels prompt for server:visionclaude (try $try)"
      sleep 4
      is_prompt || break
    done
    break
  fi
  # Past the prompt already (e.g. accepted earlier): nothing to answer.
  pane | grep -q "shift+tab to cycle" && break
done
[ "$answered" = 0 ] && log "no development-channels prompt answered"

# Stay in the foreground while the session lives, so launchd can restart it.
while $T has-session -t visionclaude 2>/dev/null; do sleep 2; done
log "session ended"
