#!/usr/bin/env bash
# Step 1: install cloudflared, create the named tunnel, route DNS, and start the service.
# Run this on the Linux host that runs (or can reach) the internal applications.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_var TUNNEL_NAME

if [[ $EUID -eq 0 ]]; then SUDO=""; else SUDO="sudo"; fi

# --- Install cloudflared ---
if ! command -v cloudflared >/dev/null 2>&1; then
  [[ "$(uname -s)" == "Linux" ]] || die "cloudflared is not installed. Install it from https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/"
  info "Installing cloudflared"
  pkg=/tmp/cloudflared.deb
  curl -fL "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64.deb" -o "$pkg" \
    || die "failed to download cloudflared"
  $SUDO dpkg -i "$pkg"
fi
command -v jq >/dev/null 2>&1 || die "jq is required (apt install jq)"
require_cmd awk

CF_DIR="${HOME}/.cloudflared"
mkdir -p "$CF_DIR"

# --- Authenticate (manual step, never automated) ---
if [[ ! -f "${CF_DIR}/cert.pem" ]]; then
  cat >&2 <<'EOF'
ERROR: cloudflared is not logged in (~/.cloudflared/cert.pem not found).
Run the login command manually, then re-run this script:

  cloudflared tunnel login
EOF
  exit 1
fi

# --- Create the named tunnel if it does not exist ---
tunnel_list() {
  cloudflared tunnel list --output json 2>/dev/null || printf '[]'
}

TUNNEL_ID=$(tunnel_list | jq -r --arg n "$TUNNEL_NAME" '.[] | select(.name == $n) | .id' | head -n1)
if [[ -z "$TUNNEL_ID" || "$TUNNEL_ID" == "null" ]]; then
  info "Creating tunnel ${TUNNEL_NAME}"
  cloudflared tunnel create "$TUNNEL_NAME"
  TUNNEL_ID=$(tunnel_list | jq -r --arg n "$TUNNEL_NAME" '.[] | select(.name == $n) | .id' | head -n1)
fi
[[ -n "$TUNNEL_ID" && "$TUNNEL_ID" != "null" ]] || die "could not determine tunnel id"
info "Tunnel ${TUNNEL_NAME} id: ${TUNNEL_ID}"

CRED_FILE_SRC="${CF_DIR}/${TUNNEL_ID}.json"
[[ -f "$CRED_FILE_SRC" ]] || die "tunnel credentials not found: ${CRED_FILE_SRC}"

# --- Render config ---
export TUNNEL_ID
export CREDENTIALS_FILE="/etc/cloudflared/${TUNNEL_ID}.json"
render_template "${ROOT_DIR}/cloudflared/config.yml.tmpl" "${CF_DIR}/config.yml"
info "Rendered ${CF_DIR}/config.yml"

# --- Route DNS for each configured hostname ---
HOST_COUNT=0
for host in "${WIKI_HOST:-}" "${GIT_HOST:-}" "${GRAFANA_HOST:-}" "${SSH_HOST:-}"; do
  [[ -n "$host" ]] || continue
  HOST_COUNT=$((HOST_COUNT + 1))
  info "Routing DNS ${host} -> ${TUNNEL_NAME}"
  cloudflared tunnel route dns "$TUNNEL_NAME" "$host" || warn "DNS route for ${host} already exists or failed; check the Cloudflare dashboard"
done
if [[ $HOST_COUNT -eq 0 ]]; then
  warn "no app hostnames configured in .env; tunnel will answer 404 for all requests (no domain yet? see scripts/00-quick-tunnel.sh)"
fi

# --- Install as a systemd service ---
$SUDO mkdir -p /etc/cloudflared
$SUDO cp "${CF_DIR}/config.yml" /etc/cloudflared/config.yml
$SUDO cp "$CRED_FILE_SRC" "$CREDENTIALS_FILE"
$SUDO chmod 600 "$CREDENTIALS_FILE"

if command -v systemctl >/dev/null 2>&1; then
  if ! systemctl list-unit-files 2>/dev/null | grep -q '^cloudflared\.service'; then
    info "Installing cloudflared systemd service"
    $SUDO cloudflared service install
  fi
  $SUDO systemctl enable cloudflared
  $SUDO systemctl restart cloudflared
  sleep 3
  systemctl --no-pager --full status cloudflared || true
else
  warn "systemctl not found; start the tunnel manually: cloudflared tunnel --config /etc/cloudflared/config.yml run"
fi

info "Verifying tunnel"
cloudflared tunnel info "$TUNNEL_NAME"
info "Done. Tunnel ${TUNNEL_NAME} (${TUNNEL_ID}) is configured."
