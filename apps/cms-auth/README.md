# apps/cms-auth — gateway-gated commit broker for Decap CMS

Backs the in-browser [Decap CMS](https://decapcms.org/) on the estate's Hugo
sites **without giving editors GitHub accounts**. Editors sign in through the
estate gateway (`apps/auth`); the broker commits through ONE shared **GitHub
App**, stamping each commit's author with the signed-in editor. The App private
key is turned into short-lived installation tokens **server-side** and never
reaches the browser.

Two jobs, both on the `cms-auth.<DOMAIN>` host:

- **`/auth`** — the CMS opens it in a popup. It sits behind the gateway
  (only people who hold a site's editing role on the gateway's CMS app); the broker reads the
  editor from the gateway's `Remote-Email` / `Remote-Roles`, trusted only
  alongside the `X-Gateway-Secret` that Caddy injects, and hands the CMS a
  signed, short-lived **session token** (not a GitHub credential) via `postMessage`.
- **`/api/*`** — the commit proxy the CMS points `api_root` at. It is public,
  because the CMS calls it cross-origin without the gateway cookie, and it is
  authenticated by the session token. It injects the shared App installation
  token, rewrites each commit's **author** to the editor (committer = the bot),
  and forwards to GitHub.

**One broker serves every site** — each Hugo site points its Decap config here
and is added to `ALLOWED_ORIGINS` / `ALLOWED_REPOS`. Source/image:
`ghcr.io/uppertoe/cms-auth` (run here with `AUTH_MODE=gateway`).

The commit author's name is built from the editor's email address
("jane.citizen@…" becomes "Jane Citizen"), because the gateway knows
addresses, not display names.

## Enable

Run the setup on the laptop that holds the owner's age key, from the server
repository:

```bash
bash apps/cms-auth/setup.sh
```

The setup prints a pre-filled GitHub App creation address (Contents read and
write, no webhook) and asks for the App ID, the installation ID and the
downloaded private key. It also asks for the sites' origins, repositories and
editing roles. It writes every setting straight into the encrypted settings
with `scripts/set-app-secret.sh`: the broker's settings go to
`secrets/apps/cms-auth/.env.sops`, and `CMS_AUTH_GATEWAY_SECRET` goes to the
root `secrets/.env.sops`. It generates `SESSION_SECRET` and the gateway secret
once and keeps them on later runs, and re-renders the Caddy bundle. No
plaintext `.env` is written.

Two steps remain for you: commit and push the changes, and give each editor
their site's editing role on the gateway's CMS app page.

To do it by hand instead, create the GitHub App (Contents read and write,
installed on the CMS repositories), then set each value with
`bash scripts/set-app-secret.sh cms-auth <KEY> --prompt`: `ALLOWED_ORIGINS`,
`ALLOWED_REPOS`, `REPO_ROLES`, `GITHUB_APP_ID`, `GITHUB_APP_INSTALLATION_ID`,
`GITHUB_APP_PRIVATE_KEY_B64` (the PEM as one line of base64), `COMMITTER_NAME`,
`COMMITTER_EMAIL` and `SESSION_SECRET` (`openssl rand -hex 32`). Set
`CMS_AUTH_GATEWAY_SECRET` (`openssl rand -hex 32`) with `--root`, then run
`bash scaffold/docker/render-caddy-routes.sh`.

`bash apps/cms-auth/test-setup.sh` checks the setup against a throwaway key.

## Point a Hugo site at it

In each site's `static/admin/config.yml` (served at `<site>/admin/`):

```yaml
backend:
  name: github
  repo: your-org/<hugo-site-repo>
  branch: main
  base_url: https://cms-auth.<DOMAIN>       # sign-in popup (/auth, gateway-gated)
  api_root: https://cms-auth.<DOMAIN>/api    # commit proxy (author-stamped, bot-committed)
```

Then add that site's `admin/` origin to `ALLOWED_ORIGINS`, its repo to
`ALLOWED_REPOS`, and an `owner/name=role` entry for it to `REPO_ROLES`. Declare
the new role in the `scaffold-roles` marker in `cms-auth.caddy`, install the
GitHub App on the repo, and give the site's editors that role on the gateway's
CMS app page. The `/admin/` page can sit behind the site's normal reading
gate, because the broker enforces editing authority: an editor commits only to
the repositories their CMS roles map to.
