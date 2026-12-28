#!/usr/bin/env bash
# Domain-less test: expose one local service via a random *.trycloudflare.com URL.
# No Cloudflare login, no DNS zone, and NO Access protection. For testing only.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
require_cmd cloudflared

SERVICE="${1:-}"
if [[ -z "$SERVICE" ]]; then
  SERVICE="${WIKI_SERVICE:-${GIT_SERVICE:-${GRAFANA_SERVICE:-${SSH_SERVICE:-}}}}"
fi
[[ -n "$SERVICE" ]] || die "usage: $0 <service-url>  (e.g. http://localhost:8080)"

info "Starting quick tunnel -> ${SERVICE}"
info "URL will be https://<random>.trycloudflare.com — NOT protected by Access. Ctrl+C to stop."
exec cloudflared tunnel --url "$SERVICE"
