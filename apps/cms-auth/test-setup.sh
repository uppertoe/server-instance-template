#!/usr/bin/env bash
# Test for apps/cms-auth/setup.sh, run by hand on a machine with sops and age:
#
#   bash apps/cms-auth/test-setup.sh
#
# It copies this repository into a temporary folder with a throwaway age key,
# answers setup.sh's questions twice, and checks that every setting lands in
# the encrypted settings, that the two generated secrets survive a second run,
# that a REPO_ROLES entry for an unlisted repository is refused, and that no
# plaintext .env or private key is left anywhere in the copy.
set -euo pipefail

src="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

for tool in sops age-keygen; do command -v "$tool" >/dev/null || fail "$tool is needed"; done

repo="$work/server"
mkdir -p "$repo"
(cd "$src" && tar --exclude=./.git --exclude=./secrets -cf - .) | (cd "$repo" && tar -xf -)
git -C "$repo" init -q
age-keygen -o "$work/key.txt" 2>/dev/null
pub="$(age-keygen -y "$work/key.txt")"
export SOPS_AGE_KEY_FILE="$work/key.txt"
cat > "$repo/.sops.yaml" <<EOF
creation_rules:
  - path_regex: ^secrets/
    age: $pub
EOF
printf 'DOMAIN=example.test\n' > "$work/root.env"
mkdir -p "$repo/secrets"
(cd "$repo" && sops --encrypt --input-type dotenv --output-type dotenv \
  --filename-override secrets/.env.sops "$work/root.env" > secrets/.env.sops)
rm "$work/root.env"

pem="$work/app.private-key.pem"
printf -- '-----BEGIN RSA PRIVATE KEY-----\nTESTKEYBODY\n-----END RSA PRIVATE KEY-----\n' > "$pem"
key_b64="$(base64 <"$pem" | tr -d '\n')"

decrypt() { (cd "$repo" && sops --decrypt --input-type dotenv --output-type dotenv "$1"); }
value() { decrypt "$1" | grep -E "^$2=" | cut -d= -f2-; }

echo "--- first run"
# owner, repos, app id, installation id, pem, committer name, committer
# email, origins, REPO_ROLES
printf '%s\n' example-org 'example-org/handbook-hugo,example-org/home-hugo' 12345 67890 "$pem" \
  'Example Bot' 'bot@example.test' 'https://handbook.example.test,https://example.test' \
  'example-org/handbook-hugo=handbook,example-org/home-hugo=home' \
  | (cd "$repo" && bash apps/cms-auth/setup.sh) > "$work/out1.txt" 2>&1 || { cat "$work/out1.txt"; fail "first run failed"; }

[ "$(value secrets/apps/cms-auth/.env.sops ALLOWED_REPOS)" = 'example-org/handbook-hugo,example-org/home-hugo' ] || fail ALLOWED_REPOS
[ "$(value secrets/apps/cms-auth/.env.sops REPO_ROLES)" = 'example-org/handbook-hugo=handbook,example-org/home-hugo=home' ] || fail REPO_ROLES
[ "$(value secrets/apps/cms-auth/.env.sops ALLOWED_ORIGINS)" = 'https://handbook.example.test,https://example.test' ] || fail ALLOWED_ORIGINS
[ "$(value secrets/apps/cms-auth/.env.sops GITHUB_APP_ID)" = 12345 ] || fail GITHUB_APP_ID
[ "$(value secrets/apps/cms-auth/.env.sops GITHUB_APP_INSTALLATION_ID)" = 67890 ] || fail GITHUB_APP_INSTALLATION_ID
[ "$(value secrets/apps/cms-auth/.env.sops GITHUB_APP_PRIVATE_KEY_B64)" = "$key_b64" ] || fail GITHUB_APP_PRIVATE_KEY_B64
[ "$(value secrets/apps/cms-auth/.env.sops COMMITTER_NAME)" = 'Example Bot' ] || fail COMMITTER_NAME
[ "$(value secrets/apps/cms-auth/.env.sops COMMITTER_EMAIL)" = 'bot@example.test' ] || fail COMMITTER_EMAIL
session="$(value secrets/apps/cms-auth/.env.sops SESSION_SECRET)"
gateway="$(value secrets/.env.sops CMS_AUTH_GATEWAY_SECRET)"
[ "${#session}" = 64 ] || fail "SESSION_SECRET was not generated"
[ "${#gateway}" = 64 ] || fail "CMS_AUTH_GATEWAY_SECRET was not generated"
[ "$(value secrets/.env.sops DOMAIN)" = example.test ] || fail "the root settings lost DOMAIN"

echo "--- second run keeps every value when each answer is left empty"
printf '%s\n' example-org '' '' '' '' '' '' '' '' \
  | (cd "$repo" && bash apps/cms-auth/setup.sh) > "$work/out2.txt" 2>&1 || { cat "$work/out2.txt"; fail "second run failed"; }
[ "$(value secrets/apps/cms-auth/.env.sops SESSION_SECRET)" = "$session" ] || fail "SESSION_SECRET changed"
[ "$(value secrets/.env.sops CMS_AUTH_GATEWAY_SECRET)" = "$gateway" ] || fail "CMS_AUTH_GATEWAY_SECRET changed"
[ "$(value secrets/apps/cms-auth/.env.sops GITHUB_APP_PRIVATE_KEY_B64)" = "$key_b64" ] || fail "the stored key changed"
[ "$(value secrets/apps/cms-auth/.env.sops REPO_ROLES)" = 'example-org/handbook-hugo=handbook,example-org/home-hugo=home' ] || fail "REPO_ROLES changed"

echo "--- a REPO_ROLES entry for an unlisted repository is refused"
if printf '%s\n' example-org '' '' '' '' '' '' '' 'example-org/other-hugo=other' \
  | (cd "$repo" && bash apps/cms-auth/setup.sh) > "$work/out3.txt" 2>&1; then
  fail "an unlisted repository in REPO_ROLES was accepted"
fi
grep -q 'not in the repositories above' "$work/out3.txt" || fail "unexpected refusal: $(cat "$work/out3.txt")"

echo "--- no plaintext anywhere"
[ ! -e "$repo/.env" ] || fail "a root .env was written"
[ ! -e "$repo/apps/cms-auth/.env" ] || fail "apps/cms-auth/.env was written"
if grep -rlF --exclude=test-setup.sh -e "$key_b64" -e "$session" -e "$gateway" -e TESTKEYBODY "$repo" "$work"/out*.txt; then
  fail "a secret appears in plaintext in the repository or the script's output"
fi

echo "PASS"
