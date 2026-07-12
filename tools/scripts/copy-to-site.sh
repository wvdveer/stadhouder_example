#!/usr/bin/env bash
# Stages this app's own service binary plus the pre-built stadhouder
# client CGI binary (from the unpacked release - see stage-stadhouder.sh)
# into their deployed spots in site/, and stages the chat page as the
# site's landing page.
#
# Usage: copy-to-site.sh <app binary>
#   e.g. copy-to-site.sh app/target/debug/stadhouder-example.exe
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$SCRIPT_DIR/../.."
SITE_ROOT="$REPO_ROOT/site"
SITE_CGI_BIN="$SITE_ROOT/public_html/cgi-bin/stadhouder"
SERVICE_BIN_DIR="$SITE_ROOT/stadhouder/bin"
STADHOUDER_BIN_DIR="$REPO_ROOT/tools/downloads/stadhouder/bin"

if [ $# -lt 1 ]; then
    echo "Usage: copy-to-site.sh <app binary>" >&2
    echo "Example: copy-to-site.sh app/target/debug/stadhouder-example.exe" >&2
    exit 1
fi
APP_BIN="$1"
if [ ! -f "$APP_BIN" ]; then
    echo "copy-to-site.sh: '$APP_BIN' not found - build the app first (cd app && cargo build)" >&2
    exit 1
fi

CLIENT_BIN=""
for candidate in "$STADHOUDER_BIN_DIR/client" "$STADHOUDER_BIN_DIR/client.exe"; do
    [ -f "$candidate" ] && CLIENT_BIN="$candidate"
done
if [ -z "$CLIENT_BIN" ]; then
    echo "copy-to-site.sh: no client CGI binary found in tools/downloads/stadhouder/bin/ - run tools/scripts/stage-stadhouder.sh first" >&2
    exit 1
fi

mkdir -p "$SITE_CGI_BIN" "$SERVICE_BIN_DIR" "$SITE_ROOT/public_html"

rm -f "$SITE_CGI_BIN"/client "$SITE_CGI_BIN"/client.exe
cp "$CLIENT_BIN" "$SITE_CGI_BIN/"
echo "==> Copied $(basename "$CLIENT_BIN") -> site/public_html/cgi-bin/stadhouder/"

rm -f "$SERVICE_BIN_DIR"/stadhouder-example "$SERVICE_BIN_DIR"/stadhouder-example.exe
cp "$APP_BIN" "$SERVICE_BIN_DIR/"
echo "==> Copied $(basename "$APP_BIN") -> site/stadhouder/bin/"

cp "$REPO_ROOT/site-assets/chat.html" "$SITE_ROOT/public_html/chat.html"
cp "$REPO_ROOT/site-assets/chat.html" "$SITE_ROOT/public_html/index.html"
echo "==> Staged chat.html (and as index.html, the site's landing page) -> site/public_html/"
