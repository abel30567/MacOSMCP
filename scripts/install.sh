#!/bin/bash
set -euo pipefail

echo "=== MacOSMCP Install ==="

command -v brew >/dev/null 2>&1 || { echo "Install Homebrew first: https://brew.sh"; exit 1; }

echo "Installing system dependencies..."
brew install cliclick cloudflared 2>/dev/null || true

mkdir -p ~/.macos-mcp

if [ ! -f .env ]; then
  TOKEN=$(openssl rand -hex 32)
  cat > .env <<EOF
AGENT_TOKEN=$TOKEN
PORT=3847
ALLOWED_PATHS=$HOME,/tmp
LOG_DIR=$HOME/.macos-mcp
EOF
  echo ""
  echo "Generated .env with AGENT_TOKEN"
  echo "IMPORTANT: Save this token — you'll need it for the Fermi Worker config"
  echo "Token: $TOKEN"
  echo ""
fi

# Adds NAME=value to .env if .env has no value for NAME yet
add_to_env() {
  if grep -q "^$1=." .env; then return; fi
  [ -z "$(tail -c 1 .env)" ] || echo >> .env
  echo "$1=$2" >> .env
}

if ! grep -q "^TUNNEL_HOSTNAME=." .env; then
  if [ -z "${TUNNEL_HOSTNAME:-}" ] && [ -t 0 ]; then
    read -r -p "Public hostname for this Mac (e.g. mac.example.com): " TUNNEL_HOSTNAME
  fi
  if [ -n "${TUNNEL_HOSTNAME:-}" ]; then
    add_to_env TUNNEL_HOSTNAME "$TUNNEL_HOSTNAME"
  else
    echo "IMPORTANT: Set TUNNEL_HOSTNAME in .env; the server does not start without it"
  fi
fi
[ -z "${TUNNEL_NAME:-}" ] || add_to_env TUNNEL_NAME "$TUNNEL_NAME"

echo "Installing Node dependencies..."
bun install

echo ""
echo "=== Done ==="
echo ""
echo "Next steps:"
echo "  1. Test locally:     bun run dev"
echo "  2. Setup tunnel:     ./scripts/tunnel-setup.sh"
echo "  3. Install services: ./scripts/launchd-install.sh"
