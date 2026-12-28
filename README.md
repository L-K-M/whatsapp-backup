# WhatsApp Backup

> [!IMPORTANT]
> LLM disclosure: This codebase was written with substantial help from large language models: AI coding agents working from the [`AGENTS.md`](AGENTS.md) brief in this repo.

Dockerized WhatsApp backup service built around [`openclaw/wacli`](https://github.com/openclaw/wacli). It exposes a local web UI for QR login, sync status, browsing, and searching backed-up messages.

> [!CAUTION]
> Do not expose this service directly to the Internet. It does not implement any authentication or security measures, and the WhatsApp session it manages has access to all your messages and media. Use it only on a trusted local network or behind a secure VPN.

![Screenshot of the web UI](./screenshot.png)

> [!IMPORTANT]
> LLM Disclosure: This project was developed with the assistance of large language models (AI coding tools).

## What It Does

- Runs in Docker with persistent storage for the visible text archive and private `wacli` state.
- Shows the WhatsApp QR login flow in the web UI.
- Keeps `wacli sync --follow --download-media` supervised after login.
- Uses conservative reconnect behavior: `wacli` handles reconnects internally, and the wrapper backs off before starting a new sync process after failures.
- Can send a one-shot SMTP email when a previously working WhatsApp connection fails.
- Exports synced messages into plain-text `.txt` files under `DATA_PATH/archive/messages` using atomic writes.
- Uses `wacli`'s local SQLite store only as an ingestion cache; already exported text files remain readable independently.
- Allows browsing chats, searching messages, and opening downloaded image/media files from the web UI.

## Quick Start

1. Copy the environment defaults:

```bash
cp .env.example .env
```

2. Choose one deployment method.

On TrueNAS, name the custom app `whatsapp-backup` and set its Compose
`include` to the absolute path of this checkout's `docker-compose.yml`.
Add `COMPOSE_PROJECT_NAME=ix-whatsapp-backup` to this checkout's `.env`
and manage starts and stops through Apps. The updater checks the include
path, builds the image, and asks TrueNAS to recreate the app. Running
another Compose project creates separate session and media volumes.
If you already have two projects, back up both sets of volumes and the
archive before switching. Changing the project name alone does not migrate data.

For standalone Docker Compose, build and start the service with this command.

```bash
docker compose up -d --build
```

Update:

```bash
sudo ./update.sh
```

Manual equivalent for standalone Docker Compose installations:

```bash
docker compose down
docker compose build --no-cache
docker compose up -d
```

3. Open the UI:

```text
http://<your-host-ip>:64009
```

4. Click **Start Login** and scan the QR code with WhatsApp under **Linked Devices**.

## Data Layout

The Compose file bind-mounts `DATA_PATH` to `/host-data` and writes plain-text records under `/host-data/archive`. Mounting the base directory keeps first startup reliable on fresh installs because the app can create the archive subdirectory itself. The `wacli` session store uses a Docker named volume because `wacli` requires Unix `chmod` support, which some host bind mounts do not provide.

- `/data/wacli`: `wacli` session, local message cache, and downloaded media in the `wacli-store` Docker volume.
- `/data/wacli/media`: downloaded media files managed by `wacli`.
- `/host-data/archive/messages`: plain-text backup records, one file per message, visible on the host as `DATA_PATH/archive/messages`.
- `/data/state`: app notification state in the `app-state` Docker volume.

Each message file contains headers for chat, sender, timestamp, media metadata, and the text body.

## Configuration

Key `.env` values:

- `WEB_PORT`: host port for the UI/API. Default: `64009`.
- `DATA_PATH`: host base directory for plain-text archive output. Default: `./data`; records are written under `./data/archive/messages`.
- `AUTO_SYNC`: keep sync running automatically after auth. Default: `1`.
- `EXPORT_INTERVAL_SECONDS`: interval for exporting `wacli` messages to text files. Default: `60`.
- `SYNC_MAX_RECONNECT`: how long one `wacli sync --follow` process may try reconnecting before exiting. Default: `30m`.
- `SYNC_RESTART_MIN_SECONDS`: minimum wait before restarting `wacli sync` after an unexpected exit. Default: `300`.
- `SYNC_RESTART_MAX_SECONDS`: maximum exponential backoff wait before restarting `wacli sync`. Default: `3600`.
- `SYNC_STABLE_SECONDS`: running sync duration required before the app treats the connection as restored and resets alert/backoff state. Default: `300`.
- `SYNC_RECONNECT_LOOP_PAIRS`: number of repeated `Disconnected.` / `Reconnecting...` pairs that indicate a stuck sync session. Default: `3`.
- `SYNC_EXPIRED_SESSION_RETRY_SECONDS`: delay before one final retry after a stuck reconnect loop. Default: `10800` (3 hours).
- `AUTH_STATUS_ERROR_THRESHOLD`: consecutive failed authentication checks before they count as an outage. A single transient check error does not alert; a definitive "not authenticated" result still alerts immediately. Default: `4`.
- `WACLI_REPO` / `WACLI_REF`: source used to build `wacli` into the image.

The default build pins an upstream revision with WAL and immediate transactions for the session database. Each build tests concurrent reads and writes, including an existing session database. If an older .env sets `WACLI_REF=main`, remove that line to use the tested revision.

Authentication checks use `wacli --read-only auth status` to avoid competing with sync writes. Each build tests this with the compiled CLI while a session write remains open.

## SMTP Alerts

Set these values in `.env` to receive an email when a previously restored WhatsApp connection fails:

- `SMTP_HOST`: SMTP server hostname.
- `SMTP_PORT`: SMTP server port. Default: `587`.
- `SMTP_USERNAME`: SMTP username, if required.
- `SMTP_PASSWORD`: SMTP password, if required.
- `SMTP_FROM`: sender address.
- `SMTP_TO`: recipient address.
- `SMTP_USE_TLS`: use STARTTLS. Default: `1`.
- `SMTP_USE_SSL`: use implicit TLS/SMTPS. Default: `0`.
- `SMTP_SUBJECT_PREFIX`: email subject prefix. Default: `[WhatsApp Backup]`.

Alerts are deliberately one-shot per outage. After the app sends or attempts an outage email, it will not send another email until the connection has been restored for `SYNC_STABLE_SECONDS` and then fails again.

## WhatsApp Safety

The wrapper avoids tight reconnect loops:

- It runs a single `wacli sync --follow --download-media` process at a time.
- It lets that process handle reconnects internally with `--max-reconnect` instead of spawning repeated new sessions.
- If `wacli` repeatedly logs `Disconnected.` followed by `Reconnecting...` without reaching `Connected.`, the wrapper stops that process, waits `SYNC_EXPIRED_SESSION_RETRY_SECONDS`, and tries once more.
- If the delayed retry also fails, the wrapper stops retrying, runs `wacli auth logout`, and sends the one-shot outage email so the user knows to log in again.
- If `wacli sync` exits unexpectedly, the wrapper waits at least `SYNC_RESTART_MIN_SECONDS` before starting it again, then exponentially backs off up to `SYNC_RESTART_MAX_SECONDS`.
- Manual QR login only runs when you click **Start Login** in the UI.

## Local UI Development

The UI uses the published `@lkmc/system7-ui` npm package.

```bash
npm install --prefix ui
npm --prefix ui run dev
```

Run the Flask backend separately if you want live API data:

```bash
DATA_DIR=./data WACLI_STORE_DIR=./data/wacli ARCHIVE_DIR=./data/archive WACLI_BIN=/path/to/wacli python app/app.py
```

## Notes

- WhatsApp Web history sync is best-effort. The primary phone may need to be online for older history to arrive.
- Downloaded media availability depends on WhatsApp media metadata and `wacli` being authenticated.
- The browser/search API reads the plain-text archive files, not `wacli.db`.

## License

whatsapp-backup's own code is released under the [Unlicense](LICENSE). The
Docker image adds third-party software that keeps its own licenses:
`wacli` (MIT License), built with Go, the Go standard library and Go
modules, among them whatsmeow (MPL-2.0) and libsignal (GPL-3.0-only); the
web UI's Svelte, markdown-it and other npm packages, and the Sysfont and
Geneva 9.1 fonts (SIL Open Font License 1.1); Flask and its Python
dependencies; and tini. Because `wacli` links libsignal, the `wacli` binary
is distributed under GPL-3.0-only as a combined work; the source pointers
for it and its modules are in `Third-Party-Notices.txt`. The additional
SQLite tests in `patches/wacli/` run only during the build.

The notices ship in the image in `/usr/share/doc/whatsapp-backup/`:
`Third-Party-Notices.txt` for `wacli`, its Go modules and the web UI, and
`OS-Packages.txt` for the system packages, with their exact source versions.
The web UI also serves its own notices at `/Third-Party-Notices.txt`. Flask
and the other Python packages keep their license files in their
`.dist-info` directories, and CPython's license is in
`/usr/local/lib/python3.*/LICENSE.txt`. System packages from the base image
keep their notices in `/usr/share/doc/*/copyright`.
