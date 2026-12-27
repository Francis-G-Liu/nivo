#!/usr/bin/env bash
# Nivo Feed & Connector Server — one-line automated installer (Linux / WSL2 / macOS / Git Bash)
# Usage:
#   wget -qO- https://raw.githubusercontent.com/Francis-G-Liu/nivo/dev/0.5.3-web-search/deploy/feed-docker/install.sh | bash
# Optional env overrides (for unattended runs):
#   NIVO_DIR, NIVO_REF, LLM_BASE_URL, LLM_API_KEY, LLM_MODEL, HTTP_PROXY, BARK_DEVICE_KEY, BARK_MINIMAL_PRIVACY, NIVO_SKIP_UP=1, NIVO_NONINTERACTIVE=1
set -euo pipefail

REPO_OWNER="Francis-G-Liu"
REPO_NAME="nivo"
NIVO_REF="${NIVO_REF:-dev/0.5.3-web-search}"
INSTALL_DIR="${NIVO_DIR:-$HOME/nivo-feed}"
TARBALL_URL="https://codeload.github.com/${REPO_OWNER}/${REPO_NAME}/tar.gz/refs/heads/${NIVO_REF}"

say() { printf '\033[1;34m[nivo-feed]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[nivo-feed]\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31m[nivo-feed]\033[0m %s\n' "$*" >&2; exit 1; }

has_cmd() { command -v "$1" >/dev/null 2>&1; }

prompt() {
  local var_name="$1" label="$2" default_val="${3:-}" secret="${4:-0}"
  local current="${!var_name:-}"
  if [ -n "$current" ]; then return 0; fi
  if [ "${NIVO_NONINTERACTIVE:-0}" = "1" ] || [ ! -r /dev/tty ]; then
    printf -v "$var_name" '%s' "$default_val"
    return 0
  fi
  local input=""
  if [ "$secret" = "1" ]; then
    if [ -n "$default_val" ]; then
      read -rsp "$label [$default_val]: " input </dev/tty || true
    else
      read -rsp "$label: " input </dev/tty || true
    fi
    printf '\n' >/dev/tty
  else
    if [ -n "$default_val" ]; then
      read -rp "$label [$default_val]: " input </dev/tty || true
    else
      read -rp "$label: " input </dev/tty || true
    fi
  fi
  printf -v "$var_name" '%s' "${input:-$default_val}"
}

rand_hex32() {
  if has_cmd openssl; then
    openssl rand -hex 32
  elif has_cmd python3; then
    python3 -c 'import secrets; print(secrets.token_hex(32))'
  elif [ -r /dev/urandom ]; then
    od -An -N32 -tx1 /dev/urandom | tr -d ' \n'
  else
    die "Need openssl, python3, or /dev/urandom to generate random secrets."
  fi
}

download_file() {
  local url="$1" dest="$2"
  if has_cmd wget; then
    wget -qO "$dest" "$url"
  elif has_cmd curl; then
    curl -fsSL "$url" -o "$dest"
  else
    die "Need wget or curl to download files."
  fi
}

detect_lan_ip() {
  if has_cmd hostname; then
    local ips
    ips="$(hostname -I 2>/dev/null || true)"
    for ip in $ips; do
      case "$ip" in
        127.*|172.17.*|172.18.*|::*) continue ;;
        *.*.*.*) printf '%s' "$ip"; return 0 ;;
      esac
    done
  fi
  if has_cmd ip; then
    ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}' || true
    return 0
  fi
  printf '<YOUR-WINDOWS-LAN-IP>'
}

