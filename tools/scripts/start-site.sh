#!/usr/bin/env bash
# Build (if needed) and start cgi-fileserver, serving
# stadhouder_example/site/public_html. Also starts cron-sim - the
# harness's stand-in for cron - which fires the staged app executable
# (stadhouder/bin/) every SIMULATED minute, the way a real cron line fires
# a deployed application's service program every real minute. Override
# bind address/port with the ADDR / PORT env vars.
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$SCRIPT_DIR/../.."
FILESERVER_DIR="$REPO_ROOT/tools/cgi-fileserver"
CRON_SIM_DIR="$REPO_ROOT/tools/cron-sim"
SITE_ROOT="$REPO_ROOT/site"
SITE_DIR="$SITE_ROOT/public_html"

ADDR="${ADDR:-127.0.0.1}"
PORT="${PORT:-8080}"

mkdir -p "$SITE_DIR/cgi-bin/stadhouder"

# Mirrors the deployed layout: stadhouder/cfg/ (instance config),
# stadhouder/state/ (file-based runtime state - stadhouder has no database)
# and stadhouder/bin/ (the cron-initiated app executable) live outside the
# web root, siblings of public_html/ (anything under the web root is
# directly downloadable over plain HTTP). Never wiped - a developer's local
# config and state survive restarts.
mkdir -p "$SITE_ROOT/stadhouder/cfg" "$SITE_ROOT/stadhouder/state" "$SITE_ROOT/stadhouder/bin"

(cd "$FILESERVER_DIR" && cargo build 2>&1 | tail -5)
(cd "$CRON_SIM_DIR" && cargo build 2>&1 | tail -5)

APP_BIN=""
for candidate in "$SITE_ROOT/stadhouder/bin/stadhouder-example" "$SITE_ROOT/stadhouder/bin/stadhouder-example.exe"; do
    [ -f "$candidate" ] && APP_BIN="$candidate"
done
if [ -z "$APP_BIN" ]; then
    echo "start-site.sh: no app executable staged yet in stadhouder/bin/ - cron-sim will keep retrying until copy-to-site.sh stages one" >&2
    APP_BIN="$SITE_ROOT/stadhouder/bin/stadhouder-example"
fi

"$CRON_SIM_DIR/target/debug/cron-sim" \
    --exe "$APP_BIN" \
    --document-root "$SITE_DIR" \
    > "$SITE_ROOT/cron-sim.log" 2>&1 &

echo "==> Chat app: http://$ADDR:$PORT/"
exec "$FILESERVER_DIR/target/debug/fileserver" --dir "$SITE_DIR" --addr "$ADDR" --port "$PORT"
