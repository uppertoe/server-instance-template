#!/usr/bin/env bash
# One-time setup for the cms-auth CMS commit broker. Run it on the laptop that
# holds the owner's age key, from the server repository:
#
#   bash apps/cms-auth/setup.sh
#
# It asks for what only a person can provide, then writes every setting
# straight into the encrypted settings with scripts/set-app-secret.sh:
#   - the broker's settings go to secrets/apps/cms-auth/.env.sops;
#   - the gateway secret that Caddy injects and the broker checks goes to the
#     root settings, secrets/.env.sops.
# No plaintext .env is written, here or on the server. Values already in the
# encrypted settings are offered as defaults; the two generated secrets are
# kept if they are already set.
#
# Creating and installing the GitHub App needs GitHub's own pages, so the
# script prints one pre-filled address and asks for three values from it.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
app=apps/cms-auth
app_secrets=secrets/apps/cms-auth/.env.sops
root_secrets=secrets/.env.sops

die() { echo "setup: $*" >&2; exit 1; }
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
ask() {
  local prompt="$1" default="${2:-}" answer
  if [ -n "$default" ]; then
    read -rp "$prompt [$default]: " answer
    printf '%s' "${answer:-$default}"
  else
    read -rp "$prompt: " answer
    printf '%s' "$answer"
  fi
}

[ -f .sops.yaml ] || die "this server keeps no SOPS settings (.sops.yaml is missing); see secrets/README.md"
command -v sops >/dev/null || die "sops is not installed"
command -v openssl >/dev/null || die "openssl is not installed"

# current FILE KEY prints KEY's value from an encrypted settings file, or
# nothing. The decrypted text goes only into this pipe, never to the screen.
current() {
  [ -f "$1" ] || return 0
  { sops --decrypt --input-type dotenv --output-type dotenv "$1" 2>/dev/null || true; } \
    | { grep -E "^$2=" || true; } | tail -n 1 | cut -d= -f2-
}
# put [--root] KEY VALUE writes one setting through set-app-secret.sh. The
# value travels on stdin, never in a command's arguments.
put() {
  if [ "$1" = --root ]; then
    printf '%s' "$3" | bash scripts/set-app-secret.sh --root "$2" >/dev/null
    echo "  saved $2"
  else
    printf '%s' "$2" | bash scripts/set-app-secret.sh cms-auth "$1" >/dev/null
    echo "  saved $1"
  fi
}

domain="$(current "$root_secrets" DOMAIN)"
[ -n "$domain" ] || domain="$(ask 'DOMAIN (e.g. example.org)')"
[ -n "$domain" ] || die "DOMAIN is needed"

say "1/5  GitHub App (the shared bot)"
owner="$(ask 'GitHub owner that will own the App (organisation or user)')"
repos="$(ask 'CMS repositories, comma-separated owner/name' "$(current "$app_secrets" ALLOWED_REPOS)")"
[ -n "$repos" ] || die "at least one repository is needed"
# Pre-fill the App form: Contents read and write only, no webhook.
if gh api "/orgs/${owner}" >/dev/null 2>&1; then
  new_app_url="https://github.com/organizations/${owner}/settings/apps/new"
else
  new_app_url="https://github.com/settings/apps/new"
fi
new_app_url="${new_app_url}?name=cms-auth-${domain%%.*}&url=https://cms-auth.${domain}&public=false&webhook_active=false&contents=write&request_oauth_on_install=false"
cat <<EOF

  If the App does not exist yet, open this address, review the form and
  choose "Create GitHub App":
    ${new_app_url}

  Then choose "Generate a private key" (it downloads a .pem file) and
  "Install App" on the repositories above. The installation's address ends
  in /installations/<INSTALLATION_ID>.
EOF
app_id="$(ask 'App ID (from the App settings page)' "$(current "$app_secrets" GITHUB_APP_ID)")"
install_id="$(ask 'Installation ID (from the installation address)' "$(current "$app_secrets" GITHUB_APP_INSTALLATION_ID)")"
key_pem="$(ask 'Path to the downloaded private key (.pem), or leave empty to keep the stored key')"

say "2/5  Committer identity (the author is the signed-in editor)"
committer_name="$(ask 'Committer name' "$(current "$app_secrets" COMMITTER_NAME)")"
[ -n "$committer_name" ] || committer_name="CMS Bot"
committer_email="$(ask 'Committer email (the App bot noreply address is best)' "$(current "$app_secrets" COMMITTER_EMAIL)")"

say "3/5  Sites"
existing_origins="$(current "$app_secrets" ALLOWED_ORIGINS)"
origins="$(ask 'ALLOWED_ORIGINS (each site admin origin, comma-separated)' "${existing_origins:-https://handbook.${domain}}")"
cat <<'EOF'

  Each repository needs an editing role: owner/name=role, comma-separated,
  for example your-org/handbook-hugo=handbook. Declare each role in the
  scaffold-roles marker in cms-auth.caddy, and give editors that role on the
  gateway's CMS app page.
EOF
repo_roles="$(ask 'REPO_ROLES' "$(current "$app_secrets" REPO_ROLES)")"
[ -n "$repo_roles" ] || die "REPO_ROLES is needed: the broker refuses to start without it"
IFS=',' read -ra role_entries <<<"$repo_roles"
for entry in "${role_entries[@]}"; do
  repo="${entry%%=*}"
  case ",${repos// /}," in
    *",${repo// /},"*) ;;
    *) die "REPO_ROLES names ${repo}, which is not in the repositories above" ;;
  esac
done

say "4/5  Saving the settings (encrypted)"
put ALLOWED_ORIGINS "$origins"
put ALLOWED_REPOS "$repos"
put REPO_ROLES "$repo_roles"
put GITHUB_APP_ID "$app_id"
put GITHUB_APP_INSTALLATION_ID "$install_id"
if [ -n "$key_pem" ]; then
  [ -f "$key_pem" ] || die "no such file: $key_pem"
  put GITHUB_APP_PRIVATE_KEY_B64 "$(base64 <"$key_pem" | tr -d '\n')"
  echo "  The downloaded .pem is no longer needed; delete it."
elif [ -z "$(current "$app_secrets" GITHUB_APP_PRIVATE_KEY_B64)" ]; then
  die "no private key is stored yet; run again with the .pem path"
fi
put COMMITTER_NAME "$committer_name"
put COMMITTER_EMAIL "$committer_email"
if [ -z "$(current "$app_secrets" SESSION_SECRET)" ]; then
  put SESSION_SECRET "$(openssl rand -hex 32)"
else
  echo "  kept the existing SESSION_SECRET"
fi
gateway_secret="$(current "$root_secrets" CMS_AUTH_GATEWAY_SECRET)"
if [ "${#gateway_secret}" -lt 32 ]; then
  put --root CMS_AUTH_GATEWAY_SECRET "$(openssl rand -hex 32)"
else
  echo "  kept the existing CMS_AUTH_GATEWAY_SECRET"
fi
unset gateway_secret

say "5/5  Re-rendering the Caddy bundle"
bash scaffold/docker/render-caddy-routes.sh >/dev/null
echo "  .generated/caddy updated"

cat <<EOF

The settings are saved. Two things remain for you:
  * Commit $app, $app_secrets, $root_secrets and .generated, signed, and
    push. The next deploy renders the settings on the server.
  * Give each editor their site's editing role on the gateway's CMS app page.
    Only people with a role can sign in to the CMS.
EOF
