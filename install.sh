#!/usr/bin/env bash
set -euo pipefail

echo ""
echo "  ╔══════════════════════════════════════╗"
echo "  ║   Sales Pipeline Copilot Installer   ║"
echo "  ╚══════════════════════════════════════╝"
echo ""

# ── Check Node.js ──
NODE_BIN=""
if command -v node &>/dev/null; then
  NODE_BIN=$(which node)
elif [ -d "$HOME/.nvm/versions/node" ]; then
  # Find latest nvm-installed Node
  NODE_BIN=$(ls -d "$HOME"/.nvm/versions/node/*/bin/node 2>/dev/null | sort -V | tail -1)
fi

if [ -z "$NODE_BIN" ]; then
  echo "✗ Node.js is required. Install from https://nodejs.org"
  exit 1
fi

NODE_VERSION=$("$NODE_BIN" -p "process.versions.node.split('.')[0]")
if [ "$NODE_VERSION" -lt 18 ]; then
  echo "✗ Node.js 18+ required (found v$("$NODE_BIN" -p process.versions.node))"
  exit 1
fi
echo "✓ Node.js v$("$NODE_BIN" -p process.versions.node)"

NPM_BIN="$(dirname "$NODE_BIN")/npm"

INSTALL_DIR="$HOME/dev/spc"
GITHUB_REPO="${SPC_GITHUB_REPO:-gbnpltd/spc}"

echo ""
echo "Install directory: $INSTALL_DIR"

# ── GitHub PAT ──
echo ""
echo "A GitHub Personal Access Token is needed to access the private repo."
echo "Create one at: https://github.com/settings/tokens"
echo "Required: Fine-grained token → Repository access: spc → Contents: Read-only"
echo ""
read -rp "GitHub PAT: " GITHUB_PAT

if [ -z "$GITHUB_PAT" ]; then
  echo "✗ GitHub PAT is required"
  exit 1
fi

# ── Get latest release ──
echo ""
echo "Checking latest version..."
RELEASE_JSON=$(curl -sf --max-time 10 \
  -H "Authorization: token $GITHUB_PAT" \
  "https://api.github.com/repos/$GITHUB_REPO/releases/latest" 2>/dev/null) || {
  echo "✗ Failed to reach GitHub API. Check your PAT and try again."
  exit 1
}

LATEST=$("$NODE_BIN" -p "JSON.parse(process.argv[1]).tag_name.replace('v','')" "$RELEASE_JSON")
ASSET_URL=$("$NODE_BIN" -p "JSON.parse(process.argv[1]).assets.find(a=>a.name.endsWith('.tar.gz')).url" "$RELEASE_JSON")

echo "✓ Latest version: v$LATEST"

# ── Download and extract ──
echo "Downloading..."
mkdir -p "$INSTALL_DIR"
curl -sfL --max-time 120 \
  -H "Authorization: token $GITHUB_PAT" \
  -H "Accept: application/octet-stream" \
  -o /tmp/spc-install.tar.gz \
  "$ASSET_URL" || {
  echo "✗ Download failed"
  exit 1
}

tar xzf /tmp/spc-install.tar.gz -C "$INSTALL_DIR" --strip-components=1
rm -f /tmp/spc-install.tar.gz
echo "✓ Extracted to $INSTALL_DIR"

cd "$INSTALL_DIR"

# ── Install dependencies ──
echo "Installing dependencies..."
"$NPM_BIN" install --omit=dev 2>&1 | tail -1
echo "✓ Dependencies installed"

# ── Credentials ──
echo ""
echo "── API Credentials ──"
echo ""
read -rp "Glean API Token: " GLEAN_TOKEN
read -rp "Anthropic API Key (optional, Enter to skip): " ANTHROPIC_KEY

cat > .env <<ENVEOF
GLEAN_API_TOKEN=$GLEAN_TOKEN
GITHUB_PAT=$GITHUB_PAT
SPC_GITHUB_REPO=$GITHUB_REPO
ENVEOF

if [ -n "$ANTHROPIC_KEY" ]; then
  echo "ANTHROPIC_API_KEY=$ANTHROPIC_KEY" >> .env
fi
echo "✓ Credentials saved"

# ── Salesforce config ──
echo ""
echo "── Salesforce Setup ──"
echo ""
read -rp "Your Salesforce OwnerId (ask Nic if unsure): " SF_OWNER_ID

mkdir -p "$INSTALL_DIR/config" "$INSTALL_DIR/data"
cat > "$INSTALL_DIR/config/config.yaml" <<CFGEOF
salesforce:
  owner_id: "$SF_OWNER_ID"

dashboard:
  enabled: true
  port: 3456

glean:
  base_url: "https://mews-be.glean.com"
  account_context:
    enabled: true
    lookback_days: 7
    max_accounts: 7
  competitor_intel:
    enabled: true
  call_assist:
    reasoning_model: claude-sonnet-4-6
CFGEOF
echo "✓ Config saved"

# ── LaunchAgent (auto-start on login) ──
PLIST_PATH="$HOME/Library/LaunchAgents/io.spc.dashboard.plist"
NODE_DIR=$(dirname "$NODE_BIN")

cat > "$PLIST_PATH" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>io.spc.dashboard</string>
    <key>ProgramArguments</key>
    <array>
        <string>$NODE_BIN</string>
        <string>$INSTALL_DIR/server.js</string>
    </array>
    <key>WorkingDirectory</key>
    <string>$INSTALL_DIR</string>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$INSTALL_DIR/data/dashboard-server.log</string>
    <key>StandardErrorPath</key>
    <string>$INSTALL_DIR/data/dashboard-server.log</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>/usr/local/bin:/opt/homebrew/bin:$NODE_DIR:/usr/bin:/bin</string>
    </dict>
</dict>
</plist>
PLISTEOF

# ── Start ──
echo ""
echo "Starting SPC dashboard..."
launchctl load "$PLIST_PATH" 2>/dev/null || true
sleep 2

if curl -sf --max-time 5 http://localhost:3456/ > /dev/null 2>&1; then
  echo "✓ Dashboard running at http://localhost:3456"
  open "http://localhost:3456"
else
  echo "  Server starting... open http://localhost:3456 in a moment"
fi

echo ""
echo "Triggering initial Salesforce sync..."
curl -sf -X POST http://localhost:3456/api/sync > /dev/null 2>&1 || true

echo ""
echo "  ╔══════════════════════════════════════╗"
echo "  ║       Installation complete!         ║"
echo "  ╠══════════════════════════════════════╣"
echo "  ║  Dashboard: http://localhost:3456    ║"
echo "  ║  Install:   ~/dev/spc               ║"
echo "  ║  Auto-starts on login               ║"
echo "  ╚══════════════════════════════════════╝"
echo ""
