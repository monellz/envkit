# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository Overview

Personal infrastructure repo. Contains:
- **`nix/`** — NixOS flake for `hub` (the Raspberry Pi 4). This is the live deployment since 2026-12-05.
- **`services/`** — The old Docker Compose stack. Nothing runs from it any more; it stays until the Debian fallback on the SD card is retired. Do not start it on hub.
- **`bootstrap/pi4b/`** — Network setup for the pi under Debian (fallback system only)
- **`bootstrap/macos/`** — sing-box client install for macOS
- **`scripts/`** — Shared shell utilities sourced by the bootstrap scripts

Dotfiles (shell, editor, git, ssh host list, ...) are not here. They live in the private `monellz/dotfiles` chezmoi repo, which every machine installs.

## hub (NixOS)

`ssh pi` (public, port 3333), `ssh pi-local` (`hub.local` on the LAN or the direct cable), or the tailnet name `hub` (100.66.22.71).

Services, all declared under `nix/hosts/hub/`: `auth-thu` (campus network auth), `sing-box` (gateway proxy), `podman-corplink` (Feilian corp VPN, socks on 127.0.0.1:1088), `gitea`, `vaultwarden`, `webdav`, `tailscaled` + `tailscale-serve`. agents-hub is not part of the flake yet.

Web services are tailnet-only at `https://hub.angora-wall.ts.net/`: `/gitea/`, `/vault/`, `/dav/`, `/sing-box/` (client configs), and gitea ssh on tcp 10022. The routes are declared in `nix/hosts/hub/tailscale.nix`.

Deploy, on hub:

```bash
cd ~/dev/envkit/nix
sudo nixos-rebuild switch --flake .#hub   # live switch; also writes the new system to the trial boot slot
sudo hub-boot promote                     # make it the default boot, after checking services
```

- `hub-boot promote` refuses when the kernel, initrd, device tree or kernel parameters differ from the confirmed slot. Those updates need a trial boot, which can only be started from the Debian on the SD card. Read `nix/MIGRATION.md` ("以后的部署") before changing `boot.*`, the kernel, or `flake.lock`.
- hub is the campus-network login and the proxy for other machines. A config that breaks `auth-thu`, `sing-box` or the network takes it off the internet. Run `nix flake check` first, and check `curl -x http://127.0.0.1:9870 https://claude.ai/cdn-cgi/trace` after a switch.
- NICs are `wan0` (campus uplink) and `lan0` (direct cable, 192.168.0.50). Do not rename them to `ethN`; see the comment in `nix/hosts/hub/network.nix`.
- Secrets are in `nix/secrets/hub.yaml` (sops, decrypted at boot with the ssh host key). Edit with `sops` on hub. Proxy nodes: `nix run .#sing-box-update-nodes`.
- sing-box inbounds: `local-in` 127.0.0.1:9870, `ssh-forward-in` 127.0.0.1:9871 (for `ssh -R 9870:127.0.0.1:9871` to servers), `tailnet-gateway-in` 100.66.22.71:9870 (authenticated). Every machine uses `http://127.0.0.1:9870` as its proxy.
- Data for gitea, vaultwarden and webdav lives on the data disk (`/mnt/disk`, btrfs) and is bind-mounted to `/var/lib/<service>`. The NixOS root is the `@nixos` subvolume of the same disk.
- Fallback: the SD card still holds Debian. `sudo cp /boot/firmware/config-debian.txt /boot/firmware/config.txt && sudo reboot` boots it.

## Secrets and Encryption (old compose stack)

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

## Services (Docker Compose, retired)

Kept for reference and for the Debian fallback. hub no longer runs any of this.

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
