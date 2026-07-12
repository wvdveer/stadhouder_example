#!/usr/bin/env bash
# Builds the dev-only tools this app's local site needs - not part of the
# app itself.
#   - cgi-fileserver: used by start-site.sh to serve/execute CGI binaries
#     locally.
#   - cron-sim: used by start-site.sh, fires the staged app executable
#     every simulated minute, standing in for a real cron line.
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$SCRIPT_DIR/../.."

echo "==> Building tools/cgi-fileserver"
cd "$REPO_ROOT/tools/cgi-fileserver"
cargo build

echo "==> Building tools/cron-sim"
cd "$REPO_ROOT/tools/cron-sim"
cargo build

echo "==> Tools build complete"
