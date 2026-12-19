# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

A Docker Compose definition of a self-hosted media stack (gluetun VPN, qBittorrent, Prowlarr, Radarr, Sonarr, Seerr, Jellyfin, plus add-ons FlareSolverr, Recyclarr, Bazarr, Unpackerr, Maintainerr, Homarr, Recommendarr and a ClamAV scanner). The deliverable is `docker-compose.yml` plus optional reverse-proxy files (`docker-compose-nginx.yml` + `nginx.conf`, or `docker-compose-traefik.yml`).

This is a personal fork of `navilg/media-stack`, running on macOS (Docker Desktop) with the VPN **enabled** and media stored on an external SSD. The fork's local changes (VPN on, `DATA_ROOT` bind mounts, `UMASK`, gluetun WireGuard/port-forwarding options) diverge from upstream, so the README's setup steps are partly stale — see "README drift" below.

## Commands

```bash
# One-time: external network the stack attaches to (must exist before `up`)
docker network create --subnet 172.20.0.0/16 mynetwork

# Validate config / see resolved values from .env (the closest thing to a "test")
docker compose --profile vpn config

# Start / apply compose or .env changes (recreates only changed containers)
docker compose --profile vpn up -d
# In internal/archive mode use ./mediactl up instead: plain `docker compose up -d` recreates
# containers on the .env DATA_ROOT and drops the archive mount.

# Preferred: start in the right storage mode for whichever drives are mounted
./mediactl up                 # main (SSD) / internal fallback, + archive if mounted; starts Docker Desktop if it is not running
./mediactl stop [--down]      # stop the stack (all profiles); --down removes containers
./mediactl dashboard          # live view (drives, containers, VPN IP); --once for a single frame
./mediactl status [--json]    # drives, free space, running mode, pending sync (--json feeds the web UI)
./mediactl web                # local web UI on 127.0.0.1:7600 (webui/install.sh runs it at login)
./mediactl library             # JSON: every title with size and location + titles waiting on the internal drive
./mediactl find archive|restore TERM   # JSON list of titles archive/restore would match
./mediactl sync [--yes]       # move internal-drive media to the SSD (dry run by default)
./mediactl init-archive       # one-time: archive root folders in Radarr/Sonarr/Jellyfin
./mediactl archive [--yes] [--dry-run] [--all] [--remove-torrents] TITLE...
./mediactl restore [--yes] [--dry-run] [--all] TITLE...
./mediactl update [--yes] [--no-backup] [SERVICE...]   # pull bumped image tags, recreate only changed services safely (dry run by default)
bash tests/run.sh             # mediactl unit tests (stubbed docker/curl)

# Check status, VPN health, and that torrent traffic exits via the VPN
docker compose --profile vpn ps
docker logs vpn
docker exec qbittorrent curl -s https://ipinfo.io/ip    # must NOT be the host's public IP
```

Running `docker compose` **without a profile deploys nothing** — every service is gated by `vpn` or `no-vpn`. This is deliberate upstream, to prevent accidentally running without a VPN.

## Architecture

**VPN toggle is done by commenting/uncommenting lines, not by profile alone.** For VPN mode, `qbittorrent` and `prowlarr` use `network_mode: service:vpn` + `depends_on: vpn (service_healthy)`, and their published ports move onto the `vpn` service. Inline comments in `docker-compose.yml` mark which lines to flip for each mode; keep both variants intact when editing.

**Networking consequences of VPN mode** (the non-obvious part):
- qBittorrent and Prowlarr share gluetun's network namespace; gluetun's firewall is the kill switch, so they have no internet if the tunnel drops.
- Other containers reach them via the `vpn` hostname: qBittorrent at `vpn:5080`, Prowlarr at `vpn:9696`.
- Prowlarr *cannot* resolve other container names, so Radarr and Sonarr get static IPs on `mynetwork` (`RADARR_STATIC_CONTAINER_IP`, `SONARR_STATIC_CONTAINER_IP`) and Prowlarr's app config points at those IPs. Pick IPs high in the subnet (e.g. `.100`, `.101`): Docker hands out low addresses dynamically to other containers first, and a clash leaves the container stuck in "Created" with `Address already in use`.
- Containers not behind the VPN (Radarr, Sonarr, Seerr, Jellyfin) talk to each other by service name on `mynetwork`.
- Host port exposure: only Jellyfin (8096), Seerr (5055) and Homarr (7575) are published on all interfaces (LAN/Tailscale reachable). The admin UIs (Radarr, Sonarr, Prowlarr, qBittorrent, Bazarr, Maintainerr, Recommendarr) are published as `127.0.0.1:PORT:PORT`. Keep that prefix, including on the commented no-VPN variants; the port-guard test accepts both forms.

