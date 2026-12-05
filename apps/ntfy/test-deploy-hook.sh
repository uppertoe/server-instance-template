#!/usr/bin/env bash
# Test for apps/ntfy/deploy.sh, run by hand on a machine with Docker:
#
#   bash apps/ntfy/test-deploy-hook.sh
#
# It runs the hook twice against a throwaway ntfy stack and checks that the
# admin and deploy-trigger users exist with the right passwords and access,
# that the second run changes nothing, that a .env without the push-to-deploy
# keys still deploys, and that no password appears in any docker command's
# arguments. The stack, its volumes and the temporary folder are removed at
# the end.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
project="ntfy-hook-test-$$"
real_docker="$(command -v docker)"

cleanup() {
  (cd "$work" && COMPOSE_PROJECT_NAME="$project" "$real_docker" compose down -v -t 0 >/dev/null 2>&1) || true
  rm -rf "$work"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$work/apps/ntfy" "$work/bin"
cp "$here/docker-compose.yml" "$here/deploy.sh" "$work/apps/ntfy/"
cat > "$work/docker-compose.yml" <<'EOF'
include:
  - apps/ntfy/docker-compose.yml
EOF
# The test publishes no port, so it can run beside a local ntfy.
cat > "$work/test-override.yml" <<'EOF'
services:
  ntfy:
    ports: !reset []
EOF
printf 'DOMAIN=example.test\n' > "$work/.env"

# A docker shim that records every argument list before running the real one.
cat > "$work/bin/docker" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$work/argv.log"
exec "$real_docker" "\$@"
EOF
chmod +x "$work/bin/docker"

# A shell expression in the password proves the hook never evaluates the value.
# shellcheck disable=SC2016
admin_pw='admin pw with spaces $HOME'
deploy_pw='deploy-pw-7f3a9c'
topic='deploy-topic-test'

run_hook() {
  (cd "$work" && PATH="$work/bin:$PATH" COMPOSE_PROJECT_NAME="$project" \
    COMPOSE_FILE=docker-compose.yml:test-override.yml bash apps/ntfy/deploy.sh)
}
in_ntfy() {
  (cd "$work" && COMPOSE_PROJECT_NAME="$project" COMPOSE_FILE=docker-compose.yml:test-override.yml \
    "$real_docker" compose exec -T ntfy "$@")
}
# Prints the HTTP status of an authenticated account request inside the container.
login_status() {
  # shellcheck disable=SC2016
  in_ntfy sh -c 'wget -S -q -O /dev/null --header "Authorization: Basic $(printf "%s:%s" "$1" "$2" | base64 | tr -d "\n")" http://127.0.0.1:8080/v1/account 2>&1 | awk "/^ *HTTP\\//{print \$2}" | tail -n 1' sh "$1" "$2" || true
}

echo "--- a .env without the push-to-deploy keys"
printf 'NTFY_ADMIN_PASSWORD="%s"\n' "$admin_pw" > "$work/apps/ntfy/.env"
out="$(run_hook)"
grep -q 'Created ntfy admin user.' <<<"$out" || fail "admin user not created: $out"
grep -q 'deploy-trigger' <<<"$(in_ntfy ntfy user list 2>&1)" && fail "deploy-trigger created without its keys"

echo "--- the full .env, first run"
cat > "$work/apps/ntfy/.env" <<EOF
export NTFY_ADMIN_PASSWORD="$admin_pw"
NTFY_DEPLOY_PASSWORD=$deploy_pw
NTFY_DEPLOY_TOPIC='$topic'
EOF
out="$(run_hook)"
grep -q 'ntfy admin user already present.' <<<"$out" || fail "admin not reported as present: $out"
grep -q 'Created ntfy deploy-trigger user.' <<<"$out" || fail "deploy-trigger not created: $out"

echo "--- second run is a no-op"
out="$(run_hook)"
grep -q 'ntfy admin user already present.' <<<"$out" || fail "second run: $out"
grep -q 'ntfy deploy-trigger user already present.' <<<"$out" || fail "second run: $out"

echo "--- users, roles and access"
users="$(in_ntfy ntfy user list 2>&1)"
grep -q 'user admin (role: admin' <<<"$users" || fail "admin role: $users"
grep -q 'user deploy-trigger (role: user' <<<"$users" || fail "deploy-trigger role: $users"
grep -q "read-write access to topic $topic" <<<"$users" || fail "deploy-trigger access: $users"

echo "--- passwords"
[ "$(login_status admin "$admin_pw")" = 200 ] || fail "admin password refused"
[ "$(login_status deploy-trigger "$deploy_pw")" = 200 ] || fail "deploy-trigger password refused"
[ "$(login_status admin wrong-password)" = 401 ] || fail "a wrong password was accepted"

echo "--- no password in any docker command line"
if grep -qF -e "$admin_pw" -e "$deploy_pw" "$work/argv.log"; then
  fail "a password appeared in docker's arguments"
fi
grep -q -- '-e NTFY_PASSWORD ntfy' "$work/argv.log" || fail "the hook did not pass NTFY_PASSWORD by name"

echo "PASS"