main() {
  has_cmd docker || die "Docker is not installed. Install Docker Desktop (Windows) or Docker Engine first."
  docker compose version >/dev/null 2>&1 || die "'docker compose' plugin is missing. Please update Docker Desktop / Engine."
  has_cmd tar || die "'tar' is required."

  if [ "${NIVO_SKIP_UP:-0}" != "1" ]; then
    docker info >/dev/null 2>&1 || die "Docker daemon is not running. Start Docker Desktop first and retry."
  fi

  say "Downloading deploy/feed-docker from ${REPO_OWNER}/${REPO_NAME} (${NIVO_REF})..."
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  download_file "$TARBALL_URL" "$TMP_DIR/repo.tar.gz"
  tar -xzf "$TMP_DIR/repo.tar.gz" -C "$TMP_DIR"

  SRC_DIR="$(find "$TMP_DIR" -maxdepth 3 -type d -path '*/deploy/feed-docker' | head -n 1)"
  [ -n "$SRC_DIR" ] || die "Could not locate deploy/feed-docker in downloaded archive."

  mkdir -p "$INSTALL_DIR"
  # Copy updated compose/config/server code while preserving existing .env and data/
  for item in docker-compose.yml .env.example README.md searxng server install.sh install.ps1; do
    if [ -e "$SRC_DIR/$item" ]; then
      rm -rf "${INSTALL_DIR:?}/$item"
      cp -R "$SRC_DIR/$item" "$INSTALL_DIR/$item"
    fi
  done
  mkdir -p "$INSTALL_DIR/data/nivo" "$INSTALL_DIR/data/bark"
  chmod +x "$INSTALL_DIR/install.sh" 2>/dev/null || true

  ENV_FILE="$INSTALL_DIR/.env"
  if [ -f "$ENV_FILE" ]; then
    say "Existing .env found at $ENV_FILE — keeping your secrets and settings."
  else
    say "Creating new .env configuration..."
    NIVO_API_TOKEN="${NIVO_API_TOKEN:-$(rand_hex32)}"
    NIVO_ENCRYPTION_KEY="${NIVO_ENCRYPTION_KEY:-$(rand_hex32)}"
    LLM_BASE_URL="${LLM_BASE_URL:-}"
    LLM_API_KEY="${LLM_API_KEY:-}"
    LLM_MODEL="${LLM_MODEL:-}"
    HTTP_PROXY="${HTTP_PROXY:-}"
    BARK_DEVICE_KEY="${BARK_DEVICE_KEY:-}"
    BARK_MINIMAL_PRIVACY="${BARK_MINIMAL_PRIVACY:-false}"

    prompt LLM_BASE_URL "LLM Base URL (OpenAI-compatible)" "https://api.openai.com/v1"
    prompt LLM_API_KEY "LLM API Key (leave empty to edit .env later)" "" 1
    prompt LLM_MODEL "LLM Model" "gpt-4o-mini"
    prompt HTTP_PROXY "Optional proxy for Docker (e.g. http://host.docker.internal:7890)" ""
    prompt BARK_DEVICE_KEY "Optional Bark Device Key (leave empty to set later)" ""

    cat > "$ENV_FILE" <<EOF
NIVO_API_TOKEN=${NIVO_API_TOKEN}
NIVO_ENCRYPTION_KEY=${NIVO_ENCRYPTION_KEY}

NIVO_BIND=0.0.0.0
NIVO_PORT=8787
BARK_BIND=0.0.0.0
BARK_PORT=8085

HTTP_PROXY=${HTTP_PROXY}
HTTPS_PROXY=${HTTP_PROXY}
NO_PROXY=localhost,127.0.0.1,searxng,bark-server,nivo-feed-server,host.docker.internal

LLM_BASE_URL=${LLM_BASE_URL}
LLM_API_KEY=${LLM_API_KEY}
LLM_MODEL=${LLM_MODEL}
LLM_TIMEOUT_MS=90000

FEED_HIGH_WATER=50
FEED_PULL_BATCH=25
FEED_REFILL_CHUNK=6
FEED_MAX_DAILY_ITEMS=300
FEED_DEDUP_DAYS=7
FEED_EXPIRE_HOURS=72
FEED_REFILL_INTERVAL_SEC=900
FEED_LANGUAGE=zh-Hans

CONNECTOR_DEFAULT_MODE=read_only
CONNECTOR_PATROL_INTERVAL_SEC=600
CONNECTOR_APPROVAL_TTL_SEC=600

BARK_DEVICE_KEY=${BARK_DEVICE_KEY}
BARK_MINIMAL_PRIVACY=${BARK_MINIMAL_PRIVACY}
NTFY_URL=
TELEGRAM_BOT_TOKEN=
TELEGRAM_CHAT_ID=

CLOUDFLARE_TUNNEL_TOKEN=
EOF
    chmod 600 "$ENV_FILE"
    say "Generated .env at $ENV_FILE"
    if [ -z "$LLM_API_KEY" ]; then
      warn "LLM_API_KEY is empty; fill it in $ENV_FILE and re-run 'docker compose up -d nivo-feed-server' before generating Feed stories."
    fi
  fi

  if [ "${NIVO_SKIP_UP:-0}" = "1" ]; then
    say "NIVO_SKIP_UP=1 set; files installed to $INSTALL_DIR without starting Docker."
    exit 0
  fi

  say "Starting Docker Compose stack in $INSTALL_DIR..."
  (cd "$INSTALL_DIR" && docker compose up -d --build)

  say "Waiting for health check at http://127.0.0.1:8787/health ..."
  HEALTHY=0
  for _ in $(seq 1 20); do
    if (has_cmd curl && curl -fsS http://127.0.0.1:8787/health >/dev/null 2>&1) || \
       (has_cmd wget && wget -qO- http://127.0.0.1:8787/health >/dev/null 2>&1); then
      HEALTHY=1
      break
    fi
    sleep 2
  done

  LAN_IP="$(detect_lan_ip)"
  API_TOKEN="$(grep -E '^NIVO_API_TOKEN=' "$ENV_FILE" | head -n 1 | cut -d= -f2- || true)"

  printf '\n'
  if [ "$HEALTHY" = "1" ]; then
    say "SUCCESS! Nivo Feed & Connector Server is up and healthy."
  else
    warn "Containers started, but /health did not respond yet. Check: cd $INSTALL_DIR && docker compose logs -f nivo-feed-server"
  fi
  cat <<EOF

  Install dir   : ${INSTALL_DIR}
  Nivo App URL  : http://${LAN_IP}:8787
  Bark Server   : http://${LAN_IP}:8085
  Bearer Token  : ${API_TOKEN}

  Next step on iPhone:
    Nivo -> Settings -> Cloud Server -> enable "Use Cloud Feed & Connectors"
    Enter URL and Bearer Token above, then tap "Test Connection".
    (Outside home Wi-Fi, install Tailscale or configure CLOUDFLARE_TUNNEL_TOKEN.)
EOF
}

main "$@"
