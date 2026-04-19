#!/usr/bin/env bash
set -euo pipefail

# SPC Installer — receives base64url-encoded config blob as $1
# Usage: curl -sfL https://raw.githubusercontent.com/gbnpltd/spc-install/main/install.sh | bash -s -- <BLOB>

echo ""
echo "  ╔══════════════════════════════════════╗"
echo "  ║   Sales Pipeline Copilot Installer   ║"
echo "  ╚══════════════════════════════════════╝"
echo ""

if [ -z "${1:-}" ]; then
  echo "✗ Missing config. Use the personalised install link from Nic."
  exit 1
fi

BLOB="$1"

# ── Decode config blob ──
# base64url → base64 → decode
B64=$(echo "$BLOB" | tr '_-' '/+')
# Add padding if needed
MOD=$((${#B64} % 4))
if [ "$MOD" -eq 2 ]; then B64="${B64}=="; elif [ "$MOD" -eq 3 ]; then B64="${B64}="; fi

CONFIG=$(echo "$B64" | base64 -d 2>/dev/null) || {
  echo "✗ Invalid config blob."
  exit 1
}

# ── Install Node.js 24 if needed ──
NODE_BIN=""
if command -v node &>/dev/null; then
  NODE_BIN=$(which node)
elif [ -d "$HOME/.nvm/versions/node" ]; then
  NODE_BIN=$(ls -d "$HOME"/.nvm/versions/node/*/bin/node 2>/dev/null | sort -V | tail -1)
fi

NEED_NODE=false
if [ -z "$NODE_BIN" ]; then
  NEED_NODE=true
elif [ "$("$NODE_BIN" -p "process.versions.node.split('.')[0]")" -lt 18 ]; then
  NEED_NODE=true
fi

if [ "$NEED_NODE" = true ]; then
  echo "Node.js not found or too old. Installing Node.js LTS..."
  ARCH=$(uname -m)
  case "$ARCH" in
    arm64|aarch64) NODE_ARCH="arm64" ;;
    x86_64)        NODE_ARCH="x64" ;;
    *)             echo "✗ Unsupported architecture: $ARCH"; exit 1 ;;
  esac

  OS=$(uname -s | tr '[:upper:]' '[:lower:]')
  case "$OS" in
    darwin) NODE_OS="darwin" ;;
    linux)  NODE_OS="linux" ;;
    *)      echo "✗ Unsupported OS: $OS"; exit 1 ;;
  esac

  # Resolve latest Node 22 LTS version
  NODE_VERSION=$(curl -sf "https://nodejs.org/dist/latest-v22.x/SHASUMS256.txt" | grep -o 'node-v[0-9.]*' | head -1 | sed 's/node-//')
  if [ -z "$NODE_VERSION" ]; then NODE_VERSION="v22.22.2"; fi
  NODE_DIR_NAME="node-${NODE_VERSION}-${NODE_OS}-${NODE_ARCH}"
  NODE_URL="https://nodejs.org/dist/${NODE_VERSION}/${NODE_DIR_NAME}.tar.gz"
  NODE_INSTALL="$HOME/.local/node"

  echo "  Downloading Node.js ${NODE_VERSION} (LTS)..."
  curl -sfL --max-time 120 -o /tmp/node-install.tar.gz "$NODE_URL" || {
    echo "✗ Failed to download Node.js. Check your internet connection."
    exit 1
  }

  mkdir -p "$NODE_INSTALL"
  tar xzf /tmp/node-install.tar.gz -C "$NODE_INSTALL" --strip-components=1
  rm -f /tmp/node-install.tar.gz

  NODE_BIN="$NODE_INSTALL/bin/node"
  echo "✓ Node.js v$("$NODE_BIN" -p process.versions.node) installed to $NODE_INSTALL"
else
  echo "✓ Node.js v$("$NODE_BIN" -p process.versions.node)"
fi

NPM_BIN="$(dirname "$NODE_BIN")/npm"

# ── Parse config blob ──
GITHUB_PAT=$("$NODE_BIN" -p "JSON.parse(process.argv[1]).p" "$CONFIG")
GLEAN_API_TOKEN=$("$NODE_BIN" -p "JSON.parse(process.argv[1]).g" "$CONFIG")
SF_OWNER_ID=$("$NODE_BIN" -p "JSON.parse(process.argv[1]).s" "$CONFIG")
GITHUB_REPO=$("$NODE_BIN" -p "JSON.parse(process.argv[1]).r" "$CONFIG")

INSTALL_DIR="$HOME/dev/spc"
echo "  Install directory: $INSTALL_DIR"

# ── Get latest release ──
echo ""
echo "Checking latest version..."
RELEASE_JSON=$(curl -sf --max-time 10 \
  -H "Authorization: token $GITHUB_PAT" \
  "https://api.github.com/repos/$GITHUB_REPO/releases/latest" 2>/dev/null) || {
  echo "✗ Failed to reach GitHub. Check your internet connection."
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

# ── Write .env ──
cat > .env <<ENVEOF
GLEAN_API_TOKEN=$GLEAN_API_TOKEN
GITHUB_PAT=$GITHUB_PAT
SPC_GITHUB_REPO=$GITHUB_REPO
ENVEOF
echo "✓ Credentials saved"

# ── Write config ──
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
