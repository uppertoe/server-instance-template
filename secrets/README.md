# Secrets

Every secret this server needs is kept here, encrypted with
[SOPS](https://github.com/getsops/sops) and [age](https://age-encryption.org),
and committed. At each deploy the root-run wrapper decrypts the files with the
server's key and writes the plaintext files Compose already reads:

| Encrypted file | Rendered on the server as |
|---|---|
| `secrets/.env.sops` | `.env` (the root file: `DOMAIN` and the gateway secrets) |
| `secrets/apps/<app>/.env.sops` | `apps/<app>/.env` |
| `secrets/backup/config.env.sops` | `/etc/restic/config.env` |
| `secrets/backup/services/<name>.env.sops` | `/etc/restic/services/<name>.env` |
| `secrets/recovery.sops` | never rendered; holds the inventory for a rebuild |

The design, the deploy flow and the rebuild drill are in
`scaffold/docs/13-secrets.md`. CI fails if a file under this directory is not
fully encrypted or if a plaintext env file is ever tracked.

## Putting the keys in

Two public keys go into `.sops.yaml` before any secret is written: the
owner's and the recovery key's. Only the public halves are recorded there. No
private key is committed, placed in CI or copied to a Renovate runner.

1. The owner key is created on the laptop with
   `age-keygen -o ~/.config/sops/age/keys.txt`. Put
   `export SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt` in the shell profile
   and copy the public key the command prints.
2. The recovery key is created outside the repo, so that no copy is left in
   it: `age-keygen -o "$(mktemp -d)/recovery-key.txt"`. Store the whole file
   in the password manager, note its public key, then delete the file. The
   owner and recovery keys are the same for every server you run.

Replace the placeholders in `.sops.yaml` with those public keys and commit.
The third key is the server's own. Bootstrap creates it on the server, and
`scripts/provision.sh` puts its public half on the secrets rule, re-encrypts
every file to it and commits; it then stops until that commit is on `main`.
The public half is also kept on the server in `/etc/vps-scaffold/age/key.pub`.

## Writing a secret

Work on the laptop, in the server repo. Set one value at a time with the
helper, which reads it from stdin or an unseen prompt and never prints it:

```bash
printf '%s' example.org | bash scripts/set-app-secret.sh --root DOMAIN
bash scripts/set-app-secret.sh --prompt auth SMTP_PASSWORD
```

The sign-in gateway's two keys are generated rather than typed:
`bash scripts/setup.sh gateway-keys` writes `SESSION_SECRET` and
`DATA_ENCRYPTION_KEY`, each from its own `openssl rand -hex 32`, and leaves a
key that is already set unchanged.

`--root` writes the root `.env`; an app name writes that app's file and must
have an `apps/<app>/` folder; `--backup <service>` and `--backup-config`
write the restic settings. The first deploy needs at least `DOMAIN`. To edit
several values at once, SOPS opens your editor on the decrypted text and
re-encrypts it on save:

```bash
sops --input-type dotenv --output-type dotenv secrets/apps/<app>/.env.sops
```

Commit the file signed and push. The next deploy renders it, and a file that
fails to decrypt stops the deploy before any container is touched. Never edit
a `.env` file on the server, because the next deploy overwrites it.

The inventory goes into `secrets/recovery.sops` as one base64 value, so a
rebuild needs only this repository and the recovery key.
`bash scripts/setup.sh seal-inventory` stores the current `ansible/hosts`
there, and `provision.sh` does it at the end of each run.

## Retiring a key

Retiring a key, or suspecting one has been exposed, means rotating every
secret it could decrypt, not only re-encrypting the files. Git history keeps
the old ciphertext, and the old key still opens it.
