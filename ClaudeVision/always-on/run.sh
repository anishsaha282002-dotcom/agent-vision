#!/bin/bash
# Glasses Claude Code session on an always-on Linux machine, kept alive by systemd
# (systemd/visionclaude.service). Runs in a private tmux server, because Claude Code
# needs a terminal. Watch it:  tmux -L visionclaude attach -t visionclaude
#
# Edit SESSION_DIR, then: chmod +x run.sh
SESSION_DIR="$HOME/visionclaude-session"
TOKEN_FILE="$HOME/.config/visionclaude/ha-token"   # Home Assistant token, chmod 600 (optional)
[ -s "$TOKEN_FILE" ] && export HA_TOKEN="$(cat "$TOKEN_FILE")"
# Speed: load the few tools this session uses up front, and skip claude.ai connectors.
export ENABLE_TOOL_SEARCH=false ENABLE_CLAUDEAI_MCP_SERVERS=false
export PATH="$HOME/.local/bin:$HOME/.bun/bin:/usr/local/bin:/usr/bin:/bin"
T="tmux -L visionclaude"
cd "$SESSION_DIR" || exit 1
# Depth chosen in the app (Fast / Balanced / Deep), for this session only.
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
$T kill-session -t visionclaude 2>/dev/null
$T new-session -d -s visionclaude -x 200 -y 50 \
  "claude --name '$SESSION_NAME' $SESSION_ARGS --model $MODEL --effort $EFFORT --dangerously-load-development-channels server:visionclaude"
# Claude Code asks to confirm development channels on every launch; answer it.
for i in $(seq 1 30); do
  sleep 1
  if $T capture-pane -p -t visionclaude 2>/dev/null | grep -q "I am using this for local development"; then
    $T send-keys -t visionclaude Enter; break
  fi
done
# Stay in the foreground while the session lives, so systemd can restart it.
while $T has-session -t visionclaude 2>/dev/null; do sleep 10; done
