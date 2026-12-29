#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
[ -f .env ] || { echo "Run scripts/install.sh first"; exit 1; }

# Values already in the environment win over .env
ENV_NAME="${TUNNEL_NAME:-}"
ENV_HOSTNAME="${TUNNEL_HOSTNAME:-}"
set -a; source .env; set +a
TUNNEL_NAME="${ENV_NAME:-${TUNNEL_NAME:-macos-mcp}}"
export TUNNEL_HOSTNAME="${ENV_HOSTNAME:-${TUNNEL_HOSTNAME:-}}"
HOSTNAME="$TUNNEL_HOSTNAME"
CONFIG_DIR="$HOME/.cloudflared"

if [ -z "$HOSTNAME" ] || [ "$HOSTNAME" = "mac.example.com" ]; then
  echo "Set TUNNEL_HOSTNAME in .env to the public hostname of this Mac"
  exit 1
fi
case "$TUNNEL_NAME" in
  -*|*[!A-Za-z0-9_-]*) echo "TUNNEL_NAME may only contain letters, digits, - and _"; exit 1 ;;
esac
case "$HOSTNAME" in
  -*|*[!A-Za-z0-9.-]*) echo "TUNNEL_HOSTNAME must be a plain hostname, without https://"; exit 1 ;;
esac

echo "=== MacOSMCP Tunnel Setup ==="
echo ""

# Step 1: Check cloudflared
command -v cloudflared >/dev/null 2>&1 || { echo "Install cloudflared: brew install cloudflared"; exit 1; }

# Step 2: Login if needed
if [ ! -f "$CONFIG_DIR/cert.pem" ]; then
  echo "Step 1: Authenticate with Cloudflare..."
  echo "A browser will open — select the zone for $HOSTNAME"
  cloudflared tunnel login
fi

# Step 3: Create tunnel if it doesn't exist
# The date after the name tells "macos-mcp" from a tunnel called "macos-mcp old"
tunnel_id() {
  cloudflared tunnel list | awk -v name="$TUNNEL_NAME" '$2 == name && $3 ~ /^[0-9][0-9][0-9][0-9]-/ { print $1 }'
}
TUNNEL_ID=$(tunnel_id)
if [ -n "$TUNNEL_ID" ]; then
  # Only the Mac that created a tunnel has its credentials file
  if [ ! -f "$CONFIG_DIR/$TUNNEL_ID.json" ]; then
    echo "Tunnel '$TUNNEL_NAME' already exists, but its credentials are not on this Mac."
    echo "It probably belongs to another Mac. Set a different TUNNEL_NAME in .env and run this again."
    exit 1
  fi
  echo "Tunnel '$TUNNEL_NAME' already exists"
else
  echo "Step 2: Creating tunnel '$TUNNEL_NAME'..."
  cloudflared tunnel create "$TUNNEL_NAME"
  TUNNEL_ID=$(tunnel_id)
  [ -n "$TUNNEL_ID" ] || { echo "Tunnel '$TUNNEL_NAME' was not found after creating it"; exit 1; }
fi

echo "  Tunnel ID: $TUNNEL_ID"

# Step 4: Create DNS route. This succeeds if the hostname already points to this tunnel.
echo "Step 3: Routing DNS $HOSTNAME -> tunnel..."
if ! cloudflared tunnel route dns "$TUNNEL_ID" "$HOSTNAME"; then
  echo "Could not route $HOSTNAME to tunnel '$TUNNEL_NAME'."
  echo "If the hostname is in use by another Mac, set a different TUNNEL_HOSTNAME in .env."
  exit 1
fi

# Step 5: Write tunnel config
TUNNEL_CONFIG="$CONFIG_DIR/config-macos-mcp.yml"
cat > "$TUNNEL_CONFIG" <<EOF
tunnel: $TUNNEL_ID
credentials-file: $CONFIG_DIR/${TUNNEL_ID}.json

ingress:
  - hostname: $HOSTNAME
    service: http://127.0.0.1:3847
    originRequest:
      noTLSVerify: false
  - service: http_status:404
EOF

echo "  Config written to $TUNNEL_CONFIG"

# Step 6: Test tunnel connectivity
echo ""
echo "Step 4: Testing tunnel..."
TUNNEL_PID=""
SERVER_PID=""
trap 'kill $SERVER_PID $TUNNEL_PID 2>/dev/null || true' EXIT
cloudflared tunnel --config "$TUNNEL_CONFIG" run &
TUNNEL_PID=$!
sleep 5

# Start MCP server briefly to test
bun src/index.ts &
SERVER_PID=$!
sleep 2

HEALTH=$(curl -s --max-time 5 "https://$HOSTNAME/health" 2>/dev/null || echo '{"ok":false}')
echo "  Health check: $HEALTH"

kill $SERVER_PID 2>/dev/null || true
kill $TUNNEL_PID 2>/dev/null || true
wait $SERVER_PID 2>/dev/null || true
wait $TUNNEL_PID 2>/dev/null || true

echo ""
echo "=== Setup Complete ==="
echo ""
echo "Tunnel ID:   $TUNNEL_ID"
echo "Hostname:    https://$HOSTNAME"
echo "Config:      $TUNNEL_CONFIG"
echo ""
echo "Next steps:"
echo "  1. Install launchd services: ./scripts/launchd-install.sh"
echo "  2. Store secrets in Fermi (first Mac only; for another Mac see README.md):"
echo "     wrangler secret put MACOS_MCP_URL  # enter: https://$HOSTNAME"
echo "     wrangler secret put MACOS_MCP_TOKEN  # enter your AGENT_TOKEN from .env"