**ClamAV (`clamav/scan.sh`).** In the `vpn`/`no-vpn` profiles. A POSIX-sh loop (entrypoint overridden) runs a one-shot `clamscan` daily over files in `/data/torrents` newer than a marker file (first run: last 7 days), with `/data/torrents` mounted read-only, as the `clamav` user, `cap_drop: ALL`, 3 GB cap. It is deliberately report-only: it never deletes or moves anything (hardlinks mean removing the torrent copy would not remove the library copy, and a false positive must not eat media). Results live in the `clamav-state` volume (`last-scan.txt`, `detections.log`); `mediactl status [--json]` reads them with `docker exec` and the web Status tab renders them. A failed scan keeps the marker so the same files are retried.

**Add-on services.** Recyclarr, Bazarr, Unpackerr and Maintainerr are in the `vpn`/`no-vpn` profiles (so `mediactl up` starts them) and sit on `mynetwork`, reaching Radarr/Sonarr by service name. Recyclarr and Unpackerr read `RADARR_API_KEY`/`SONARR_API_KEY` from `.env` (the same keys `mediactl` uses). FlareSolverr is `vpn`-profile only and uses `network_mode: service:vpn` like Prowlarr, so Prowlarr reaches it at `http://localhost:8191/`. Bazarr mounts only `media` (plus `/data/archive` via `docker-compose.archive.yml`); Unpackerr mounts only `torrents`. Paths must stay identical to Radarr/Sonarr's (`/data/media/...`, `/data/torrents/...`) or imports and subtitle lookups break. Maintainerr replaces the old commented-out cleanmyarr block. Homarr (dashboard, port 7575) is in the same profiles on `mynetwork`; it needs `HOMARR_SECRET_ENCRYPTION_KEY` in `.env` (compose refuses to start without it) and deliberately does not mount the Docker socket. In Homarr, integrations use container-name URLs (`radarr:7878`, `vpn:5080` for qBittorrent, `vpn:9696` for Prowlarr) and must be linked to an app tile whose href is `http://localhost:PORT`, otherwise widget links point at container names the browser cannot resolve. App-side setup is in the README ("Configure the add-ons"). Recyclarr's config is `recyclarr/media-stack.yml` in this repo, bind-mounted read-only at `/config/configs/media-stack.yml` (with `RECYCLARR_CREATE_CONFIG=false` so the broken starter template is not recreated). Recyclarr only creates profiles; moving titles onto them is done in Radarr/Sonarr/Seerr, and a profile that does not allow a file's quality (Remux/Bluray vs WEB-1080p) can trigger replacements.

**Storage layout (hardlink-friendly, TRaSH-style).** One host directory, `DATA_ROOT` (default `/Volumes/MediaServer/data`, the external SSD), holds `torrents/{movies,tv,...}` and `media/{movies,tv,...}`:
- Radarr and Sonarr mount all of `DATA_ROOT` at `/data`, so imports from `/data/torrents/*` into `/data/media/*` are hardlinks on the same filesystem, not copies. Keep it that way; splitting these into separate mounts breaks hardlinking.
- qBittorrent mounts only `torrents` at `/data/torrents`, and Jellyfin only `media` at `/data/media`.
- In-app paths are: qBittorrent default save path `/data/torrents` with categories `movies` and `tv`; Radarr root `/data/media/movies`; Sonarr root `/data/media/tv`.
- App config lives in named Docker volumes (`*-config`), not on the SSD.

