# CLAUDE.md

Guidance for working in a **server repo** (one git repo per VPS), created from
`server-instance-template`. Each repo provisions and runs one small Ubuntu VPS:
a hardened host running Docker and a Caddy reverse proxy in front of a few
web-app containers. The reference manual is `scaffold/docs/01`–`16`; point
the user there rather than re-explaining it.

This repository is a Theatre, one server of Backbar, a platform that lets small
organisations run small, secure and inexpensive apps built largely with AI
help. The server runs its own Gas apps and Block sites, which belong to it and
not to the platform. [How it fits together](https://github.com/uppertoe/vps-base-template/blob/main/design-docs/how-it-fits-together.md) shows where each piece
belongs.

The [Backbar charter](https://github.com/uppertoe/vps-base-template/blob/main/docs/charter.md) sets out the principles that every change keeps, and says which changes an agent decides alone, which need an independent review and which need the approval of this server's owner.

## Setting up a new server

Run `bash scripts/setup.sh` and work through what it reports, in order. It
marks the steps that need a person (an account, a purchase, a passphrase, a
decision such as the data class and hosting region); stop at those and ask.
When it passes, run `scripts/provision.sh --dry-run <host>`, then
`scripts/provision.sh <host>`, which stops twice for a person: to push the
secrets re-encrypted to the server's key, and to register the server's deploy
key. See `scaffold/docs/03-provisioning-a-server.md`.

## The model

- **`scaffold/` is a git submodule** of `vps-base-template`. Never edit files
  under it here; change them in that repo and bump the pointer. `scripts/*`
  are shims for the scaffold's copies and the CI workflows call its reusable
  workflows; `bash scripts/check-server-files.sh --fix` keeps them in step
  (`scaffold/docs/14-server-tooling.md`).
- **Secrets are SOPS-encrypted in git** under `secrets/`
  (`scaffold/docs/13-secrets.md`, `secrets/README.md`). Set one value with
  `printf '%s' "$VALUE" | bash scripts/set-app-secret.sh <app> <KEY>` (or
  `--prompt`; `--root` for the root `.env` with `DOMAIN`; `--backup <service>`
  and `--backup-config` for restic). It never prints the value. Never write a
  plaintext `.env` anywhere, never edit one on the server, and never put a
  secret on a command line run there: the audit log records arguments.
- **Deploys:** push a signed commit to `main`. The server verifies it,
  renders `secrets/` into the `.env` files Compose reads, runs each executable
  `apps/*/deploy.sh` hook and brings up the services that changed. Once
  restricted mode and the release tree are on, `/opt/deploy` is a link to a
  root-owned release, the deploy account can run only the wrapper, and
  one-off commands go through the admin alias with `sudo docker exec`; never
  run `docker compose` from `/opt/deploy`
  (`scaffold/docs/05-access-model.md`, `15-release-tree.md`,
  `16-working-on-a-server.md`).
- **`apps/<name>/`** holds one app: `docker-compose.yml`, `.env.example`,
  `<name>.caddy`, optionally `deploy.sh`. The web-facing service is named
  after the folder. Add one `include:` line to `docker-compose.yml`.
- **`.generated/caddy/`** is generated but committed. Re-render after any
  app change with `bash scaffold/docker/render-caddy-routes.sh` and commit
  it; CI fails on drift. Never edit it by hand, and keep `{` and `}` out of
  `.caddy` comments.
- **`compliance/`** holds the server's evidence pack, copied from
  `scaffold/docs/templates/`. Answer the scope determination first. A server
  that holds identifiable health information needs Australian hosting, a disk
  encrypted at rest and two-factor sign-in for administrators.

## Rules that are easy to get wrong

- Every app container carries the CIS Docker §5 block (non-root `user:`,
  `cap_drop: [ALL]`, `no-new-privileges`, `read_only` with `tmpfs`,
  `mem_limit`, `pids_limit`, `healthcheck`); copy it from
  `apps/auth/docker-compose.yml`. Every image is pinned by digest.
- Guard a site by app role: `import role "<app>" "<role>" <upstream>`; a
  public site carries a `# scaffold-lint: public -- <reason>` marker and
  `import strip_public`. The renderer refuses anything else
  (`scaffold/docs/07-auth.md`).
- Caddy is the only service that publishes ports. Never hand-wire proxy
  networks; the renderer generates one per app.
- Before a host play, read every `scaffold/UPGRADING.md` entry newer than the
  old pointer, and never start one while another is running.
- Commit and push only when asked; every commit is signed.
