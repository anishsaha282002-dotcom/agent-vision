#!/bin/bash
# Mac side only, no Xcode, no Homebrew, no admin password.
# Installs Bun + Claude Code in your user folder, downloads this repo,
# and prepares the session that receives the glasses' camera and voice.
# The iPhone app itself is built in the cloud (GitHub Actions) and installed with Sideloadly.
#
# Run:  curl -fsSL https://raw.githubusercontent.com/anishsaha282002-dotcom/agent-vision/main/mac-setup.sh | bash
set -euo pipefail

DEST="$HOME/agent-vision"
ZIP_URL="https://github.com/anishsaha282002-dotcom/agent-vision/archive/refs/heads/main.zip"

say() { printf "\033[1m%s\033[0m\n" "$1"; }

say "1/4  Bun (runs the camera/voice bridge)"
if ! command -v bun >/dev/null && [ ! -x "$HOME/.bun/bin/bun" ]; then
  curl -fsSL https://bun.sh/install | bash
fi
export PATH="$HOME/.bun/bin:$PATH"
bun --version

say "2/4  Claude Code (uses your Claude Pro plan, no API key)"
if ! command -v claude >/dev/null && [ ! -x "$HOME/.local/bin/claude" ]; then
  curl -fsSL https://claude.ai/install.sh | bash
fi
export PATH="$HOME/.local/bin:$PATH"
claude --version || true

say "3/4  Downloading the app code to $DEST"
TMP="$(mktemp -d)"
curl -fsSL "$ZIP_URL" -o "$TMP/src.zip"
unzip -q "$TMP/src.zip" -d "$TMP"
mkdir -p "$DEST"
# Keep an existing session/ folder (your settings) if you re-run this.
rsync -a --exclude session "$TMP"/agent-vision-main/ "$DEST"/
rm -rf "$TMP"
(cd "$DEST/ClaudeVision/channel" && bun install --frozen-lockfile >/dev/null)

say "4/4  Preparing the glasses session"
SESSION="$DEST/session"
mkdir -p "$SESSION/.claude"
BUN_PATH="$(command -v bun)"
cat > "$SESSION/.mcp.json" <<EOF
{
  "mcpServers": {
    "visionclaude": {
      "command": "$BUN_PATH",
      "args": ["run", "$DEST/ClaudeVision/channel/server.ts"]
    }
  }
}
EOF
cat > "$SESSION/.claude/settings.local.json" <<'EOF'
{
  "enabledMcpjsonServers": ["visionclaude"],
  "permissions": {
    "allow": [
      "mcp__visionclaude__reply",
      "mcp__visionclaude__edit_message",
      "Read(~/.claude/channels/visionclaude/inbox/**)"
    ],
    "deny": [
      "Read(~/.claude/channels/visionclaude/.channel-token)",
      "Read(~/.claude/channels/visionclaude/.env)"
    ]
  }
}
EOF
[ -f "$SESSION/CLAUDE.md" ] || cp "$DEST/ClaudeVision/session-template/CLAUDE.md" "$SESSION/CLAUDE.md"
chmod +x "$DEST/start.sh"

echo
say "Done. To start Jarvis:"
echo "  1. Run:  claude   (once, and log in with your Claude account), then type /exit"
echo "  2. Run:  ~/agent-vision/start.sh"
echo "     Accept the development-channel prompt. Allow 'bun' incoming connections if macOS asks."
echo "  3. The dashboard opens at http://localhost:18790 and shows the token for the iPhone app."
echo "  Your Mac's Wi-Fi address (enter this as Host in the iPhone app):"
ipconfig getifaddr en0 || true