**Storage modes (`mediactl`).** Modes are `main` (`DATA_ROOT` on the SSD), `internal` (fallback to `INTERNAL_DATA_ROOT` when the SSD is absent) and `archive` (adds the archive drive on top of either). Container paths are identical in every mode; only the host folder behind `/data` changes. `docker-compose.archive.yml` adds `/data/archive` (rw for Radarr/Sonarr, ro for Jellyfin). `sync` is host-side `rsync -aH` of the whole internal root, so it needs a hardlink-capable rsync (the macOS built-in passes the probe here; if it ever fails, `brew install rsync` and prefix the command with `MEDIACTL_RSYNC=/opt/homebrew/bin/rsync`, or `/usr/local/bin/rsync` on Intel). It refuses overlapping roots (equal, nested, symlinked, differing only in letter case, or containing `..`; checked by device/inode, again after the SSD folder is created), needs free space, stops Jellyfin along with qBittorrent/Radarr/Sonarr while it runs, takes the same lock as `up`, is a dry run unless `--yes`, and verifies the copy before deleting internal files; if it stops midway the stack stays stopped until `./mediactl up`. `archive`/`restore` move titles through the Radarr/Sonarr editor API, refuse (changing nothing) unless the stack is running and every matched title's folder exists on a mounted drive and the destination drive has room, require the archive mounted in both Radarr and Sonarr, refuse empty search terms, print "Matched: N movie(s), M show(s)" before confirming, need `--all` when more than 25 titles match, and need `--yes` in non-interactive shells. Archiving frees no space until the seeding torrent is removed: `--remove-torrents` lists them (name, size, save path) from qBittorrent, waits for the arr move to finish (shell-env `MEDIACTL_MOVE_TIMEOUT` default 900s, `MEDIACTL_POLL_SECS` default 5), skips torrents also used by a title not being archived, and fails closed (leaves the torrent) if anything cannot be confirmed.

**Web interface (`webui/`).** `./mediactl web` runs `webui/server.py` (Python 3 stdlib, no dependencies) on `127.0.0.1:7600`, with a single static page `webui/index.html`. It runs on the host, not in a container: `mediactl` needs the Mac's mounts, `rsync` and docker CLI, and a containerised UI would be taken down by the `stop`/`sync` it triggers. It only ever runs `mediactl` with an argv list from a fixed allow-list (never a shell string) and reads machine-readable output (`status --json`, `library`, `find`), never parses human text. The Storage tab lists the whole library (`library`) for title-by-title archive/restore; the page checks that the preview's `Matched: N` equals the number of titles ticked and withholds Confirm if not. Container names link to `localhost:<port>` using `SERVICE_UI_PORTS` in `server.py` (a test checks each port is still published in `docker-compose.yml`). Sync is deliberately not per-title: the stack sees one drive at a time, so a partial sync would leave titles looking missing. Mutations are two-step: `POST /api/plan` runs the `--dry-run` form and returns a `plan_id` (a hash of the command plus the exact plan text); `POST /api/run` re-runs the dry run and starts the real command (`--yes`) only if the hash still matches, one job at a time. Guards: loopback bind, `Host`/`Origin` checks, and an `X-Mediactl-Token` header (token file `~/.config/mediactl-web/token`, mode 0600). Homarr cannot run archive/restore (it has no parameter forms or host-script actions); it only gets a tile linking to this page. `webui/install.sh` installs a per-user launchd agent. Tests: `webui/test_server.py` (run via `tests/test_webui.sh`) uses a fake `mediactl`.

**Startup and defaults.** `./mediactl up` first makes sure Docker answers (`ensure_docker`): if the daemon is down it opens Docker Desktop (`open -g -a Docker`) and waits up to `MEDIACTL_DOCKER_TIMEOUT` seconds (default 180); `up --dry-run` never launches it, and `stop`, `sync`, `archive` and `status` do not start Docker, they just report it is down. This also covers the web page's Start button, which runs `./mediactl up`. Recommendarr is in the default `vpn`/`no-vpn` profiles, so it starts with everything else, but it is inert until configured: its LLM backend is Ollama running natively on the Mac (for the Apple GPU), reached from the container at `http://host.docker.internal:11434/v1` (README: "Configure Recommendarr"). Images must be multi-arch because the host is Apple silicon: check arm64 before pinning a tag (for ClamAV only the `-debian` tags are multi-arch; plain `1.4.7` is amd64-only and fails to pull).

**macOS / external drive caveats:**
- If the SSD isn't mounted, Docker can't create `/Volumes/...` (`permission denied`), so containers with `DATA_ROOT` mounts fail to start.
- Bind-mount sources are fixed when a container is created. After changing `DATA_ROOT`, re-run `up -d` and confirm with `docker inspect <c> --format '{{range .Mounts}}{{.Source}} {{end}}'`. A stale `DATA_ROOT` once silently sent downloads to the internal disk.

## Workflow

