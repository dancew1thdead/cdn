# Cloudflare Zero Trust Deployment Bundle

Deploys Cloudflare Tunnel + Access (Zero Trust) for internal applications using
GitHub as the primary identity provider, with Cloudflare's built-in One-time PIN
available as a fallback login.

Repository: https://github.com/dancew1thdead/cdn

## Contents

| File | Purpose |
|------|---------|
| `.env.example` | All configuration variables; copy to `.env` and fill in |
| `cloudflared/config.yml.tmpl` | Tunnel ingress template rendered by step 1 |
| `scripts/lib.sh` | Shared helpers (env loading, API wrapper, template rendering) |
| `scripts/00-quick-tunnel.sh` | Domain-less test tunnel via `*.trycloudflare.com` (no login, no Access protection) |
| `scripts/01-setup-tunnel.sh` | Install `cloudflared`, create tunnel, route DNS, install systemd service (run on the app server) |
| `scripts/02-configure-idp.sh` | Create/update the GitHub identity provider (optional) |
| `scripts/03-configure-access.sh` | Create the allow group, Access apps, and policies |
| `scripts/04-configure-devices.sh` | WARP enrollment policy, split tunnel, device posture checks |
| `scripts/05-enable-logpush.sh` | Optional Logpush job for Access audit logs |

## Prerequisites

- Cloudflare account with Zero Trust enabled (Free tier covers up to 50 users)
- A domain managed by Cloudflare DNS
- A Linux server for `cloudflared` with `curl`, `jq`, and `sudo` access
- (Optional) GitHub OAuth App for GitHub SSO:
  - Homepage URL: `https://<CF_TEAM_NAME>.cloudflareaccess.com`
  - Authorization callback URL: `https://<CF_TEAM_NAME>.cloudflareaccess.com/cdn-cgi/access/callback`
- An API token with: Access: Apps and Policies (Edit), Access: Organizations, Identity
  Providers, and Groups (Edit), Access: Device Posture (Edit), and Logpush (Edit, if used)

## No Domain Yet

Cloudflare Access requires hostnames in a domain (zone) added to your Cloudflare
account — `*.trycloudflare.com` quick tunnels cannot be protected by Access.

- To test tunnel connectivity without a domain: `bash scripts/00-quick-tunnel.sh http://localhost:8080`
  (prints a random `https://<random>.trycloudflare.com` URL; no login, no Access).
- Once you have a domain in Cloudflare, fill the `*_HOST`/`*_SERVICE` variables in
  `.env` and run steps 1–5 as usual.

## Quick Start

```bash
cp .env.example .env
# Edit .env: at minimum CF_API_TOKEN, CF_ACCOUNT_ID, EMAIL_DOMAIN, and app hostnames
```

### 1. Tunnel (on the app server)

Authenticate manually first (interactive browser login; the script never triggers it):

```bash
cloudflared tunnel login
```

Then run the setup script:

```bash
bash scripts/01-setup-tunnel.sh
```

Creates/reuses the named tunnel, renders `/etc/cloudflared/config.yml`, routes DNS
for every configured hostname, and installs/starts the systemd service. If
`~/.cloudflared/cert.pem` is missing, the script exits and reminds you to run the
login command.

### 2. Identity provider (GitHub + One-time PIN fallback)

Create a GitHub OAuth App at https://github.com/settings/developers:
- Homepage URL: `https://<CF_TEAM_NAME>.cloudflareaccess.com`
- Authorization callback URL: `https://<CF_TEAM_NAME>.cloudflareaccess.com/cdn-cgi/access/callback`

Put `GITHUB_CLIENT_ID` and `GITHUB_CLIENT_SECRET` into `.env` (keep
`RESTRICT_TO_GITHUB=false` so One-time PIN stays available as fallback), then:

```bash
bash scripts/02-configure-idp.sh
```

Creates or updates the GitHub IdP. If the credentials are blank, the script exits
with a reminder and Access uses One-time PIN only.

### 3. Access applications and policies

```bash
bash scripts/03-configure-access.sh
```

Creates an allow group matching `EMAIL_DOMAIN`, then creates (or reuses) an Access
application per configured hostname and attaches an Allow policy. If
`POSTURE_CHECK_ID` is set, the policy additionally requires that device posture check.

### 4. Devices and posture (optional)

```bash
bash scripts/04-configure-devices.sh
```

Creates the WARP enrollment rule, sets split-tunnel include CIDRs, and creates disk
encryption and minimum OS version posture checks. Enroll devices afterward via MDM.

### 5. Logpush (optional)

```bash
# Set LOGPUSH_ENABLED=true and LOGPUSH_DESTINATION_CONF in .env first
bash scripts/05-enable-logpush.sh
```

## Verification

```bash
# Tunnel health
cloudflared tunnel info internal-apps

# Service logs
sudo journalctl -u cloudflared -f

# Browser test: visit each hostname; you should be redirected to Cloudflare Access
# and prompted for One-time PIN or GitHub login.

# SSH through Access
cloudflared access ssh --hostname ssh.company.com
```

## Audit log query (GraphQL)

```bash
curl -sS -X POST "https://api.cloudflare.com/client/v4/graphql" \
  -H "Authorization: Bearer ${CF_API_TOKEN}" \
  -H "Content-Type: application/json" \
  --data "{\"query\": \"{ viewer { accounts(filter: {accountTag: \\\"${CF_ACCOUNT_ID}\\\"}) { accessLoginRequestsAdaptiveGroups(filter: {datetime_gt: \\\"2026-01-01T00:00:00Z\\\"}, limit: 100, orderBy: [count_DESC]) { dimensions { action appName userEmail country } count } } } }\"}"
```

## Pitfalls

- Access policies are deny-by-default: any application with no Allow policy denies all traffic.
- The tunnel config requires the catch-all `http_status:404` ingress rule as the last entry.
- If a hostname is removed from `.env`, leave the rest of its pair empty too — the
  `{{IF:...}}` blocks in `cloudflared/config.yml.tmpl` skip the whole route, but a
  host set without a matching service still fails rendering.
- GitHub OAuth callback must match the exact Zero Trust team name (`CF_TEAM_NAME`).
- For Gateway TLS inspection, the Cloudflare root certificate must be installed on all devices; some apps break under TLS interception.
- Tunnel high availability requires running multiple `cloudflared` replicas (same tunnel id) or a second tunnel for failover.
- `cloudflared tunnel route dns` errors if a DNS record already exists; re-runs are safe (warned and skipped).
- The API endpoints used by these scripts assume current Cloudflare One APIs; verify with a test account before production rollout.
