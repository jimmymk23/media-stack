[!["Buy Me A Coffee"](https://www.buymeacoffee.com/assets/img/custom_images/orange_img.png)](https://www.buymeacoffee.com/linuxshots)

# media-stack

A self-hosted media ecosystem that combines media management, streaming, AI-powered recommendations, and VPN.

This stack includes:

- **VPN:** ([Gluetun](https://github.com/qdm12/gluetun)) For secure and private media downloading
- **Radarr:** For movie management
- **Sonarr:** For TV show management
- **Prowlarr:** A torrent indexer manager for Radarr/Sonarr
- **qBittorrent:** Torrent client for downloading media
- **Seerr:** To manage media requests
- **Jellyfin:** Open-source media streamer
- **Recommendarr:** For AI-powered movie and show recommendations
- **FlareSolverr:** Gets Prowlarr past Cloudflare-protected indexers (VPN mode)
- **Recyclarr:** Syncs TRaSH Guides quality profiles into Radarr/Sonarr
- **Bazarr:** Subtitle management for Radarr/Sonarr
- **Unpackerr:** Extracts RAR/ZIP downloads so they can be imported
- **Maintainerr:** Rule-based cleanup of old or unwatched media
- **Homarr:** Dashboard linking to every service in the stack

## Requirements

- Docker version 28.0.1 or later
- Docker compose version v2.33.1 or later
- Older versions may work, but they have not been tested.

## How it fits together

```
Seerr ──► Radarr / Sonarr ──► Prowlarr ──► torrent indexers   (via VPN)
               │
               └──► qBittorrent ──► torrent peers              (via VPN)
               │
               └──► hardlinks finished files into media/ ──► Jellyfin
```

- **qBittorrent** and **Prowlarr** share the VPN container's network. All their traffic leaves through the VPN tunnel, and if the tunnel drops they lose internet access instead of falling back to your real IP.
- **Radarr, Sonarr, Seerr and Jellyfin** are *not* behind the VPN. They only talk to metadata services and to each other.
- Because of this, other containers reach qBittorrent at `vpn:5080` and Prowlarr at `vpn:9696` (not `qbittorrent` / `prowlarr`).

## Storage modes and mediactl

`./mediactl` (a bash script, macOS with Docker Desktop only) starts the stack in the right storage mode for whichever drives are mounted and moves media between them. Copy `.env.example` to `.env` and fill in the storage and API key variables first.

| Mode | Host folder behind `/data` | When |
|------|----------------------------|------|
| `main` | `DATA_ROOT` (external SSD) | SSD mounted |
| `internal` | `INTERNAL_DATA_ROOT` | SSD unplugged (temporary) |
| `archive` | adds `ARCHIVE_ROOT` at `/data/archive` | archive drive mounted (on top of main or internal) |

Container paths are the same in every mode, so Radarr, Sonarr and Jellyfin need no reconfiguration.

| Command | What it does |
|---------|--------------|
| `./mediactl up [--main\|--internal\|--archive] [--dry-run]` | Start the stack in the detected (or forced) mode |
| `./mediactl stop [--down]` | Stop the stack, keeping containers (`--down` also removes them; config volumes are kept). Restart with `./mediactl up` |
| `./mediactl dashboard [--once] [--interval SECS]` | Live terminal dashboard: drives, container health, VPN IP check. Refreshes every 5s; `q` quits |
| `./mediactl status [--json]` | Drives, free space, running mode, pending sync (`--json` is what the web interface reads) |
| `./mediactl web [--port N]` | Local web interface on `127.0.0.1:7600` (see "Web interface" below) |
| `./mediactl sync [--yes]` | Move internal-drive media to the SSD. Dry run by default; verifies the copy before deleting internal files |
| `./mediactl init-archive` | One-time: register the archive folders in Radarr, Sonarr and Jellyfin |
| `./mediactl library` | Every Radarr/Sonarr title with size and location, plus titles waiting on the internal drive (JSON) |
| `./mediactl find archive\|restore TERM` | List matching titles as JSON (what `archive`/`restore` would match) |
| `./mediactl archive [--yes] [--dry-run] [--all] [--remove-torrents] TITLE...` | Move titles to the archive drive. `--dry-run` prints the plan and changes nothing. `--all` is needed if more than 25 titles match; non-interactive shells need `--yes` |
| `./mediactl restore [--yes] [--dry-run] [--all] TITLE...` | Move titles back from the archive drive |

Notes:

- `sync` needs a hardlink-preserving rsync. The macOS built-in one passes the check on tested machines; if it ever fails, run `brew install rsync` once and prefix the command with the override, e.g. `MEDIACTL_RSYNC=/opt/homebrew/bin/rsync ./mediactl sync --yes` (Intel Macs: `/usr/local/bin/rsync`). `MEDIACTL_RSYNC`, `MEDIACTL_MOVE_TIMEOUT` (default 900s) and `MEDIACTL_POLL_SECS` (default 5) are shell environment variables, not `.env` settings. It refuses to run if `DATA_ROOT` and `INTERNAL_DATA_ROOT` overlap (including case-only differences or `..` in the paths) or free space is short, and it briefly stops Jellyfin too. If it stops midway the stack stays stopped; run `./mediactl up`.
- In internal or archive mode start the stack with `./mediactl up`, not plain `docker compose up -d`, which recreates containers on the `.env` `DATA_ROOT` and drops the archive mount. `archive`/`restore` refuse, changing nothing, if a matched title's folder is not on a mounted drive or the destination drive lacks space.
- Archiving frees no space until the seeding torrent is removed. `--remove-torrents` lists the torrents (name, size, save path), waits for the Radarr/Sonarr move to finish, skips torrents shared with titles you are not archiving, and leaves a torrent in place if anything cannot be confirmed. It needs `QBIT_USER`/`QBIT_PASSWORD`.

First-time archive flow:

```bash
./mediactl up --archive
./mediactl init-archive
./mediactl archive "Some Movie" --remove-torrents
```

## Install media stack

> **⚠️ Jellyfin v12 Upgrade Notice:**
> This stack now ships **Jellyfin 12.1**. Upgrading from `10.11.x` is a **major upgrade** that **cannot be rolled back** without a full restore.
>
> **Before upgrading:**
> - **Take a full backup** of your Jellyfin data and config directories. The release includes database changes that prevent rolling back without a full restore.
> - **Remove third-party plugins first.** Plugins built for 10.11 will not load on 12.x and must be updated by their authors before being re-added.
>
> **After upgrading:**
> - **A full library scan is required.**
>
> See the [Jellyfin 12.0 release notes](https://jellyfin.org/posts/jellyfin-release-12.0/) for full details.

There are three ways to deploy this stack:

1. **With a VPN** (Recommended, and the default configuration in `docker-compose.yml`)
2. **Without a VPN**
3. **With Recommendarr** (An optional tool for AI-generated movie and show recommendations)

> **NOTE:** Every service is assigned to a profile (`vpn` or `no-vpn`).
> Running the `docker compose` command without a profile **will not deploy anything**.
> This prevents accidental or unintentional deployment of media-stack without VPN.

### 1. Create the Docker network

Before deploying the stack, you must first create a Docker network:

```bash
docker network create --subnet 172.20.0.0/16 mynetwork
# Update the CIDR range based on your available IP range
```

### 2. Prepare the storage folder

All media and downloads live under a single host folder, set with the `DATA_ROOT` variable
(default: `/Volumes/MediaServer/data`, an external drive). Create this layout:

```bash
mkdir -p "$DATA_ROOT"/{torrents,media}/{movies,tv}
```

```
$DATA_ROOT/
├── torrents/            # qBittorrent downloads   → /data/torrents in containers
│   ├── movies/
│   └── tv/
└── media/               # Final library           → /data/media in containers
    ├── movies/
    └── tv/
```

How the folders are mounted:

| Container | Host path | Container path |
|---|---|---|
| qBittorrent | `$DATA_ROOT/torrents` | `/data/torrents` |
| Radarr, Sonarr | `$DATA_ROOT` | `/data` |
| Jellyfin | `$DATA_ROOT/media` | `/data/media` |

Radarr and Sonarr see both `torrents/` and `media/` under the same `/data` mount. This lets them
**hardlink** finished downloads into the library instead of copying them, so a file isn't stored
twice and qBittorrent can keep seeding it. Don't split these into separate mounts.

> **NOTE (macOS / external drive):**
> - Docker Desktop must be allowed to access the drive: Settings → Resources → File sharing.
> - The drive must be **mounted before the containers are created**. If it isn't, Docker fails with
>   `mkdir /host_mnt/Volumes/...: permission denied`.
> - A container keeps the mount path it was created with. After changing `DATA_ROOT`, re-run
>   `docker compose --profile vpn up -d` so the containers are recreated, then confirm with
>   `docker inspect radarr --format '{{range .Mounts}}{{.Source}} {{end}}'`.
>   Otherwise, downloads can silently end up on the wrong disk.

### 3. Create the `.env` file

Settings are read from a `.env` file next to `docker-compose.yml`, which Compose loads automatically.
Add `.env` to `.gitignore`, since it holds your VPN credentials.

```env
# Host folder holding torrents/ and media/ (mounted at /data in the containers)
DATA_ROOT=/Volumes/MediaServer/data

# VPN (gluetun)
VPN_SERVICE_PROVIDER=protonvpn   # nordvpn, expressvpn, protonvpn, surfshark or custom
VPN_TYPE=openvpn                 # openvpn or wireguard
SERVER_COUNTRIES=Switzerland
# SERVER_CITIES=                 # Optional

# If VPN_TYPE=openvpn
OPENVPN_USER=
OPENVPN_PASSWORD=

# If VPN_TYPE=wireguard
# WIREGUARD_PRIVATE_KEY=
# WIREGUARD_ADDRESSES=           # Optional for protonvpn

# Static IPs on the "mynetwork" network (see "Static Container IP Requirement")
RADARR_STATIC_CONTAINER_IP=172.20.0.100
SONARR_STATIC_CONTAINER_IP=172.20.0.101
```

| Variable | Default | Purpose |
|---|---|---|
| `DATA_ROOT` | `/Volumes/MediaServer/data` | Host folder for downloads and media |
| `VPN_SERVICE_PROVIDER` | `nordvpn` | VPN provider (nordvpn, expressvpn, protonvpn, surfshark, custom) |
| `VPN_TYPE` | `openvpn` | `openvpn` or `wireguard` |
| `OPENVPN_USER` / `OPENVPN_PASSWORD` | empty | OpenVPN credentials (OpenVPN only) |
| `WIREGUARD_PRIVATE_KEY` / `WIREGUARD_ADDRESSES` | empty | WireGuard settings (WireGuard only) |
| `SERVER_COUNTRIES` / `SERVER_CITIES` | `Switzerland` / empty | Where to connect |
| `VPN_PORT_FORWARDING` | `off` | ProtonVPN port forwarding, see below |
| `RADARR_STATIC_CONTAINER_IP` / `SONARR_STATIC_CONTAINER_IP` | none (required) | Static IPs, see below |

Check what Compose resolves with `docker compose --profile vpn config`.

### 4. Configure your VPN provider

By default, **NordVPN** is the provider if `VPN_SERVICE_PROVIDER` isn't set, but you can switch to:

- **ExpressVPN**
- **SurfShark**
- **ProtonVPN**
- **Custom OpenVPN**
- **WireGuard VPN**

➡️ **Full list of supported VPN providers:** [VPN Providers](https://github.com/qdm12/gluetun-wiki/tree/main/setup/providers)

Switch between OpenVPN and WireGuard by changing `VPN_TYPE` in `.env`, then run
`docker compose --profile vpn up -d` again.

**OpenVPN:** Refer to your VPN provider's documentation to generate an **OpenVPN username and password**.
These are usually different from your normal account login. For ProtonVPN, find them at
account.protonvpn.com → Account → OpenVPN / IKEv2 username. See the
[Gluetun VPN Setup Guide](https://github.com/qdm12/gluetun-wiki/tree/main/setup/providers).

**WireGuard (ProtonVPN example):** Generate a WireGuard config at account.protonvpn.com → Downloads → WireGuard,
and put its private key in `WIREGUARD_PRIVATE_KEY`. Set `WIREGUARD_ADDRESSES` to the config's `Address`
only if your provider needs it.

**ProtonVPN free plan:** Uncomment `- FREE_ONLY=on` in the `vpn` service of `docker-compose.yml`, and set
`SERVER_COUNTRIES` to a country the free plan offers.

**ProtonVPN port forwarding (optional):** Set `VPN_PORT_FORWARDING=on` in `.env`. For OpenVPN, your
`OPENVPN_USER` must end in `+pmp`, and only P2P servers support it. Gluetun pushes the forwarded port into
qBittorrent automatically, which requires **Options → WebUI → "Bypass authentication for clients on localhost"**
to be enabled in qBittorrent.

### Static Container IP Requirement

A **static container IP address** is needed when **Prowlarr** is behind a VPN.
Since Prowlarr can only communicate with **Radarr** and **Sonarr** using their **container IP addresses**,
these must be **manually assigned** to avoid connection issues when containers restart.

Use `RADARR_STATIC_CONTAINER_IP` and `SONARR_STATIC_CONTAINER_IP` in `.env`, with free addresses inside the
`mynetwork` subnet. **Pick addresses high in the range** (for example `.100` and `.101`):
Docker assigns low addresses to other containers first, and a clash leaves Radarr or Sonarr stuck in the
`Created` state with `Address already in use`.
Check what's in use with `docker network inspect mynetwork`.

### 5. Deploy the stack with VPN

```bash
docker compose --profile vpn up -d

# OPTIONAL: Use Nginx as a reverse proxy
# docker compose -f docker-compose-nginx.yml up -d
```

You can also pass the same settings inline instead of using `.env`, for example:
`VPN_SERVICE_PROVIDER=nordvpn OPENVPN_USER=... OPENVPN_PASSWORD=... RADARR_STATIC_CONTAINER_IP=... SONARR_STATIC_CONTAINER_IP=... docker compose --profile vpn up -d`

### 6. Verify the VPN

`qbittorrent` and `prowlarr` should show the VPN's IP address, never your own:

```bash
docker logs vpn                                          # should show a connection and a public IP
docker exec qbittorrent curl -s https://ipinfo.io/ip     # VPN IP
docker exec prowlarr curl -s https://ipinfo.io/ip        # VPN IP
curl -s https://ipinfo.io/ip                             # your real IP, for comparison
docker inspect qbittorrent --format '{{.HostConfig.NetworkMode}}'   # container:<id>, not mynetwork
```

## Deploy the Stack Without VPN

🚨 **Warning:** Deploying without a VPN is **highly discouraged** as it may expose your IP address when torrenting media.

The VPN is on by default in `docker-compose.yml`. To run without it, you must edit the file. Inline comments
mark each line to flip:

- `qbittorrent`: comment out `depends_on` and `network_mode: service:vpn`, uncomment its `networks` and `ports`
- `prowlarr`: comment out `depends_on` and `network_mode: service:vpn`, uncomment its `networks` and `ports`
- `radarr` / `sonarr`: swap the static-IP `networks` block for the plain `- mynetwork` entry

Then run:

```bash
docker compose --profile no-vpn up -d

# OPTIONAL: Use Nginx as a reverse proxy
# docker compose -f docker-compose-nginx.yml up -d
```

## Recommendarr

**Recommendarr** is a web application that uses AI to generate personalized TV show and movie recommendations based on your:

- **Sonarr** library
- **Radarr** library
- **Jellyfin** watchlist and library
- **Trakt** watchlist (Optional)

### Deploying

It is part of the default profiles, so the normal start command includes it:

```bash
COMPOSE_PROFILES=vpn docker compose up -d  # With VPN

# COMPOSE_PROFILES=no-vpn docker compose up -d  # Without VPN
```

Recommendarr starts with the rest of the stack (`./mediactl up` or the web page's Start button). It does nothing useful until you configure it (see "Configure Recommendarr").

## Setup order

Configure the apps in this order, since each step uses what the previous one set up:
**qBittorrent → Radarr → Sonarr → Prowlarr → Jellyfin → Seerr**, then the add-ons (see "Configure the add-ons").

| App | URL |
|---|---|
| qBittorrent | http://localhost:5080 |
| Prowlarr | http://localhost:9696 |
| Radarr | http://localhost:7878 |
| Sonarr | http://localhost:8989 |
| Jellyfin | http://localhost:8096 |
| Seerr | http://localhost:5055 |
| Bazarr | http://localhost:6767 |
| Maintainerr | http://localhost:6246 |
| Homarr | http://localhost:7575 |

## Configure qBittorrent

- Open qBitTorrent at http://localhost:5080. Default username is `admin`. Temporary password can be collected from container log `docker logs qbittorrent`
- Go to Tools --> Options --> WebUI --> Change password
- Go to Tools --> Options --> Downloads:
  - Default Save Path: `/data/torrents`
  - Default Torrent Management Mode: **Automatic**
- No folder creation is needed: the `torrents/movies` and `torrents/tv` folders come from your `DATA_ROOT` layout (see "Prepare the storage folder"). Radarr and Sonarr create the `movies` and `tv` categories automatically when they send a download.

## Configure Radarr

- Open Radarr at http://localhost:7878
- Settings --> Media Management --> Check mark "Movies deleted from disk are automatically unmonitored in Radarr" under File management section --> Save
- Settings --> Media Management --> Scroll to bottom --> Add Root Folder --> Browse to `/data/media/movies` --> OK
- Settings --> Download clients --> qBittorrent --> Add Host (`vpn`) and port (5080) --> Username and password --> Category (`movies`) --> Test --> Save **Note: With the VPN enabled, qBittorrent is reachable on the VPN's service name, so use `vpn` in the Host field. Without the VPN, use `qbittorrent`.**
- Settings --> General --> Enable advance setting --> Select Authentication and add username and password
- Copy the API key from Settings --> General. Prowlarr needs it.
- Indexer will get automatically added during configuration of Prowlarr. See 'Configure Prowlarr' section.

Configure Sonarr in a similar way, with these differences:

- Root folder: `/data/media/tv`
- Download client category: `tv`
- Static IP / port for Prowlarr: `SONARR_STATIC_CONTAINER_IP`, port `8989`

**Add a movie** (After Prowlarr is configured)

- Movies --> Search for a movie --> Add Root folder (`/data/media/movies`) --> Quality profile --> Add movie
- Choose the quality profile carefully: a 2160p remux can be 50 GB or more.
- All queued movies download can be checked here, Activities --> Queue
- Go to qBittorrent (http://localhost:5080) and see if movie is getting downloaded (After movie is queued. This depends on availability of movie in indexers configured in Prowlarr.)

## Configure Prowlarr

- Open Prowlarr at http://localhost:9696
- Settings --> General --> Authentications --> Select Authentication and add username and password
- Add Indexers, Indexers --> Add Indexer --> Search for indexer --> Choose base URL --> Test and Save
- Add application, Settings --> Apps --> Add application --> Choose Radarr --> Prowlarr server (`http://vpn:9696`) --> Radarr server (`http://<RADARR_STATIC_CONTAINER_IP>:7878`, e.g. `http://172.20.0.100:7878`) --> API Key --> Test and Save
- Add application, Settings --> Apps --> Add application --> Choose Sonarr --> Prowlarr server (`http://vpn:9696`) --> Sonarr server (`http://<SONARR_STATIC_CONTAINER_IP>:8989`, e.g. `http://172.20.0.101:8989`) --> API Key --> Test and Save
- This will add indexers in respective apps automatically.

**Note: With the VPN enabled, Prowlarr cannot reach Radarr and Sonarr by `localhost` or container service name, so use their static IPs. Prowlarr is also not reachable by its own container name from other containers, so use `http://vpn:9696` as the Prowlarr server. (Without the VPN, use `http://prowlarr:9696`, `http://radarr:7878` and `http://sonarr:8989`.)**

## Configure Jellyfin

- Open Jellyfin at http://localhost:8096
- When you access the jellyfin for first time using browser, A guided configuration will guide you to configure jellyfin. Follow the guide **through the last screen**. Seerr can't sign in until the wizard is finished.
- Add media library folders: Movies --> `/data/media/movies`, Shows --> `/data/media/tv`

## Configure Seerr

- Open Seerr at http://localhost:5055
- When you access the seerr for first time using browser, A guided configuration will guide you to configure seerr.
- Choose **Jellyfin** as the media server. Hostname `jellyfin`, port `8096`, SSL off, and your Jellyfin username and password. Use `jellyfin`, not `localhost`: `localhost` inside the Seerr container means Seerr itself.
- Sync libraries and enable Movies and Shows.
- Add Radarr: hostname `radarr`, port `7878`, API key, then choose a quality profile and root folder `/data/media/movies`.
- Add Sonarr: hostname `sonarr`, port `8989`, API key, root folder `/data/media/tv`, and enable Season Folders.
- Follow the Seerr document for detailed setup - https://docs.seerr.dev/

## Configure the add-ons

These services start with the rest of the stack (`./mediactl up` or `docker compose --profile vpn up -d`). All of them need `RADARR_API_KEY` and `SONARR_API_KEY` set in `.env` first (Radarr/Sonarr: Settings --> General --> API Key). After editing `.env`, re-run `./mediactl up` so the containers pick the keys up.

### FlareSolverr (Cloudflare-protected indexers)

Only needed when an indexer in Prowlarr fails with a Cloudflare error. FlareSolverr runs inside the VPN container's network (like Prowlarr), so Prowlarr reaches it on `localhost`.

1. Open Prowlarr at http://localhost:9696
2. Settings --> Indexers --> Add (+) --> **FlareSolverr**
3. Name: `FlareSolverr`, Tags: `flaresolverr`, Host: `http://localhost:8191/`
4. Test and Save
5. Edit the failing indexer and add the tag `flaresolverr`, then Test and Save.

### Recyclarr (TRaSH quality profiles)

Recyclarr syncs TRaSH Guides quality profiles and custom formats into Radarr and Sonarr. The config is tracked in this repo at `recyclarr/media-stack.yml` and mounted read-only into the container, so there is nothing to create by hand. It defines the 1080p profiles **HD Bluray + WEB** (Radarr) and **WEB-1080p** (Sonarr); API keys come from `.env` via `!env_var`.

1. Edit `recyclarr/media-stack.yml` (see https://recyclarr.dev and the TRaSH Guides for profile and custom-format IDs). For 4K, swap in the `remux-web-2160p` or `uhd-bluray-web` template contents.
2. Apply it: `docker exec recyclarr recyclarr sync`. It also re-syncs daily (`CRON_SCHEDULE=@daily`).
3. A sync only creates and updates the TRaSH profiles; it never changes which profile a movie or show uses. Do that in Radarr/Sonarr (Mass Editor) or Seerr (Settings --> Services --> default profile).
4. Before moving existing titles onto a new profile, check their files: a profile that does not allow a file's quality (for example Remux or Bluray in WEB-1080p) can make the app replace it with a lower-quality copy.

> The config format follows Recyclarr 8.x, which this stack pins. If a keyword is rejected, run `docker exec recyclarr recyclarr --help`.

### Bazarr (subtitles)

1. Open Bazarr at http://localhost:6767
2. Settings --> Radarr --> enable, Address `radarr`, Port `7878`, API key --> Test and Save
3. Settings --> Sonarr --> enable, Address `sonarr`, Port `8989`, API key --> Test and Save
4. Settings --> Languages --> add your language(s) under Languages Filter, then create a Languages Profile and set it as default for Series and Movies
5. Settings --> Providers --> enable at least one (for example OpenSubtitles.com, which needs a free account)
6. No path mapping is needed: Bazarr sees the same `/data/media/...` paths as Radarr and Sonarr. Archived titles (`/data/archive`) work only when the archive drive is mounted, because `mediactl up` adds it.

### Unpackerr (RAR releases)

Unpackerr is configured entirely from `docker-compose.yml`: it watches `/data/torrents/movies` and `/data/torrents/tv` and extracts archives that Radarr/Sonarr report as downloaded. There is no web UI. Check it with `docker logs unpackerr`; you should see Radarr and Sonarr connect.

### Maintainerr (automatic cleanup, replaces cleanmyarr)

1. Open Maintainerr at http://localhost:6246
2. Settings --> Jellyfin: URL `http://jellyfin:8096`, API key (Jellyfin: Dashboard --> API Keys --> +)
3. Settings --> Radarr: Hostname `radarr`, Port `7878`, API key. Settings --> Sonarr: Hostname `sonarr`, Port `8989`, API key.
4. Settings --> Seerr: URL `http://seerr:5055`, API key (Seerr: Settings --> General)
5. Rules --> create a rule (for example "not watched in 180 days"), pick an action and a grace period
6. Leave the collection on **dry run / manual** at first and review what it would remove before letting it delete anything.

Deleting a title through Radarr/Sonarr removes the media copy, but a seeding torrent keeps its own hardlink to the data, so disk space is freed only when the torrent is removed from qBittorrent too.

### Live TV (Dispatcharr)

Dispatcharr sits between your IPTV provider and Jellyfin/TiviMate. It runs behind the VPN, so the provider sees the VPN's address and live TV stops (rather than leaking) if the tunnel drops. If the provider refuses VPN addresses, try another `SERVER_COUNTRIES` first.

1. Open Dispatcharr at http://localhost:9191 and create the admin account (first visit only).
2. **M3U & EPG Manager** --> add an M3U account of type **Xtream Codes** with the provider's server URL, username and password. Set its max streams to the provider's connection limit. Add the provider's XMLTV URL as an EPG source if it has a separate one.
3. **Channels** --> create channels from the streams you actually watch (pick groups, rename, order, merge duplicates as failover streams), and match each to its EPG entry.
4. Stream profile: keep the default proxy profile (no re-encoding). Docker Desktop on Apple silicon has no hardware transcoding, so avoid profiles that transcode.
5. Copy the M3U and EPG links from Dispatcharr's Channels page. Settings --> Network Access limits which addresses may fetch them; keep it to private ranges (Jellyfin calls from `172.20.0.0/16`, TiviMate from your LAN or Tailscale `100.64.0.0/10`).
6. Users --> set an **XC password** on your user to enable Xtream Codes login for TiviMate.

**Free channels (iptv-org).** Besides the provider, Dispatcharr can carry the public [iptv-org](https://github.com/iptv-org/iptv) channels:

1. **M3U & EPG Manager** --> Add M3U, type **Standard**, URL `https://iptv-org.github.io/iptv/countries/us.m3u` (other countries, languages and categories are listed in iptv-org's PLAYLISTS.md). Then pick the groups you want.
2. iptv-org does not publish guide files, only a grabber. The `iptv-epg` container runs it and serves `guide.xml`; add an EPG source of type **XMLTV** with URL `http://172.20.0.102:3000/guide.xml` (or your `IPTV_EPG_STATIC_CONTAINER_IP`). The first grab takes a while after `./mediactl up`.
3. Its channel list is `iptv-epg/channels.xml`, built for the US playlist by `python3 iptv-epg/build-channels.py us > iptv-epg/channels.xml` (about 160 of the ~730 US channels have a guide source). Rerun it to refresh or for another country, then `./mediactl up`.

**Jellyfin** (Dashboard --> Live TV):

1. Tuner Devices --> + --> **M3U Tuner**, File or URL: Dispatcharr's M3U link with the host changed to `vpn`, e.g. `http://vpn:9191/...`. Simultaneous stream limit: the provider's limit.
2. TV Guide Data Providers --> + --> **XMLTV**, URL: Dispatcharr's EPG link with the host changed to `vpn`. Then Map Channels if any are unmatched.
3. Live TV --> Recording path: `/data/media/livetv`, so DVR recordings land on the SSD next to the library (outside the Radarr/Sonarr roots, so `mediactl` archive/restore leave them alone).
4. Use `vpn`, not `dispatcharr` or `localhost`: Dispatcharr lives in the VPN container's network. Without the VPN use `http://dispatcharr:9191`.

**TiviMate** (or any IPTV player): add a playlist of type **Xtream Codes** with server `http://<mac-address>:9191` and your Dispatcharr username with its XC password, or an M3U playlist with the M3U and EPG links above using the Mac's LAN or Tailscale address. Every viewer, in Jellyfin or TiviMate, uses one of the provider's connections unless they watch the same channel.

### Web interface

`./mediactl web` serves a small page at http://127.0.0.1:7600 (this Mac only) for the things above.

- **Status:** drives and free space, pending sync, and the containers. Running containers that have a web UI (Radarr, Sonarr, Prowlarr, qBittorrent, Seerr, Jellyfin, Bazarr, Maintainerr, Homarr, Recommendarr, Dispatcharr) are links to it.
- **Storage:** the whole library (everything Radarr and Sonarr know about) with size and location. Filter, sort by size, tick titles, then **Archive selected** or **Restore selected**. Below it, the titles waiting on the internal drive with **Preview sync**, and Start/Stop. Sync stays all-or-nothing on purpose: the stack only sees one drive at a time, so a partial sync would leave the rest looking missing in Radarr/Sonarr.

Every move is two steps: **Preview** shows exactly what `mediactl` would do (it runs the `--dry-run` form), and **Confirm** runs it only if the plan has not changed since the preview.

It runs on the Mac, not in a container, because `mediactl` needs the Mac's drives, `rsync` and the docker CLI, and so that it keeps working while `stop`/`sync` take the containers down. It needs Python 3 and `jq`.

- Run it at login: `webui/install.sh` (remove with `webui/install.sh uninstall`; log at `~/Library/Logs/mediactl-web.log`). If it cannot read your external drives, allow `python3` under System Settings > Privacy & Security > Removable Volumes.
- Requests are checked for a local `Host`/`Origin` and a token kept in `~/.config/mediactl-web/token` (mode 0600). There is no other login, so anyone who can use your Mac account can use it. Do not expose the port to your network.
- Homarr tile: in Homarr add an app tile with the address `http://localhost:7600`, or an iFrame widget pointing at it (the page already allows being framed by `localhost:7575`; set `MEDIACTL_WEB_FRAME_ORIGINS` if Homarr is on another origin). Homarr itself cannot run archive/restore, so it only links to this page.
- `MEDIACTL_WEB_PORT` changes the port; it is a shell-environment variable like the other `MEDIACTL_*` ones.

### Homarr (dashboard)

1. Open Homarr at http://localhost:7575 and create the admin account.
2. Add apps/integrations using container names: Radarr `http://radarr:7878`, Sonarr `http://sonarr:8989`, Jellyfin `http://jellyfin:8096`, Seerr `http://seerr:5055`, Bazarr `http://bazarr:6767`, Maintainerr `http://maintainerr:6246`. qBittorrent, Prowlarr and Dispatcharr sit behind the VPN container, so use `http://vpn:5080`, `http://vpn:9696` and `http://vpn:9191`.
3. Set each app's *external* link to its `http://localhost:PORT` address so the tiles open in your browser.
4. `HOMARR_SECRET_ENCRYPTION_KEY` in `.env` encrypts the API keys Homarr stores. Keep it: if it changes, saved integrations must be re-entered. The Docker socket is intentionally not mounted.

### Jellyfin plugins

Install in Jellyfin at http://localhost:8096 --> Dashboard --> Plugins. Restart Jellyfin after installing: `docker restart jellyfin`, then hard-refresh the browser.

1. **Playback Reporting** and **Trakt**: Catalog tab --> search the name --> Install. (Both are in Jellyfin's default catalog.)
2. **Intro Skipper**: Repositories tab --> + --> Name `Intro Skipper`, URL `https://intro-skipper.org/manifest.json` --> Save. Catalog tab --> Intro Skipper --> Install. It needs Jellyfin 10.11.11 or newer, which this stack pins, and the `linuxserver/jellyfin` image already includes the ffmpeg it needs. Analysis runs as a scheduled task (Dashboard --> Scheduled Tasks) and takes a while on a large library.
3. **Jellyfin Enhanced**: Repositories tab --> + --> Name `Jellyfin Enhanced`, URL `https://raw.githubusercontent.com/n00bcodr/jellyfin-plugins/main/manifest.json` --> Save. Catalog tab --> Jellyfin Enhanced --> Install. After the restart, press `?` in the Jellyfin web UI; if the Enhanced panel opens it works. Connect Seerr in the plugin's settings (URL `http://seerr:5055` and its API key) to get requests from inside Jellyfin.
4. Optional: the **File Transformation** plugin (`https://www.iamparadox.dev/jellyfin/plugins/manifest.json`) unlocks extra UI features in Intro Skipper and Jellyfin Enhanced. Both work without it.

## Troubleshooting

- **A container won't start with `permission denied` on `/host_mnt/Volumes/...`:** the external drive isn't mounted. Plug it in and re-run `docker compose --profile vpn up -d`.
- **Radarr or Sonarr stuck in `Created` with `Address already in use`:** its static IP is taken. Pick a higher address in `.env`, see "Static Container IP Requirement".
- **Downloads go to the wrong disk:** the containers were created with an old `DATA_ROOT`. Fix `.env` and re-run `docker compose --profile vpn up -d`.
- **Seerr warns "The `/app/config` volume mount was not configured properly":** the image's marker file was copied into the volume. Your data is saved. Remove the warning with `docker exec seerr rm /app/config/DOCKER`.
- **Radarr/Sonarr log `429 Too Many Requests` from an indexer:** the indexer is rate-limiting you. Radarr retries on the next search.
- **Prowlarr or qBittorrent has no internet:** the VPN is down. Check `docker logs vpn`.
- **Recyclarr, Bazarr or Unpackerr can't connect to Radarr/Sonarr (401):** `RADARR_API_KEY`/`SONARR_API_KEY` are empty or wrong in `.env`. Fix them and re-run `./mediactl up`.
- **FlareSolverr unreachable from Prowlarr:** use `http://localhost:8191/` (not a container name), and recreate it after any VPN container recreate: `docker compose --profile vpn up -d`.

## Access from other devices

**Same network.** Jellyfin (8096), Seerr (5055), Homarr (7575) and Dispatcharr (9191, for TiviMate) are published on all interfaces, so any device on your Wi-Fi can open them at the Mac's address, e.g. `http://192.168.68.100:8096`. Give the Mac a DHCP reservation in your router so the address stays fixed, and allow Docker's incoming connections if the macOS firewall asks. Radarr, Sonarr, Prowlarr, qBittorrent, Bazarr, Maintainerr and Recommendarr are bound to `127.0.0.1` in `docker-compose.yml` and are only reachable from the Mac itself. To open one to the LAN, remove the `127.0.0.1:` prefix and run `./mediactl up`.

**From anywhere (private network).** Use [Tailscale](https://tailscale.com) rather than forwarding router ports:

1. `brew install --cask tailscale` on the Mac, sign in, and install Tailscale on your phone and laptop with the same account.
2. Open `http://<mac-tailnet-name>:8096` (or the Mac's `100.x.y.z` address) from any of those devices; Jellyfin's apps take the same URL as the server address.
3. Keep the Mac awake (System Settings > Energy > prevent automatic sleeping), otherwise the services disappear when it sleeps.
4. Never forward these ports on your router.

The `mediactl web` page stays on `127.0.0.1` on purpose: it can move and delete media and has no login. Homarr's tiles and the web page's container links use `localhost`, so they only work on the Mac itself; on other devices use the addresses above.

## Malware scan (ClamAV)

A `clamav` container scans **new files in `/data/torrents`** once a day (the first scan, a few minutes after start, covers the last 7 days). It is **report-only**: it never deletes or moves anything, because Radarr/Sonarr hardlink imports (removing the torrent copy would not remove the library copy) and a false positive must not eat media you want.

- Results are on the web page's Status tab ("Malware scan") and in `./mediactl status`; the last 20 detections are in `./mediactl status --json`.
- If something is detected: delete the torrent in qBittorrent and the title in Radarr/Sonarr, or look it up for a false positive.
- It needs about 1.5 GB of RAM while a scan runs (the container is capped at 3 GB), and the first run downloads the signatures. Make sure Docker Desktop has enough memory.
- Optional `.env` setting: `CLAMAV_SCAN_INTERVAL_HOURS` (default 24).
- Limits: ClamAV catches known malware (executables, scripts, archives). It does not find exploits aimed at video parsers, so keep Jellyfin's image current.

## Configure Recommendarr

Recommendarr is an AI based movies/tvshows recommendation tool. It needs an OpenAI-compatible API; this setup uses **Ollama running natively on the Mac** (not in Docker, so it can use the Apple GPU).

One-time Ollama setup on the host:

```bash
brew install ollama
brew services start ollama    # serves on 127.0.0.1:11434 and restarts at login
ollama pull llama3.1:8b       # any chat model works; 8B-class fits in 16 GB of RAM
curl -s localhost:11434/api/tags   # should list the model
```

From inside the Recommendarr container the host is `host.docker.internal`, so the API URL is `http://host.docker.internal:11434/v1`. Ollama ignores the API key, but the field cannot be empty: enter any text, for example `ollama`.

- Open Recommendarr at http://localhost:3000
- Login with default username `admin` and password `1234`
- Settings --> Account --> Change Password and change your admin password
- Settings --> AI service --> API URL (`http://host.docker.internal:11434/v1`) --> API Key (any text, e.g. `ollama`) --> Fetch available models --> Set Max tokens (best to keep it under 2000) --> Set Temperature (Best to keep at 0.8)
- Settings --> Sonarr --> Sonarr URL (http://sonarr:8989) --> API Keys (Sonarr API Key) --> Test Connection --> Save Sonarr setting
- Settings --> Radarr --> Radarr URL (http://radarr:7878) --> API Keys (Radarr API Key) --> Test Connection --> Save Radarr setting
- Settings --> Jellyfin --> Jellyfin URL (http://jellyfin:8096) --> API Keys (Jellyfin API Key) --> User ID (Add your jellyfin user id) --> Test Connection --> Save Jellyfin settings
- Test recommendarr: Recommendations --> Choose LLM Model from drop down list --> Enable Jellyfin Watch History toggle --> Select language --> Choose genres --> Discover recommendations
- You should be able to see recommendations based on your Jellyfin watch history

## Configure Nginx

- Get inside Nginx container
- `cd /etc/nginx/conf.d`
- Add proxies for all tools.

`docker cp nginx.conf nginx:/etc/nginx/conf.d/default.conf && docker exec -it nginx nginx -s reload`
- Close ports of other tools in firewall/security groups except port 80 and 443.


## Apply SSL in Nginx

- Open port 80 and 443.
- Get inside Nginx container and install certbot and certbot-nginx `apk add certbot certbot-nginx`
- Add URL in server block. e.g. `server_name  localhost mediastack.example.com;` in /etc/nginx/conf.d/default.conf
- Run `certbot --nginx` and provide details asked.

## Radarr Nginx reverse proxy

- Settings --> General --> URL Base --> Add base (/radarr)
- Add below proxy in nginx configuration

```
location /radarr {
    proxy_pass http://radarr:7878;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection $http_connection;
  }
```

- Restart containers.

## Sonarr Nginx reverse proxy

- Settings --> General --> URL Base --> Add base (/sonarr)
- Add below proxy in nginx configuration

```
location /sonarr {
    proxy_pass http://sonarr:8989;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection $http_connection;
  }
```

## Prowlarr Nginx reverse proxy

- Settings --> General --> URL Base --> Add base (/prowlarr)
- Add below proxy in nginx configuration

This may need to change configurations in indexers and base in URL.

```
location /prowlarr {
    proxy_pass http://prowlarr:9696; # Comment this line if VPN is enabled.
    # proxy_pass http://vpn:9696; # Uncomment this line if VPN is enabled.
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection $http_connection;
  }
```

- Restart containers.

**Note: If VPN is enabled, then Prowlarr is reachable on vpn's service name**

## qBittorrent Nginx proxy

```
location /qbt/ {
    proxy_pass         http://qbittorrent:5080/; # Comment this line if VPN is enabled.
    # proxy_pass         http://vpn:5080/; # Uncomment this line if VPN is enabled.
    proxy_http_version 1.1;

    proxy_set_header   Host               http://qbittorrent:5080; # Comment this line if VPN is enabled.
    # proxy_set_header   Host               http://vpn:5080; # Uncomment this line if VPN is enabled.
    proxy_set_header   X-Forwarded-Host   $http_host;
    proxy_set_header   X-Forwarded-For    $remote_addr;
    proxy_cookie_path  /                  "/; Secure";
}
```

**Note: If VPN is enabled, then qbittorrent is reachable on vpn's service name**

## Jellyfin Nginx proxy

- Add base URL, Admin Dashboard -> Networking -> Base URL (/jellyfin)
- Add below config in Ngix config

```
 location /jellyfin {
        return 302 $scheme://$host/jellyfin/;
    }

    location /jellyfin/ {

        proxy_pass http://jellyfin:8096/jellyfin/;

        proxy_pass_request_headers on;

        proxy_set_header Host $host;

        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $http_host;

        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $http_connection;

        # Disable buffering when the nginx proxy gets very resource heavy upon streaming
        proxy_buffering off;
    }
```

## Seerr Nginx proxy

**Currently Seerr doesnot officially support the subfolder/path reverse proxy. They have a workaround documented here without an official support. Find it [here](https://docs.seerr.dev/extending-seerr/reverse-proxy)**

```
location / {
        proxy_pass http://127.0.0.1:5055;

        proxy_set_header Referer $http_referer;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Real-Port $remote_port;
        proxy_set_header X-Forwarded-Host $host:$remote_port;
        proxy_set_header X-Forwarded-Server $host;
        proxy_set_header X-Forwarded-Port $remote_port;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Ssl on;
    }
```

- Restart containers

## Star History

[![Star History Chart](https://api.star-history.com/chart?repos=navilg/media-stack&type=date&legend=top-left)](https://www.star-history.com/?repos=navilg%2Fmedia-stack&type=date&legend=top-left)

## Disclaimer  

> Neither the author nor the developers of the code in this repository **condone or encourage** downloading, sharing, seeding, or peering of **copyrighted material**.  
> Such activities are **illegal** under international laws.  
>
> This project is intended for **educational purposes only**.  
