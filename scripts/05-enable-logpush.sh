#!/usr/bin/env bash
# Step 5 (optional): stream Access audit logs to external storage via Logpush.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_api_env

if [[ "${LOGPUSH_ENABLED:-false}" != "true" ]]; then
  info "LOGPUSH_ENABLED is not true: skipping Logpush job."
  exit 0
fi
require_var LOGPUSH_DESTINATION_CONF

JOB_NAME="${LOGPUSH_JOB_NAME:-access-audit-logs}"

FIELDS='["RayID","Action","Allowed","AppDomain","AppUUID","Connection","Country","CreatedAt","Email","IPAddress","PurposeJustificationPrompt","PurposeJustificationResponse","TemporaryAccessDuration","UserUID"]'

PAYLOAD=$(jq -n \
  --arg name "$JOB_NAME" \
  --arg dest "$LOGPUSH_DESTINATION_CONF" \
  --argjson fields "$FIELDS" \
  '{
    name: $name,
    dataset: "access_requests",
    enabled: true,
    destination_conf: $dest,
    output_options: {field_names: $fields, timestamp_format: "rfc3339"}
  }')

EXISTING_ID=$(cf_api GET "/logpush/jobs?dataset=access_requests" | jq -r --arg n "$JOB_NAME" '.result[]? | select(.name == $n) | .id' | head -n1)
if [[ -n "$EXISTING_ID" && "$EXISTING_ID" != "null" ]]; then
  info "Updating Logpush job ${JOB_NAME}"
  cf_api PUT "/logpush/jobs/${EXISTING_ID}" "$PAYLOAD" >/dev/null
else
  info "Creating Logpush job ${JOB_NAME}"
  cf_api POST "/logpush/jobs" "$PAYLOAD" >/dev/null
fi

info "Logpush job ${JOB_NAME} configured for dataset access_requests."
