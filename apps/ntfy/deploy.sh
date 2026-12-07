#!/usr/bin/env bash
# Release hook for the self-hosted ntfy push server. Run from the repo root by
# the ~/deploy helper. Idempotent.
set -euo pipefail

# Start ntfy through compose so the digest-pinned ntfy-init service owns the
# volume-permission fix. Do not use ad-hoc helper images here; CI only enforces
# image pinning and runtime controls for declared compose services.
docker compose up -d --wait ntfy

# Read the three named keys as data; never `source` the file. This hook runs
# as root under vps-deploy, so sourcing a file would run whatever it holds as
# root (2026-10-31 review). The reader takes the last assignment of the key,
# allows an optional `export ` and one pair of surrounding quotes, and leaves
# the value otherwise untouched.
env_value() {
  local file="$1" key="$2" line value
  [ -f "$file" ] || return 0
  line="$(grep -E "^[[:space:]]*(export[[:space:]]+)?${key}[[:space:]]*=" "$file" | tail -n 1)" || return 0
  value="${line#*=}"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  case "$value" in
    \"*\") value="${value#\"}"; value="${value%\"}" ;;
    \'*\') value="${value#\'}"; value="${value%\'}" ;;
  esac
  printf '%s' "$value"
}
NTFY_ADMIN_PASSWORD="$(env_value apps/ntfy/.env NTFY_ADMIN_PASSWORD)"
NTFY_DEPLOY_PASSWORD="$(env_value apps/ntfy/.env NTFY_DEPLOY_PASSWORD)"
NTFY_DEPLOY_TOPIC="$(env_value apps/ntfy/.env NTFY_DEPLOY_TOPIC)"

# Add an ntfy user, tolerating "already exists". The password reaches the
# container by name only: it is exported to this one `docker compose exec`
# and passed as `-e NTFY_PASSWORD`, so it never appears in a command's
# arguments, which any local user can read from the process list and the
# audit log records.
ntfy_user_add() {
  local password="$1" label="$2" add_out
  shift 2
  if add_out=$(NTFY_PASSWORD="$password" docker compose exec -T -e NTFY_PASSWORD ntfy \
        ntfy user add "$@" 2>&1); then
    echo "Created ntfy ${label} user."
  elif printf '%s' "$add_out" | grep -qi 'already exists'; then
    echo "ntfy ${label} user already present."
  else
    printf '%s\n' "$add_out" >&2
    exit 1
  fi
}

# Bootstrap the admin user (password from apps/ntfy/.env) if it is missing.
# Idempotent by attempting the add and tolerating the "already exists" outcome,
# rather than pre-checking `ntfy user list`: just after the force-recreate above
# the container can answer an empty list before its auth DB is ready, which would
# make the pre-check spuriously add and then abort the whole deploy (set -e).
if [ -n "${NTFY_ADMIN_PASSWORD:-}" ]; then
  ntfy_user_add "$NTFY_ADMIN_PASSWORD" admin --role=admin admin
fi

# Bootstrap the deploy-trigger user (push-to-deploy: the GitHub deploy-ping
# workflow publishes to NTFY_DEPLOY_TOPIC; the host's deploy-trigger.service
# subscribes). Same idempotency pattern as the admin user above. The ACL grant
# is naturally idempotent.
if [ -n "${NTFY_DEPLOY_PASSWORD:-}" ] && [ -n "${NTFY_DEPLOY_TOPIC:-}" ]; then
  ntfy_user_add "$NTFY_DEPLOY_PASSWORD" deploy-trigger deploy-trigger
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
