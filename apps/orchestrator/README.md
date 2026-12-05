# apps/orchestrator: the site builder

The site builder ([hugo-orchestrate](https://github.com/uppertoe/hugo-orchestrate))
builds each Hugo site from its GitHub repository when the server starts and on
every push, and Caddy serves the result. A static site made from
[vps-static-site-template](https://github.com/uppertoe/vps-static-site-template)
runs here. These files are the bundle from hugo-orchestrate's
`deploy/apps/orchestrator/`, and the app ships switched off.

The app is switched on together with its first site, because the builder
refuses to start with no sites. The site's `make snippet` prints each value
named below.

## Switching it on with the first site

1. Paste the site's entry under `sites:` in `sites.yaml`.
2. Rename `orchestrator.caddy.disabled` to `orchestrator.caddy`, then paste
   the site's block at the end of it. The file defines the `error_pages`
   snippet that every site block imports, and the `hooks.<domain>` routes
   that receive the webhooks. Caddy will not start if a site block is pasted
   anywhere without this file in place.
3. If the site's repository is private, store a token that can read it.
   Create a fine-grained GitHub token limited to the site repositories, with
   read-only access to Contents, and note its expiry date. Then, from the
   repository root, run
   `bash scripts/set-app-secret.sh orchestrator SITES_GIT_TOKEN --prompt`
   and paste the token at the prompt. If the repository is public, remove
   the site's `auth:` block instead.
4. Run the webhook command that `make snippet` prints. It generates the
   site's webhook secret, stores it in `secrets/apps/orchestrator/.env.sops`
   and registers the webhook on the site's repository, without showing the
   secret.
5. Add `- apps/orchestrator/docker-compose.yml` to the `include:` list in
   the root `docker-compose.yml`.
6. Re-render the routes and run the Caddy check:

   ```bash
   bash scaffold/docker/render-caddy-routes.sh
   bash scaffold/scripts/server/check-caddy-adapt.sh   # when the scaffold has it; needs Docker
   ```

7. Point DNS for `hooks.<domain>` and the site's address at the server, then
   commit `apps/orchestrator`, `secrets/apps/orchestrator`,
   `docker-compose.yml` and `.generated`, and push. The server deploys the
   push.

Once the gateway is running, give the Hooks app's User role to whoever should
see `https://hooks.<domain>/status`, which shows each site's last build.

## Adding another site

Paste its entry into `sites.yaml` and its block at the end of
`orchestrator.caddy`, store its webhook secret as in step 4, re-render and
commit. A second private repository can share `SITES_GIT_TOKEN` if the token
covers it.

## Notes

- Every site builds at startup, one at a time, so the published sites need
  no backup.
- The settings live only in `secrets/apps/orchestrator/.env.sops`. Never
  write `apps/orchestrator/.env` on the server; the deploy writes it.
- To take a newer bundle, compare these files with hugo-orchestrate's
  `deploy/apps/orchestrator/` and keep the sites you have added.
