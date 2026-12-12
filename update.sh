#!/usr/bin/env bash
# update.sh - sync the latest app code, rebuild the image, and restart.
#
# The Dockerfile clones upstream wacli from the WACLI_REF *branch* at build
# time, so a plain `docker compose build` would reuse the cached layer and
# keep the old wacli build. `--no-cache` is therefore required on every
# update. `--pull` covers the other stale layer: it refetches the FROM base
# image, which `--no-cache` alone leaves cached forever.
#
# Usage: sudo ./update.sh
set -euo pipefail

cd "$(dirname "$0")"

# When started via sudo, run git as the invoking user so the working tree
# keeps its ownership and git's dubious-ownership checks stay satisfied.
run_git() {
  if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ]; then
    sudo -u "$SUDO_USER" -H git "$@"
    return
  fi
  git "$@"
}

if [ ! -f .env ]; then
  echo "error: .env not found - run 'cp .env.example .env' and adjust it first" >&2
  exit 1
fi

# TrueNAS includes this file in its own Compose project. Running a second
# project here would create empty volumes even with the same Compose file.
truenas_app=false
if command -v midclt >/dev/null; then
  count=$(midclt call app.query '[["id","=","whatsapp-backup"]]' '{"count":true}')
  case "$count" in
    0) ;;
    1)
      if ! midclt call app.config whatsapp-backup |
        jq -e --arg path "$PWD/docker-compose.yml" '.include == [$path]' >/dev/null; then
        echo "Cannot verify the TrueNAS app uses this checkout. Check its Compose include path." >&2
        exit 1
      fi
      truenas_app=true
      ;;
    *)
      echo "Cannot determine who manages WhatsApp Backup. Check TrueNAS Apps." >&2
      exit 1
      ;;
  esac
fi

run_git fetch origin main

# Local modifications or unpushed local commits would be lost by the reset.
# This is a deployment checkout that tracks upstream, so save the full delta
# to a patch and reset to origin/main. Untracked files (.env, data/) are not
# touched.
if ! run_git diff --quiet origin/main; then
  backup="local-changes-$(date +%Y%m%d-%H%M%S).patch"
  run_git diff origin/main >"$backup"
  # Under sudo the redirect runs as root; keep the patch owned by the
  # invoking user so they can read and delete it without sudo.
  if [ -n "${SUDO_USER:-}" ]; then
    chown "$SUDO_USER" "$backup"
  fi
  echo "Saved local modifications to $backup"
fi
run_git reset --hard origin/main

# Build before stopping the old stack: on build failure the running service
# stays up, and downtime is limited to the container recreation.
if "$truenas_app"; then
  echo "Updating WhatsApp Backup through TrueNAS Apps." >&2
  docker compose -p ix-whatsapp-backup build --no-cache --pull
  # app.start recreates the app even when it is already running.
  midclt call -j app.start whatsapp-backup
else
  docker compose build --no-cache --pull
  docker compose down
  docker compose up -d
fi

# Parse instead of sourcing .env (arbitrary shell); sudo scrubs the env.
web_port="$(sed -n 's/^WEB_PORT=//p' .env | tail -n1 | tr -d "\"'")"
echo "Updated and restarted. UI: http://<your-host-ip>:${web_port:-64009}"
