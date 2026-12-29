#!/bin/bash
set -euo pipefail

echo "=== MacOSMCP Install ==="

# Homebrew is only needed for tools that are not installed yet
if ! command -v cliclick >/dev/null 2>&1 || ! command -v cloudflared >/dev/null 2>&1; then
  command -v brew >/dev/null 2>&1 || {
    echo "Install cliclick and cloudflared, or Homebrew to get them: https://brew.sh"
    exit 1
  }
  echo "Installing system dependencies..."
  brew install cliclick cloudflared 2>/dev/null || true
fi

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

(source ./.env) || { echo "Fix .env first: it cannot be read as shell variables"; exit 1; }

# The value .env gives NAME; empty if it has none or still the example hostname
env_value() {
  (unset "$1"; source ./.env; if [ "${!1:-}" != "mac.example.com" ]; then echo "${!1:-}"; fi)
}

# Writes NAME=value to .env unless .env already has a value for NAME
add_to_env() {
  local current rest
  current="$(env_value "$1")"
  if [ -n "$current" ]; then
    [ "$current" = "$2" ] || echo "Kept $1=$current from .env; edit .env to change it to $2"
    return
  fi
  case "$2" in
    -*|*[!A-Za-z0-9._-]*) echo "Not a valid $1: $2"; exit 1 ;;
  esac
  rest="$(grep -av "^$1=" .env || true)"
  printf '%s\n%s=%s\n' "$rest" "$1" "$2" > .env
}

if [ -z "${TUNNEL_HOSTNAME:-}" ] && [ -z "$(env_value TUNNEL_HOSTNAME)" ]; then
  if [ -t 0 ]; then
    read -r -p "Public hostname for this Mac (e.g. mac.example.com): " TUNNEL_HOSTNAME
  fi
  if [ -z "${TUNNEL_HOSTNAME:-}" ]; then
    echo "IMPORTANT: Set TUNNEL_HOSTNAME in .env; the server does not start without it"
  fi
fi
[ -z "${TUNNEL_HOSTNAME:-}" ] || add_to_env TUNNEL_HOSTNAME "$TUNNEL_HOSTNAME"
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
