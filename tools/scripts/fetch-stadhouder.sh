#!/usr/bin/env bash
# Downloads the stadhouder release archive for this host OS into
# tools/downloads/ (gitignored). Unlike KeyScarf (which ships ready-to-run
# binaries this app never compiles), an application built on stadhouder
# compiles the `common`/`service` crate SOURCE into its own service
# program - Rust has no stable ABI for shipping those pre-built. So the
# "release" is that source plus a pre-built `client` CGI binary for this
# host OS - see tools/scripts/package.sh in the stadhouder repo itself.
#
# The release location defaults to stadhouder's own release location,
# which may not be published yet. A developer working against a local
# stadhouder checkout should point this at it instead, via
# dev_env/stadhouder.conf (gitignored; see dev_env/stadhouder.conf.example):
#   STADHOUDER_RELEASE_BASE=file:///C:/projects/rust/stadhouder/package/
# Both http(s):// and file:// URLs work - curl handles either.
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$SCRIPT_DIR/../.."
DOWNLOADS_DIR="$REPO_ROOT/tools/downloads"

# Defaults - override in dev_env/stadhouder.conf, which is sourced after.
STADHOUDER_VERSION="0_1_0"
STADHOUDER_RELEASE_BASE="http://acer.patersonst:3000/ward/stadhouder/releases/download/${STADHOUDER_VERSION}/"

if [ -f "$REPO_ROOT/dev_env/stadhouder.conf" ]; then
    # shellcheck source=/dev/null
    source "$REPO_ROOT/dev_env/stadhouder.conf"
fi

case "$(uname -s)" in
    Linux) ARCHIVE="stadhouder_linux_${STADHOUDER_VERSION}.tar.gz" ;;
    MINGW* | MSYS* | CYGWIN*) ARCHIVE="stadhouder_windows_${STADHOUDER_VERSION}.zip" ;;
    *) echo "fetch-stadhouder.sh: unsupported host OS '$(uname -s)'" >&2; exit 1 ;;
esac

mkdir -p "$DOWNLOADS_DIR"
URL="${STADHOUDER_RELEASE_BASE%/}/$ARCHIVE"

echo "==> Fetching $URL"
if ! curl -fL "$URL" -o "$DOWNLOADS_DIR/$ARCHIVE"; then
    echo "fetch-stadhouder.sh: download failed." >&2
    echo "    If stadhouder has no published release yet, build one locally:" >&2
    echo "      (in the stadhouder checkout) tools/scripts/package.sh --all" >&2
    echo "    then point dev_env/stadhouder.conf's STADHOUDER_RELEASE_BASE at" >&2
    echo "    a file:///.../stadhouder/package/ URL - see" >&2
    echo "    dev_env/stadhouder.conf.example." >&2
    exit 1
fi
echo "==> Saved tools/downloads/$ARCHIVE"
echo "    Next: tools/scripts/stage-stadhouder.sh to unpack it"
