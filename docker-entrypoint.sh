#!/usr/bin/env bash
#
# docker-entrypoint.sh
#
# Ensures the app runs as the UID/GID that owns your media folder on the host,
# so files written into ASSET_PATH have the right ownership and the app can
# read the existing Plex asset folders. PUID/PGID come from the environment
# (set in docker-compose.yml / .env). Defaults to 1000:1000 if unset.
#
# This is the standard pattern used by linuxserver.io-style media containers.

set -euo pipefail

PUID="${PUID:-1000}"
PGID="${PGID:-1000}"

# Create a group and user matching PUID/PGID if they do not already exist.
if ! getent group appgroup >/dev/null 2>&1; then
    groupadd -o -g "$PGID" appgroup
fi
if ! getent passwd appuser >/dev/null 2>&1; then
    useradd -o -u "$PUID" -g appgroup -M -s /usr/sbin/nologin appuser
fi

# Make sure the config directory is owned by the runtime user so config.json
# can be created/written. ASSET_PATH ownership is the host's responsibility
# (must already be owned by PUID:PGID), so we do not recursively chown it.
CONFIG_DIR="$(dirname "${CONFIG_PATH:-/config/config.json}")"
mkdir -p "$CONFIG_DIR"
chown -R "$PUID:$PGID" "$CONFIG_DIR" || true

echo "Starting Arya as UID=$PUID GID=$PGID"

# Drop privileges and exec the app (replacing PID 1).
exec gosu "$PUID:$PGID" "$@"
