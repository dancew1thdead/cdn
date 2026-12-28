#!/usr/bin/env bash
# Shared helpers for the Cloudflare Zero Trust deployment scripts.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CF_API_BASE="${CF_API_BASE:-https://api.cloudflare.com/client/v4}"

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

info() {
  printf '==> %s\n' "$*" >&2
}

warn() {
  printf 'WARN: %s\n' "$*" >&2
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"
}

load_env() {
  [[ -f "${ROOT_DIR}/.env" ]] || die ".env not found. Copy .env.example to .env and fill it in."
  set -a
  # shellcheck disable=SC1091
  source "${ROOT_DIR}/.env"
  set +a
}

require_var() {
  local name=$1
  [[ -n "${!name:-}" ]] || die "${name} is not set in .env"
}

require_api_env() {
  require_cmd curl
  require_cmd jq
  require_var CF_API_TOKEN
  require_var CF_ACCOUNT_ID
}

# cf_api METHOD PATH [JSON_DATA]
# Calls the account-scoped Cloudflare API and prints the JSON response.
cf_api() {
  local method=$1 path=$2 data=${3:-}
  local url="${CF_API_BASE}/accounts/${CF_ACCOUNT_ID}${path}"
  local args=(-sS -X "$method" "$url"
    -H "Authorization: Bearer ${CF_API_TOKEN}"
    -H "Content-Type: application/json")
  if [[ -n "$data" ]]; then
    args+=(--data-binary "$data")
  fi

  local resp
  resp=$(curl "${args[@]}") || die "curl failed for ${method} ${path}"
  if [[ "$(jq -r '.success // false' <<<"$resp" 2>/dev/null || echo false)" != "true" ]]; then
    die "API ${method} ${path} failed: $(jq -c '.errors // .' <<<"$resp" 2>/dev/null || printf '%s' "$resp")"
  fi
  printf '%s' "$resp"
}

# render_template TEMPLATE OUTPUT
# Replaces {{KEY}} with the exported environment variable KEY.
# Lines between # {{IF:KEY}} and # {{ENDIF}} are emitted only when KEY is non-empty.
render_template() {
  local tmpl=$1 out=$2
  [[ -f "$tmpl" ]] || die "template not found: $tmpl"
  mkdir -p "$(dirname "$out")"
  awk '
    BEGIN { skip = 0 }
    {
      line = $0
      if (match(line, /\{\{IF:[A-Z0-9_]+\}\}/)) {
        key = substr(line, RSTART + 5, RLENGTH - 7)
        skip = (ENVIRON[key] == "" ? 1 : 0)
        next
      }
      if (match(line, /\{\{ENDIF\}\}/)) {
        skip = 0
        next
      }
      if (skip) next
      while (match(line, /\{\{[A-Z0-9_]+\}\}/)) {
        key = substr(line, RSTART + 2, RLENGTH - 4)
        val = ENVIRON[key]
        if (val == "") {
          printf "ERROR: template variable %s is empty\n", key > "/dev/stderr"
          exit 1
        }
        line = substr(line, 1, RSTART - 1) val substr(line, RSTART + RLENGTH)
      }
      print line
    }
  ' "$tmpl" > "$out"
}
