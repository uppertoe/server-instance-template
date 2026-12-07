#!/usr/bin/env bash
# Release hook for the self-hosted ntfy push server. Run from the repo root by
# the ~/deploy helper. Idempotent.
set -euo pipefail

# Start ntfy through compose so the digest-pinned ntfy-init service owns the
# volume-permission fix. Do not use ad-hoc helper images here; CI only enforces
# image pinning and runtime controls for declared compose services.
docker compose up -d --wait ntfy

# Bootstrap the admin user (password from apps/ntfy/.env) if it is missing.
# Idempotent by attempting the add and tolerating the "already exists" outcome,
# rather than pre-checking `ntfy user list`: just after the force-recreate above
# the container can answer an empty list before its auth DB is ready, which would
# make the pre-check spuriously add and then abort the whole deploy (set -e).
# Read the three named keys as data; never `source` the file. This hook runs
# as root under vps-deploy while .env is owned by the deploy user, so sourcing
# it would let a deploy-level write run shell as root (2026-10-31 review).
# A missing file or key gives an empty value. Under pipefail a bare grep that
# finds nothing would end the hook, and with it the whole deploy, with grep's
# status (2 for a missing file), which provision.sh then read as a checkpoint
# for a person (backbar.run, 2026-12-07).
env_value() {
  [ -f "$1" ] || return 0
  { grep -E "^${2}=" "$1" 2>/dev/null || true; } | tail -n 1 | cut -d= -f2- | sed -e "s/^[\"']//" -e "s/[\"']\$//"
}
NTFY_ADMIN_PASSWORD="$(env_value apps/ntfy/.env NTFY_ADMIN_PASSWORD)"
NTFY_DEPLOY_PASSWORD="$(env_value apps/ntfy/.env NTFY_DEPLOY_PASSWORD)"
NTFY_DEPLOY_TOPIC="$(env_value apps/ntfy/.env NTFY_DEPLOY_TOPIC)"
if [ -z "${NTFY_ADMIN_PASSWORD:-}" ]; then
  echo "ntfy: NTFY_ADMIN_PASSWORD is not set in secrets/apps/ntfy/.env.sops, so no admin user exists and no alert token can be minted. Set it with: openssl rand -base64 33 | bash scripts/set-app-secret.sh ntfy NTFY_ADMIN_PASSWORD" >&2
fi
if [ -n "${NTFY_ADMIN_PASSWORD:-}" ]; then
  if add_out=$(docker compose exec -T -e "NTFY_PASSWORD=${NTFY_ADMIN_PASSWORD}" ntfy \
        ntfy user add --role=admin admin 2>&1); then
    echo "Created ntfy admin user."
  elif printf '%s' "$add_out" | grep -qi 'already exists'; then
    echo "ntfy admin user already present."
  else
    printf '%s\n' "$add_out" >&2
    exit 1
  fi
fi

# Bootstrap the deploy-trigger user (push-to-deploy: the GitHub deploy-ping
# workflow publishes to NTFY_DEPLOY_TOPIC; the host's deploy-trigger.service
# subscribes). Same idempotency pattern as the admin user above. The ACL grant
# is naturally idempotent.
if [ -n "${NTFY_DEPLOY_PASSWORD:-}" ] && [ -n "${NTFY_DEPLOY_TOPIC:-}" ]; then
  if add_out=$(docker compose exec -T -e "NTFY_PASSWORD=${NTFY_DEPLOY_PASSWORD}" ntfy \
        ntfy user add deploy-trigger 2>&1); then
    echo "Created ntfy deploy-trigger user."
  elif printf '%s' "$add_out" | grep -qi 'already exists'; then
    echo "ntfy deploy-trigger user already present."
  else
    printf '%s\n' "$add_out" >&2
    exit 1
  fi
  docker compose exec -T ntfy ntfy access deploy-trigger "${NTFY_DEPLOY_TOPIC}" read-write
  echo "deploy-trigger user has read-write on topic '${NTFY_DEPLOY_TOPIC}'."
fi

cat <<'EOF'
ntfy is up. To finish wiring on-box alerts:
  1. Create a publish token:   docker compose exec ntfy ntfy token add admin
  2. Put it in the notify role config on the host:
       /etc/vps-scaffold/notify.env  ->  NTFY_TOKEN=<token>
       NTFY_URL=http://127.0.0.1:8080/<your-topic>
     (or set notify_ntfy_url / notify_ntfy_token in the inventory and re-run
      the notify role).
  3. For phone delivery: point DNS for ntfy.<DOMAIN> at this host, then
     `mv apps/ntfy/ntfy.caddy.disabled apps/ntfy/ntfy.caddy` and redeploy; then
     subscribe in the ntfy app with the token.
  4. SINGLE-BOX CAVEAT: ntfy runs on the host it monitors, so it cannot alert
     when the host itself is down. Add an external dead-man's-switch
     (e.g. Healthchecks.io) — see apps/ntfy/README.md.
  5. Push-to-deploy (optional; needs NTFY_DEPLOY_PASSWORD + NTFY_DEPLOY_TOPIC
     in apps/ntfy/.env — the user above is then created automatically):
       a. Mint two tokens: docker compose exec ntfy ntfy token add deploy-trigger
          (run twice: one READ token for the box, one WRITE token for GitHub)
       b. Box side (inventory + site play): deploy_push_trigger: true,
          deploy_push_trigger_url: http://127.0.0.1:8080/<topic>,
          deploy_push_trigger_token: <read token>
       c. GitHub side (deploy-ping workflow): set repo secrets
          NTFY_DEPLOY_URL=https://ntfy.<domain>/<topic> and
          NTFY_DEPLOY_TOKEN=<write token>
EOF
