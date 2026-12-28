#!/usr/bin/env bash
# Step 2: configure the GitHub identity provider (optional).
# Cloudflare's One-time PIN is built in and always available unless RESTRICT_TO_GITHUB=true.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_api_env

if [[ -z "${GITHUB_CLIENT_ID:-}" || -z "${GITHUB_CLIENT_SECRET:-}" ]]; then
  info "GITHUB_CLIENT_ID/SECRET not set: skipping GitHub IdP. One-time PIN will be used."
  info "Create an OAuth App at https://github.com/settings/developers with callback: https://${CF_TEAM_NAME:-company}.cloudflareaccess.com/cdn-cgi/access/callback"
  exit 0
fi

CALLBACK="https://${CF_TEAM_NAME:-company}.cloudflareaccess.com/cdn-cgi/access/callback"
info "GitHub OAuth app callback URL must be: ${CALLBACK}"
info "Create the OAuth app at https://github.com/settings/developers if you have not already."

IDP_NAME="${GITHUB_IDP_NAME:-GitHub}"
PAYLOAD=$(jq -n \
  --arg name "$IDP_NAME" \
  --arg cid "$GITHUB_CLIENT_ID" \
  --arg csec "$GITHUB_CLIENT_SECRET" \
  '{name: $name, type: "github", config: {client_id: $cid, client_secret: $csec}}')

EXISTING_ID=$(cf_api GET "/access/identity_providers" | jq -r --arg n "$IDP_NAME" '.result[] | select(.name == $n) | .id' | head -n1)

if [[ -n "$EXISTING_ID" && "$EXISTING_ID" != "null" ]]; then
  info "Updating existing identity provider ${IDP_NAME}"
  IDP_ID=$(cf_api PUT "/access/identity_providers/${EXISTING_ID}" "$PAYLOAD" | jq -r '.result.id')
else
  info "Creating identity provider ${IDP_NAME}"
  IDP_ID=$(cf_api POST "/access/identity_providers" "$PAYLOAD" | jq -r '.result.id')
fi

[[ -n "$IDP_ID" && "$IDP_ID" != "null" ]] || die "failed to configure GitHub identity provider"
info "GitHub IdP ready: ${IDP_ID}"
if [[ "${RESTRICT_TO_GITHUB:-false}" == "true" ]]; then
  info "RESTRICT_TO_GITHUB=true: re-run scripts/03-configure-access.sh to restrict apps to GitHub only."
else
  info "One-time PIN remains available as fallback login alongside GitHub."
fi
