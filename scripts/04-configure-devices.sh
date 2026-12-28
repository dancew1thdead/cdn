#!/usr/bin/env bash
# Step 4: configure WARP enrollment policy, split tunnel, and device posture checks.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_api_env

if [[ "${ENABLE_DEVICE_POLICY:-true}" != "true" ]]; then
  info "ENABLE_DEVICE_POLICY is not true: skipping device configuration."
  exit 0
fi

POLICY_NAME="${DEVICE_POLICY_NAME:-Corporate Device Enrollment}"
DEVICE_MATCH="${DEVICE_MATCH:-identity.email matches \".*@${EMAIL_DOMAIN}\$\"}"
PRIVATE_NETWORKS="${PRIVATE_NETWORKS:-}"

# --- Enrollment rule ---
PAYLOAD=$(jq -n \
  --arg name "$POLICY_NAME" \
  --arg match "$DEVICE_MATCH" \
  --arg support "${WARP_SUPPORT_URL:-}" \
  '{name: $name, match: $match, precedence: 100, enabled: true}
   + (if $support != "" then {support_url: $support} else {} end)')

EXISTING_ID=$(cf_api GET "/devices/policy" | jq -r --arg n "$POLICY_NAME" '.result[]? | select(.name == $n) | .id' | head -n1)
if [[ -n "$EXISTING_ID" && "$EXISTING_ID" != "null" ]]; then
  info "Updating WARP enrollment policy ${POLICY_NAME}"
  POLICY_ID=$(cf_api PUT "/devices/policy/${EXISTING_ID}" "$PAYLOAD" | jq -r '.result.id')
else
  info "Creating WARP enrollment policy ${POLICY_NAME}"
  POLICY_ID=$(cf_api POST "/devices/policy" "$PAYLOAD" | jq -r '.result.id')
fi
[[ -n "$POLICY_ID" && "$POLICY_ID" != "null" ]] || die "failed to configure WARP enrollment policy"
info "Device policy id: ${POLICY_ID}"

# --- Split tunnel: route private networks through WARP ---
if [[ -n "$PRIVATE_NETWORKS" ]]; then
  INCLUDE_PAYLOAD=$(jq -n --arg nets "$PRIVATE_NETWORKS" \
    '$nets | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0))
     | map({address: ., description: "Private network"})')
  info "Configuring split tunnel include list: ${PRIVATE_NETWORKS}"
  cf_api PUT "/devices/policy/${POLICY_ID}/include" "$INCLUDE_PAYLOAD" >/dev/null
fi

# --- Device posture checks ---
ensure_posture() {
  local name=$1 payload=$2
  local existing
  existing=$(cf_api GET "/devices/posture" | jq -r --arg n "$name" '.result[]? | select(.name == $n) | .id' | head -n1)
  if [[ -n "$existing" && "$existing" != "null" ]]; then
    info "Updating posture check ${name}"
    cf_api PUT "/devices/posture/${existing}" "$payload" >/dev/null
    printf '%s' "$existing"
  else
    info "Creating posture check ${name}"
    local id
    id=$(cf_api POST "/devices/posture" "$payload" | jq -r '.result.id')
    [[ -n "$id" && "$id" != "null" ]] || die "failed to create posture check ${name}"
    printf '%s' "$id"
  fi
}

if [[ "${DISK_ENCRYPTION_REQUIRED:-true}" == "true" ]]; then
  DISK_PAYLOAD=$(jq -n '{
    name: "Disk Encryption Required",
    type: "disk_encryption",
    match: [{platform: "windows"}, {platform: "mac"}],
    input: {requireAll: true}
  }')
  DISK_ID=$(ensure_posture "Disk Encryption Required" "$DISK_PAYLOAD")
  info "Disk encryption posture check id: ${DISK_ID}"
fi

if [[ -n "${MIN_OS_VERSION:-}" ]]; then
  OS_PAYLOAD=$(jq -n --arg version "$MIN_OS_VERSION" '{
    name: "Minimum OS Version",
    type: "os_version",
    match: [{platform: "windows"}],
    input: {version: $version, operator: ">="}
  }')
  OS_ID=$(ensure_posture "Minimum OS Version" "$OS_PAYLOAD")
  info "OS version posture check id: ${OS_ID}"
fi

cat <<'EOF'

Next steps for devices (manual):
  1. Download WARP: https://developers.cloudflare.com/cloudflare-one/connections/connect-devices/warp/download-warp/
  2. Deploy WARP with your MDM using the team name from .env (CF_TEAM_NAME).
  3. To make a posture check mandatory in Access policies, set POSTURE_CHECK_ID in
     .env to the check id printed above and re-run scripts/03-configure-access.sh.
  4. For Gateway TLS inspection, install the Cloudflare root certificate on all
     devices: https://developers.cloudflare.com/cloudflare-one/connections/connect-devices/warp/user-side-certificates/
EOF