- Run `bash tests/run.sh` (and `docker compose --profile vpn config -q` after compose edits) before committing; all tests must pass.
- Branches: `main` is the integration branch and has been fast-forwarded from feature branches (`dev` and the `feat/*` branches are contained in it). Commits and pushes happen only when the user asks; end commit messages with the attribution trailer the session specifies.
- Do not run `./mediactl up`, `stop`, `sync`, `archive` or `restore` against the live stack without the user's go-ahead: they recreate containers, interrupt downloads or move media. Previews (`--dry-run`, `status`, `library`, `find`) are safe.
- The user's real web UI runs on port 7600 as a launchd agent (`webui/install.sh`). For demos or UI checks start a separate `webui/server.py` on another port (e.g. `MEDIACTL_WEB_PORT=7601`) against a fake `mediactl` (`MEDIACTL_BIN`), and stop it by the PID that `lsof -nP -iTCP:<port> -sTCP:LISTEN` shows. Never `pkill -f server.py` or similar broad patterns: they would also kill the real service.
- Keep README, this file and `.env.example` in step with behaviour changes; tests that guard drift (e.g. the published-ports check) should be extended rather than bypassed.

## Configuration

All site-specific values come from `.env`. It is gitignored and holds VPN credentials, so never commit it or echo its secrets. The variables referenced by compose are `DATA_ROOT`, `VPN_SERVICE_PROVIDER`, `VPN_TYPE` (`openvpn` | `wireguard`), `OPENVPN_USER`/`OPENVPN_PASSWORD`, `WIREGUARD_PRIVATE_KEY`/`WIREGUARD_ADDRESSES`, `VPN_PORT_FORWARDING`, `SERVER_COUNTRIES`/`SERVER_CITIES`, and the two static IPs. `mediactl` additionally reads `INTERNAL_DATA_ROOT`, `ARCHIVE_ROOT` (empty disables archive), `RADARR_API_KEY`, `SONARR_API_KEY`, optional `JELLYFIN_API_KEY`/`JELLYFIN_MOVIES_LIBRARY`/`JELLYFIN_TV_LIBRARY`, optional `QBIT_USER`/`QBIT_PASSWORD` (only for `--remove-torrents`); optional `CLAMAV_SCAN_INTERVAL_HOURS` (compose, default 24); `HOMARR_SECRET_ENCRYPTION_KEY` (compose, for Homarr); `.env.example` lists them with placeholders. `MEDIACTL_RSYNC`, `MEDIACTL_DOCKER_TIMEOUT` (seconds `up` waits for Docker Desktop to start, default 180), `MEDIACTL_MOVE_TIMEOUT`, `MEDIACTL_POLL_SECS`, `MEDIACTL_WEB_PORT`, `MEDIACTL_WEB_FRAME_ORIGINS` and the `update` knobs (`MEDIACTL_BACKUP_DIR`, `MEDIACTL_BACKUP_IMAGE`, `MEDIACTL_UPDATE_*`) are shell-environment overrides read from the process environment only, not `.env` settings; set them by prefixing the command. The traefik file additionally uses `DOMAIN`, `LE_EMAIL`, `HASHED_ADMIN_USER_PASS`.

Image tags are pinned to specific versions; upstream bumps them in dedicated `chore: bump <image> to vX` commits. Here Renovate (`renovate.json`) opens the bump PRs and CI (`.github/workflows/ci.yml`: `tests/run.sh`, compose config, `scripts/check-image-platforms.sh` for linux/arm64) gates them.

**Updating (`mediactl update`).** Compares each running container's image ID with the image its tag now resolves to (after `compose pull`), and recreates only the differing services one at a time (`up -d --no-deps`, same `DATA_ROOT`/archive files as `up`). Per service: stop, tar its named volumes into `MEDIACTL_BACKUP_DIR` (default `~/media-stack-backups/<ts>`) via `MEDIACTL_BACKUP_IMAGE` (alpine), recreate, `wait_service_ok` (healthcheck, or stays running `MEDIACTL_UPDATE_SETTLE_SECS`; `MEDIACTL_UPDATE_TIMEOUT` default 300s). Failure: `docker tag` the old image ID back onto the tag, restore the volumes, recreate, stop. `vpn` is applied first and services with `network_mode: service:vpn` are force-recreated after it. Dry run unless `--yes`; takes the `up`/`sync` lock; never starts Docker. Tests: `tests/test_update.sh` (stateful docker stub). Keep ClamAV's healthcheck cheap and short-interval (1m): a long interval makes `update` wait for the first check.

## README drift

The README describes upstream defaults that no longer match this fork:
- It refers to a `torrent-downloads` volume, `/downloads/movies` and `/downloads/tvshows`, plus a manual `mkdir`/`chown` step. In this fork the paths are `/data/...`, the TV folder is `tv`, and no `chown` is needed on Docker Desktop.
- It says the VPN is disabled by default; here it is enabled.
- It shows credentials passed inline on the command line; here they come from `.env`.

Prefer the compose file and this document when they conflict with the README.
