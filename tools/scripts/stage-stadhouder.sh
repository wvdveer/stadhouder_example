#!/usr/bin/env bash
# Unpacks the stadhouder release archive fetched by fetch-stadhouder.sh
# into tools/downloads/stadhouder/ - app/Cargo.toml (and tools/cron-sim's)
# path-depend on tools/downloads/stadhouder/src/{common,service}. Safe to
# re-run: it replaces the unpacked copy each time.
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$SCRIPT_DIR/../.."
DOWNLOADS_DIR="$REPO_ROOT/tools/downloads"
UNPACK_DIR="$DOWNLOADS_DIR/stadhouder"

# Same default/override dance as fetch-stadhouder.sh, so the two scripts
# always agree on which archive is in play.
STADHOUDER_VERSION="0_1_0"
if [ -f "$REPO_ROOT/dev_env/stadhouder.conf" ]; then
    # shellcheck source=/dev/null
    source "$REPO_ROOT/dev_env/stadhouder.conf"
fi

case "$(uname -s)" in
    Linux) ARCHIVE="stadhouder_linux_${STADHOUDER_VERSION}.tar.gz" ;;
    MINGW* | MSYS* | CYGWIN*) ARCHIVE="stadhouder_windows_${STADHOUDER_VERSION}.zip" ;;
    *) echo "stage-stadhouder.sh: unsupported host OS '$(uname -s)'" >&2; exit 1 ;;
esac

ARCHIVE_PATH="$DOWNLOADS_DIR/$ARCHIVE"
if [ ! -f "$ARCHIVE_PATH" ]; then
    echo "stage-stadhouder.sh: $ARCHIVE_PATH not found - run tools/scripts/fetch-stadhouder.sh first" >&2
    exit 1
fi

echo "==> Unpacking $ARCHIVE into tools/downloads/stadhouder/"
rm -rf "$UNPACK_DIR"
mkdir -p "$UNPACK_DIR"
case "$ARCHIVE" in
    *.tar.gz)
        tar -xzf "$ARCHIVE_PATH" -C "$UNPACK_DIR"
        ;;
    *.zip)
        if command -v unzip >/dev/null 2>&1; then
            # unzip exits 1 (not 0) on a mere warning, e.g. the
            # backslash-path-separator notice it prints for zips built via
            # PowerShell's Compress-Archive (package.sh's fallback when no
            # `zip` binary is available) - extraction itself still
            # succeeds, so only treat exit codes above 1 as a real failure.
            status=0
            unzip -qo "$ARCHIVE_PATH" -d "$UNPACK_DIR" || status=$?
            if [ "$status" -gt 1 ]; then
                echo "stage-stadhouder.sh: unzip failed (exit $status)" >&2
                exit 1
            fi
        else
            # Git Bash ships no unzip; fall back to Windows PowerShell.
            powershell.exe -NoProfile -Command \
                "Expand-Archive -Path '$(cygpath -w "$ARCHIVE_PATH")' -DestinationPath '$(cygpath -w "$UNPACK_DIR")' -Force" \
                || { echo "stage-stadhouder.sh: Expand-Archive failed" >&2; exit 1; }
        fi
        ;;
esac

for dir in src bin; do
    if [ ! -d "$UNPACK_DIR/$dir" ]; then
        echo "stage-stadhouder.sh: archive has no $dir/ folder - not a stadhouder release package?" >&2
        exit 1
    fi
done

echo "==> stadhouder staged at tools/downloads/stadhouder/"
echo "    app/ and tools/cron-sim/ path-depend on its src/{common,service}."
echo "    The pre-built client CGI binary is at tools/downloads/stadhouder/bin/ -"
echo "    tools/scripts/copy-to-site.sh stages it into the site."
