# server-health

An ultra-light, text-only status page for a small home server. It was made for **Alpine Linux (diskless) on a Raspberry Pi**, but most of it works on any Linux box.

```
███████╗███████╗██████╗ ██╗   ██╗███████╗██████╗    ██╗  ██╗███████╗ █████╗ ██╗  ████████╗██╗  ██╗
██╔════╝██╔════╝██╔══██╗██║   ██║██╔════╝██╔══██╗   ██║  ██║██╔════╝██╔══██╗██║  ╚══██╔══╝██║  ██║
███████╗█████╗  ██████╔╝██║   ██║█████╗  ██████╔╝   ███████║█████╗  ███████║██║     ██║   ███████║
╚════██║██╔══╝  ██╔══██╗╚██╗ ██╔╝██╔══╝  ██╔══██╗   ██╔══██║██╔══╝  ██╔══██║██║     ██║   ██╔══██║
███████║███████╗██║  ██║ ╚████╔╝ ███████╗██║  ██║   ██║  ██║███████╗██║  ██║███████╗██║   ██║  ██║
╚══════╝╚══════╝╚═╝  ╚═╝  ╚═══╝  ╚══════╝╚═╝  ╚═╝   ╚═╝  ╚═╝╚══════╝╚═╝  ╚═╝╚══════╝╚═╝   ╚═╝  ╚═╝

── System ─────────────────────────────────────────────
Uptime       4 d 7 h
CPU          ⣿⣿⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀    9 %
RAM          ⣿⣿⣿⣿⡇⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀⣀   21 %   0.8 / 3.7 GB
Temperature  ⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⡇⣀⣀⣀⣀⣀⣀⣀⣀⣀   53 °C  no throttling
...
```

- **A shell script** (busybox `sh`) reads `/proc`, `/sys` and a few tools, then writes a small `status.json` to RAM every 5 seconds.
- **A single static HTML page** fetches that file and shows it. It's served by any web server (Caddy here). Catppuccin Macchiato colours, braille bars, ANSI Shadow banner.
- **No database, no daemon to install, no build step.** The collector uses about 1 MB of RAM and under 1% of one Pi 4 core.

## What it shows

| Section | Rows |
|---|---|
| System | uptime, CPU %, load, RAM, swap, temperature + Raspberry Pi throttling/undervoltage flags, network rate |
| Storage | used / total for each disk you list, or "not mounted" |
| Services | running or stopped (by process name), Docker containers: state, uptime, restarts, optional HTTP check |
| Maintenance | last backup (from a log file), unsaved `lbu` changes (Alpine diskless), pending `apk` updates, clock sync (chrony) |

Values turn yellow or red past their thresholds. A status line appears under the banner **only when something is wrong**. It also flags old data (collector stopped) and an unreachable server. Maintenance rows whose tool isn't installed are hidden.

## Files

| File | Goes to | Purpose |
|---|---|---|
| `collect.sh` | `/srv/health/collect.sh` | the collector, settings at the top |
| `health.initd` | `/etc/init.d/health` | OpenRC service (supervised, restarted if it dies) |
| `www/index.html` | `/srv/health/www/index.html` | the page (font embedded, nothing else to load) |
| `font/` | (not needed at runtime) | the font subset embedded in the page, and its licence |
| `dev/preview.py` | (your PC) | preview server with fake data |

## Install (Alpine Linux)

```sh
apk add curl jq                          # Docker API check
apk add raspberrypi-utils-vcgencmd       # optional, Raspberry Pi throttling flags

mkdir -p /srv/health/www
cp collect.sh /srv/health/ && chmod 755 /srv/health/collect.sh
cp www/index.html /srv/health/www/
cp health.initd /etc/init.d/health && chmod 755 /etc/init.d/health
rc-update add health default && rc-service health start
```

On a **diskless** Alpine, packages and files under `/etc` only survive a reboot once they are saved:

- install the packages while the boot media is writable, so they land in the apk cache (`mount -o remount,rw /media/mmcblk0p1`, then remount `ro`);
- run `lbu include /etc/init.d/health` (new init scripts are not saved automatically), then `lbu commit -d`.

The service declares `need srv-mounted`, a small init script that checks `/srv` is mounted. If you don't have one, remove that word from `depend()`.

### Caddy

```caddyfile
:80 {
	redir /health /health/ 308
	handle_path /health/* {
		root * /srv/health/www
		@data path /status.json
		root @data /run/health
		header @data Cache-Control "no-store"
		file_server
	}
	# ...your other routes, inside handle { }
}
```

The page only uses relative URLs, so it works the same under a path (`/health/`) or on its own domain.

## Settings

Edit the top of `collect.sh`, then run `rc-service health restart`:

- `SERVICES`: `label=process-name` pairs, matched against `/proc/*/comm`
- `DISKS`: one `path:label` per line
- `HTTP_CHECKS`: `container=url`; any HTTP answer below 500 (401 included) counts as answering
- `SOCK`: Docker socket, empty to drop the container section
- `BACKUP_LOG`: a log containing lines like `=== 2026-12-02 02:00:41 backup end: OK` (or `FAILED`); empty to drop the backup row
- `IFACE`, `INTERVAL`, `OUT`

Thresholds (CPU 80/95 %, RAM 85/95 %, temperature 70/80 °C, disks 80/90 %, backup older than 26/50 h…) are in `render()` in `www/index.html`.

**Cost:** fast readings use shell builtins only (no forks). Slower checks run on their own schedule: services and throttling every 15 s, disks/backup/clock every minute, Docker and `lbu` every 5 minutes, `apk` every hour.

## Changing the banner

The banner is plain text in two `<pre>` blocks in `www/index.html`: `.wide` (one line) and `.narrow` (stacked, for phones). Generate new text with any figlet tool using the **ANSI Shadow** font, and keep figlet's *fitting* (letters slid together until they touch). Placed at full width, some pairs leave a gap ("HEAL TH"). Then update the column count in the `h1 .wide` / `h1 .narrow` font-size rules.

The page embeds a ~8 KB subset of JetBrains Mono (ASCII, box drawing, blocks, braille and a few symbols), so it looks the same everywhere. If you add a character outside that set, add it to the subset (`pyftsubset`, see `font/`) and re-embed it.

## Preview without a server

```sh
python3 dev/preview.py      # http://127.0.0.1:8099/
```

Scenarios: `/?s=ok`, `/?s=warn`, `/?s=bad`, `/?s=stale` (collector stopped), `/?s=nossd` (disk not mounted, Docker down).

## Licence

MIT, see [LICENSE](LICENSE). The embedded font is JetBrains Mono, © The JetBrains Mono Project Authors, under the SIL Open Font License 1.1: see [font/OFL.txt](font/OFL.txt).
