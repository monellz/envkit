# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository Overview

Personal infrastructure repo. Contains:
- **`nix/`** — NixOS flake for `hub` (the Raspberry Pi 4). The pi still runs Debian; `nix/MIGRATION.md` is the migration checklist.
- **`services/`** — Docker Compose stack for the self-hosted services on the pi (current deployment, until the NixOS migration)
- **`bootstrap/pi4b/`** — Network setup for the pi under Debian
- **`bootstrap/macos/`** — sing-box client install for macOS
- **`scripts/`** — Shared shell utilities sourced by the bootstrap scripts

Dotfiles (shell, editor, git, ssh host list, ...) are not here. They live in the private `monellz/dotfiles` chezmoi repo, which every machine installs.

## Secrets and Encryption

Several files are encrypted with `git-crypt`:
- `services/apps/auth-thu/auth-thu.json`
- `services/apps/sing-box/secrets/**` (subscription URL, clash API secret, inbound credentials)
- `services/secret-vars.env`

To unlock: join the tailnet, fetch the key from the self-hosted Bitwarden vault, then run `git-crypt unlock git-crypt.key`.

```bash
# Fetch git-crypt key from the self-hosted vaultwarden (tailnet only: https://hub.angora-wall.ts.net/vault)
bash scripts/sync_gitcrypt.sh
git-crypt unlock git-crypt.key
```

## Shared Script Utilities (`scripts/`)

All bootstrap scripts source these at the top:

```bash
. ${SCRIPTS_DIR}/color.sh   # color constants
. ${SCRIPTS_DIR}/log.sh     # info/warn/error/ok helpers
. ${SCRIPTS_DIR}/func.sh    # copy, link, backup functions
```

Key functions in `func.sh`:
- `copy src dst` — Copies a file, auto-backs-up existing destination, skips if identical
- `link src dst` — Creates a symlink, auto-backs-up if destination exists
- `backup file` — Renames file with a timestamp suffix
- Prefix `USE_SUDO=1` before any of the above to run with `sudo`

## Services (Docker Compose)

All services are in `services/`. Run from that directory:

```bash
cd services

# Start / recreate a specific service — always use --no-deps.
# A plain `docker compose up -d` (or anything that pulls in auth-thu's dependencies)
# runs auth-thu-deauth first, which logs the pi off the campus network.
docker compose up -d --no-deps gitea

# Rebuild after Dockerfile changes
docker compose build corplink && docker compose up -d --no-deps corplink

# View logs
docker compose logs -f auth-thu
```

Services: `auth-thu` (Tsinghua network auth), `sing-box` (proxy), `corplink` (Feilian corp VPN, socks on 127.0.0.1:1088), `vaultwarden`, `gitea`, `webdav` (rclone).

Web services are tailnet-only via `tailscale serve` — no public HTTP ports. `services/tailscale_serve.sh` (run with sudo) is the source of truth:
`https://hub.angora-wall.ts.net/` agents-hub, `/sing-box/` client configs, `/gitea/`, `/vault/`, `/dav/` (WebDAV), and gitea ssh on tcp 10022 (`git@gitea:user/repo.git` via the ssh alias). Backends listen on 127.0.0.1 only. fail2ban only guards sshd.

### sing-box

Official image `ghcr.io/sagernet/sing-box:v1.14.4`. Config is generated, never hand-edited:

```bash
cd services/apps/sing-box
./update.sh [--fetch]      # regenerate all configs (--fetch pulls SUB_URL into secrets/subscription.b64 first),
                           # then apply.sh if gateway.json changed. Run manually; there is no timer.
python3 -m generator --target gateway   # generate only; writes out/, runs sing-box check
./apply.sh --detach        # switch out/gateway.json -> live/ via systemd; self-checks, auto-rolls back to live/good/
```

- Claude Code on the pi goes through `127.0.0.1:9870` — **never restart sing-box any other way than `apply.sh`**, and never run `docker compose up --force-recreate sing-box` without `--no-deps` (it would recreate auth-thu, whose deauth step logs the pi off the campus network).
- Inbounds: `local-in` 127.0.0.1:9870 (no auth), `ssh-forward-in` 127.0.0.1:9871 (no auth, public internet plus corp (Feilian) domains — temporarily allowed, see `ssh_forward_rules`; no local ports, LAN or tailnet — `RemoteForward 9870 127.0.0.1:9871` in the ssh host list, which lives in the private `monellz/dotfiles` chezmoi repo as `~/.ssh/config.d/hosts`). Every machine uses `http://127.0.0.1:9870`: locally it is `local-in`, on servers it is the forward. `apply.sh` / `sync_sing_box.sh` read the port from the config's `local-in`, so never hard-code it there.
- `out/public/` (client-macos/client-linux/mobile.json) is served tailnet-only by `tailscale serve` at `https://hub.angora-wall.ts.net/sing-box/` — generating is publishing. Clients pull with `scripts/sync_sing_box.sh`.
- The pi is `hub` in the tailnet (100.66.22.71); `tailnet-gateway-in` on 100.66.22.71:9870 lets other tailnet devices reach the corp network.
- `out/` and `live/` are gitignored (they contain node passwords). `live/apply.log` has the switch history.
- When bumping the image, change both `compose.yml` and `IMAGE` in `generator/main.py`.

The `DISK_ROOT` env var controls where persistent data is stored (defaults to `~/disk`).
