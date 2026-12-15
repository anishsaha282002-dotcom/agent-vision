#!/bin/bash
# VisionClaude (glasses edition) — setup for Channel Mode + the iOS app.
# Safe to re-run. Nothing here needs an Anthropic API key: Claude runs in your
# own Claude Code session.

set -euo pipefail

REPO="$(cd "$(dirname "$0")" && pwd)"
IOS="$REPO/ClaudeVision/ios"
CHANNEL="$REPO/ClaudeVision/channel"
SESSION="$REPO/session"
LOCAL_CFG="$IOS/Config/Local.xcconfig"

bold() { printf "\033[1m%s\033[0m\n" "$1"; }
ok()   { printf "  \033[32m✓\033[0m %s\n" "$1"; }
warn() { printf "  \033[33m!\033[0m %s\n" "$1"; }
fail() { printf "  \033[31m✗\033[0m %s\n" "$1"; }
ask()  { local a; printf "  %s " "$1" >&2; read -r a; printf "%s" "$a"; }
yes()  { local a; printf "  %s [Y/n] " "$1" >&2; read -r a; [[ ! "$a" =~ ^[Nn] ]]; }

bold "VisionClaude setup"
echo

# ── 1. Tools ──────────────────────────────────────────────────────────────
bold "1/5  Checking tools"
[[ "$(uname)" == "Darwin" ]] || { fail "macOS required"; exit 1; }
ok "macOS $(sw_vers -productVersion)"

DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
if [[ "$DEV_DIR" == *CommandLineTools* ]] && [[ -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if ! xcodebuild -version >/dev/null 2>&1; then
  fail "Xcode not found. Install Xcode 26.4 or later (App Store or developer.apple.com/download)."
  exit 1
fi
XC_VER="$(xcodebuild -version | head -1 | awk '{print $2}')"
XC_MAJOR="${XC_VER%%.*}"; XC_MINOR="$(echo "$XC_VER" | cut -d. -f2)"; XC_MINOR="${XC_MINOR:-0}"
if (( XC_MAJOR < 26 )) || { (( XC_MAJOR == 26 )) && (( XC_MINOR < 4 )); }; then
  fail "Xcode $XC_VER is too old. Meta's glasses SDK needs Xcode 26.4 or later."
  exit 1
fi
ok "Xcode $XC_VER"
if ! xcodebuild -license check >/dev/null 2>&1; then
  fail "Accept the Xcode license first: open Xcode once (or run: sudo xcodebuild -license accept)."
  exit 1
fi

need_brew() {
  command -v brew >/dev/null || { fail "Homebrew is needed to install $1: https://brew.sh"; exit 1; }
}
if ! command -v bun >/dev/null; then
  need_brew bun
  if yes "Bun is missing. Install it with Homebrew?"; then brew install oven-sh/bun/bun; else exit 1; fi
fi
ok "Bun $(bun --version)"
if ! command -v xcodegen >/dev/null; then
  need_brew XcodeGen
  if yes "XcodeGen is missing. Install it with Homebrew?"; then brew install xcodegen; else exit 1; fi
fi
ok "XcodeGen $(xcodegen --version | awk '{print $NF}')"
if command -v claude >/dev/null; then
  ok "Claude Code $(claude --version 2>/dev/null | awk '{print $1}')"
else
  warn "Claude Code CLI not found. Install it: https://claude.com/claude-code"
fi
echo

# ── 2. Signing (Team ID + bundle ID) ──────────────────────────────────────
bold "2/5  iOS signing"
if [[ -f "$LOCAL_CFG" ]] && yes "Keep your existing settings in ios/Config/Local.xcconfig?"; then
  ok "Using existing Local.xcconfig"
else
  echo "  Sign in to Xcode first: Xcode > Settings > Accounts > + > Apple ID."
  echo "  A free Apple ID works (Personal Team); the app then needs reinstalling every 7 days."
  TEAM=""
  # The OU of an "Apple Development" certificate is the Team ID.
  CERT_TEAMS="$(security find-certificate -a -c "Apple Development" -p 2>/dev/null \
    | openssl crl2pkcs7 -nocrl -certfile /dev/stdin 2>/dev/null \
    | openssl pkcs7 -print_certs -noout 2>/dev/null \
    | sed -nE 's/^subject=.*OU ?= ?([A-Z0-9]{10}).*/\1/p' | sort -u || true)"
  N_TEAMS="$(printf "%s" "$CERT_TEAMS" | grep -c . || true)"
  if [[ "$N_TEAMS" == "1" ]]; then
    if yes "Found Team ID $CERT_TEAMS in your keychain. Use it?"; then TEAM="$CERT_TEAMS"; fi
  elif [[ "$N_TEAMS" -gt 1 ]]; then
    echo "  Team IDs in your keychain:"; printf "    %s\n" $CERT_TEAMS
  fi
  while [[ ! "$TEAM" =~ ^[A-Z0-9]{10}$ ]]; do
    [[ -n "$TEAM" ]] && warn "A Team ID is 10 letters/digits."
    echo "  Find it in Xcode: open ClaudeVision.xcodeproj > target > Signing & Capabilities > Team,"
    echo "  or at developer.apple.com/account > Membership details."
    TEAM="$(ask "Apple Team ID:")"
    TEAM="$(echo "$TEAM" | tr '[:lower:]' '[:upper:]' | tr -d '[:space:]')"
  done
  USER_SLUG="$(whoami | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9')"
  DEFAULT_BUNDLE="com.${USER_SLUG:-me}.visionclaude"
  BUNDLE="$(ask "Bundle ID (must be unique to you) [$DEFAULT_BUNDLE]:")"
  BUNDLE="${BUNDLE:-$DEFAULT_BUNDLE}"
  WIFI="NO"
  if yes "Do you have a PAID Apple Developer Program membership (\$99/yr)? (No = free Apple ID)"; then
    echo "  Paid teams can stream glasses video over Wi-Fi (better quality)."
    if yes "Turn on Wi-Fi video?"; then WIFI="YES"; fi
  fi
  {
    echo "// Written by setup.sh — your machine only (ignored by git)."
    echo "DEVELOPMENT_TEAM = $TEAM"
    echo "VC_BUNDLE_ID = $BUNDLE"
    if [[ "$WIFI" == "YES" ]]; then
      echo "VC_WIFI_STREAMING = YES"
      echo "CODE_SIGN_ENTITLEMENTS = ClaudeVision/ClaudeVision-WiFi.entitlements"
    fi
  } > "$LOCAL_CFG"
  ok "Saved ios/Config/Local.xcconfig (Wi-Fi video: $WIFI)"
fi
echo

# ── 3. Generate the Xcode project ─────────────────────────────────────────
bold "3/5  Generating the Xcode project"
(cd "$IOS" && xcodegen generate --quiet)
ok "ClaudeVision/ios/ClaudeVision.xcodeproj"
echo

# ── 4. Channel server + Claude Code launch folder ─────────────────────────
bold "4/5  Channel server"
(cd "$CHANNEL" && bun install --frozen-lockfile >/dev/null)
ok "Channel dependencies installed"
mkdir -p "$SESSION/.claude"
BUN_PATH="$(command -v bun)"
cat > "$SESSION/.mcp.json" <<EOF
{
  "mcpServers": {
    "visionclaude": {
      "command": "$BUN_PATH",
      "args": ["run", "$CHANNEL/server.ts"]
    }
  }
}
EOF
# Only VisionClaude's own reply tools are pre-approved. Everything else Claude
# does from the glasses still asks you for approval in the terminal.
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
# Instructions for the glasses session (short spoken replies, camera, safety). Kept if you edited it.
[ -f "$SESSION/CLAUDE.md" ] || cp "$REPO/ClaudeVision/session-template/CLAUDE.md" "$SESSION/CLAUDE.md"
ok "Launch folder: session/ (start it with ./start.sh)"
echo

# ── 5. Build + install on a connected iPhone (optional) ───────────────────
bold "5/5  iPhone app"
DEVICE_ID="$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ && /connected/ {for (i=1;i<=NF;i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$|^[0-9A-F-]{25,}$/) {print $i; exit}}' || true)"
if [[ -z "$DEVICE_ID" ]]; then
  warn "No iPhone connected. Plug it in (unlocked, tap Trust, Developer Mode on) and re-run,"
  warn "or open ClaudeVision/ios/ClaudeVision.xcodeproj in Xcode and press Run."
elif yes "Build and install the app on your iPhone now?"; then
  BUILD_DIR="$REPO/.build-ios"
  (cd "$IOS" && xcodebuild -project ClaudeVision.xcodeproj -scheme ClaudeVision \
      -destination "id=$DEVICE_ID" -derivedDataPath "$BUILD_DIR" \
      -allowProvisioningUpdates build -quiet) || {
    fail "Build failed. Common fixes: sign in to Xcode (Settings > Accounts); enable Developer Mode on the iPhone; pick a different bundle ID if Apple says it's taken."
    exit 1
  }
  xcrun devicectl device install app --device "$DEVICE_ID" \
    "$BUILD_DIR/Build/Products/Debug-iphoneos/ClaudeVision.app" >/dev/null
  ok "Installed on your iPhone"
  echo "  First launch: iPhone Settings > General > VPN & Device Management > trust your Apple ID."
fi
echo

bold "Done. Next:"
cat <<'EOF'
  1. Meta AI app: Settings > App Info > tap the version 5 times > turn on Developer Mode
     for your glasses. Then power-cycle the glasses with the power switch.
  2. On your Mac:  ./start.sh   (accept the development-channel prompt; if macOS asks,
     allow "bun" incoming connections). The dashboard opens at http://localhost:18790.
  3. In the app's Settings: Host = your Mac's IP, Port = 18790, Token = from the dashboard.
     Tap Connect and allow Local Network access.
  4. Settings > Connect Glasses via Meta AI > approve. Then set the camera source to Meta Ray-Ban.
EOF
