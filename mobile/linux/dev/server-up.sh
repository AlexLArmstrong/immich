#!/usr/bin/env bash
# Starts a throwaway Immich server on http://localhost:2283 for testing the Linux app.
# Run on the host (not inside a toolbox): needs docker or podman with compose.
#
#   ./server-up.sh          start (first run creates ~/immich-dev-server and an admin user)
#   ./server-up.sh down     stop
#   ./server-up.sh reset    stop and delete all data
set -euo pipefail

REPO=$(cd "$(dirname "$0")/../../.." && pwd)
DIR=${IMMICH_DEV_DIR:-$HOME/immich-dev-server}
ADMIN_EMAIL=${IMMICH_ADMIN_EMAIL:-admin@example.com}
ADMIN_PASSWORD=${IMMICH_ADMIN_PASSWORD:-admin}

if command -v podman >/dev/null && podman compose version >/dev/null 2>&1; then
  COMPOSE=(podman compose)
elif command -v docker >/dev/null && docker compose version >/dev/null 2>&1; then
  COMPOSE=(docker compose)
else
  echo "Needs 'docker compose' or 'podman compose' (sudo dnf install podman-compose)." >&2
  exit 1
fi

compose() { (cd "$DIR" && "${COMPOSE[@]}" "$@"); }

case "${1:-up}" in
  down)
    compose down
    exit 0
    ;;
  reset)
    compose down -v || true
    # Postgres writes its files as another user; podman unshare can delete them without sudo.
    if command -v podman >/dev/null; then podman unshare rm -rf "$DIR"; else sudo rm -rf "$DIR"; fi
    echo "Deleted $DIR"
    exit 0
    ;;
esac

if [ ! -f "$DIR/.env" ]; then
  mkdir -p "$DIR"
  # :z relabels the bind mounts for SELinux (Fedora enforces it), otherwise Postgres can't write and crash loops.
  sed -E 's#^(\s+- (\$\{UPLOAD_LOCATION\}|\./cache|\$\{DB_DATA_LOCATION\}):(/[a-z/]+))$#\1:z#' \
    "$REPO/docker/docker-compose.yml" > "$DIR/docker-compose.yml"
  sed "s/^DB_PASSWORD=.*/DB_PASSWORD=$(head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')/" \
    "$REPO/docker/example.env" > "$DIR/.env"
  echo "Created $DIR"
fi

compose up -d

echo -n "Waiting for the server"
until curl -fsS http://localhost:2283/api/server/ping >/dev/null 2>&1; do
  echo -n .
  sleep 2
done
echo " up."

# Creates the admin on a fresh server; on an existing one it answers 400 and changes nothing.
status=$(curl -s -o /dev/null -w '%{http_code}' -X POST http://localhost:2283/api/auth/admin-sign-up \
  -H 'Content-Type: application/json' \
  -d "{\"email\":\"$ADMIN_EMAIL\",\"password\":\"$ADMIN_PASSWORD\",\"name\":\"Admin\"}")
if [ "$status" = 201 ]; then
  echo "Admin created: $ADMIN_EMAIL / $ADMIN_PASSWORD"
fi

echo "Immich is at http://localhost:2283 (version: $(curl -s http://localhost:2283/api/server/version))"
