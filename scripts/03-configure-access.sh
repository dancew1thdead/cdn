#!/usr/bin/env bash
# Step 3: create the Access group, Access applications, and identity-aware policies.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_api_env
require_var EMAIL_DOMAIN

GROUP_NAME="${ACCESS_GROUP_NAME:-Allow Company Users}"
SESSION_DURATION="${SESSION_DURATION:-8h}"
SSH_SESSION_DURATION="${SSH_SESSION_DURATION:-4h}"
POSTURE_CHECK_ID="${POSTURE_CHECK_ID:-}"

# --- Ensure the allow group ---
GROUP_ID=$(cf_api GET "/access/groups" | jq -r --arg n "$GROUP_NAME" '.result[] | select(.name == $n) | .id' | head -n1)
if [[ -z "$GROUP_ID" || "$GROUP_ID" == "null" ]]; then
  info "Creating Access group ${GROUP_NAME}"
  GROUP_PAYLOAD=$(jq -n --arg name "$GROUP_NAME" --arg domain "$EMAIL_DOMAIN" \
    '{name: $name, include: [{email_domain: {domain: $domain}}]}')
  GROUP_ID=$(cf_api POST "/access/groups" "$GROUP_PAYLOAD" | jq -r '.result.id')
else
  info "Using existing Access group ${GROUP_NAME}"
fi
[[ -n "$GROUP_ID" && "$GROUP_ID" != "null" ]] || die "failed to create Access group"
info "Group id: ${GROUP_ID}"

# --- Optional: restrict login to GitHub ---
ALLOWED_IDPS_JSON='null'
if [[ "${RESTRICT_TO_GITHUB:-false}" == "true" ]]; then
  GH_ID=$(cf_api GET "/access/identity_providers" | jq -r '.result[] | select(.type == "github") | .id' | head -n1)
  [[ -n "$GH_ID" && "$GH_ID" != "null" ]] || die "RESTRICT_TO_GITHUB=true but no GitHub IdP exists. Run 02-configure-idp.sh first."
  ALLOWED_IDPS_JSON=$(jq -cn --arg id "$GH_ID" '[$id]')
  info "Restricting Access apps to GitHub IdP ${GH_ID}"
fi

# --- App definitions: Name|Hostname|Type|Session ---
APPS=()
if [[ -n "${WIKI_HOST:-}" ]]; then
  APPS+=("Internal Wiki|${WIKI_HOST}|self_hosted|${SESSION_DURATION}")
fi
if [[ -n "${GIT_HOST:-}" ]]; then
  APPS+=("Internal Git|${GIT_HOST}|self_hosted|${SESSION_DURATION}")
fi
if [[ -n "${GRAFANA_HOST:-}" ]]; then
  APPS+=("Grafana|${GRAFANA_HOST}|self_hosted|${SESSION_DURATION}")
fi
if [[ -n "${SSH_HOST:-}" ]]; then
  APPS+=("SSH Access|${SSH_HOST}|ssh|${SSH_SESSION_DURATION}")
fi
[[ ${#APPS[@]} -gt 0 ]] || die "no app hostnames set in .env"

ensure_app() {
  local name=$1 host=$2 type=$3 session=$4
  local existing
  existing=$(cf_api GET "/access/apps?per_page=1000" | jq -r --arg d "$host" '.result[] | select(.domain == $d) | .id' | head -n1)
  if [[ -n "$existing" && "$existing" != "null" ]]; then
    info "App ${name} (${host}) already exists: ${existing}"
    printf '%s' "$existing"
    return
  fi

  local payload
  payload=$(jq -n \
    --arg name "$name" \
    --arg domain "$host" \
    --arg type "$type" \
    --arg session "$session" \
    --argjson allowed "$ALLOWED_IDPS_JSON" \
    '{
      name: $name,
      domain: $domain,
      type: $type,
      session_duration: $session,
      auto_redirect_to_identity: false,
      http_only_cookie_attribute: true,
      same_site_cookie_attribute: "lax"
    }
    + (if ($allowed != null and ($allowed | length) > 0) then {allowed_idps: $allowed} else {} end)')

  info "Creating Access app ${name} (${host}, type ${type})"
  local id
  id=$(cf_api POST "/access/apps" "$payload" | jq -r '.result.id')
  [[ -n "$id" && "$id" != "null" ]] || die "failed to create app ${name}"
  printf '%s' "$id"
}

ensure_policy() {
  local app_id=$1 app_name=$2
  local policy_name="Allow ${EMAIL_DOMAIN}"
  local payload
  payload=$(jq -n \
    --arg name "$policy_name" \
    --arg gid "$GROUP_ID" \
    --arg posture "$POSTURE_CHECK_ID" \
    '{
      name: $name,
      decision: "allow",
      precedence: 1,
      include: [{group: {id: $gid}}]
    }
    + (if $posture != "" then {require: [{device_posture: {integration_uid: $posture}}]} else {} end)')

  local existing
  existing=$(cf_api GET "/access/apps/${app_id}/policies" | jq -r --arg n "$policy_name" '.result[] | select(.name == $n) | .id' | head -n1)
  if [[ -n "$existing" && "$existing" != "null" ]]; then
    info "  Updating policy on ${app_name}"
    cf_api PUT "/access/apps/${app_id}/policies/${existing}" "$payload" >/dev/null
  else
    info "  Creating policy on ${app_name}"
    cf_api POST "/access/apps/${app_id}/policies" "$payload" >/dev/null
  fi
}

for entry in "${APPS[@]}"; do
  IFS='|' read -r app_name host app_type app_session <<<"$entry"
  app_id=$(ensure_app "$app_name" "$host" "$app_type" "$app_session")
  ensure_policy "$app_id" "$app_name"
done

info "Access applications and policies configured."
