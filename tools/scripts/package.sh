#!/usr/bin/env bash
# Builds release deployment package(s) of stadhouder_example and archives
# them under package/. Unlike the stadhouder library itself (which ships
# its common/service crate SOURCE for a consuming app to compile - see
# tools/scripts/stage-stadhouder.sh), this is the actual application: the
# archive is a ready-to-upload cPanel-style site tree, laid out exactly as
# site/ mirrors it locally (see tools/scripts/copy-to-site.sh) -
#   public_html/cgi-bin/stadhouder/client(.exe)  - the stadhouder library's
#                                                   pre-built CGI binary
#   public_html/{chat.html,index.html}           - the chat UI
#   stadhouder/bin/stadhouder-example(.exe)       - this app's service binary
#   stadhouder/cfg/                               - left empty; the deployer
#                                                    writes stadhouder.conf
#                                                    here (see README.md)
#
# Usage:
#   package.sh                 # build for the OS this runs on
#   package.sh --target-os OS  # build for OS (windows | linux), cross if needed
#   package.sh --all           # build for both windows and linux
#   ... --windows-msvc         # build the Windows target against MSVC instead
#                              #   of the default GNU/mingw (Windows host only)
#
# Output per target:
#   package/<os>/                                  - the marshalling folder
#   package/stadhouder_example_<os>_<ver>.<ext>    - archive of that folder's contents
#     windows -> stadhouder_example_windows_0_1_0.zip
#     linux   -> stadhouder_example_linux_0_1_0.tar.gz
#
# This app's own service binary is a RELEASE build, built the same way
# stadhouder's own package.sh builds `client`:
#   Linux target   -> musl static (native on Linux; cross from Windows via
#                     cargo-zigbuild).
#   Windows target -> GNU/mingw by default, on either host - a fully open
#                     toolchain (no Microsoft components or licence),
#                     self-contained via crt-static. Pass --windows-msvc to
#                     build against MSVC instead (Windows host only).
#
# The `client` CGI binary is NOT built here - it's pre-built by stadhouder's
# own package.sh. For each target OS this script fetches (or reuses an
# already-downloaded) stadhouder release archive for THAT os - independent
# of whatever tools/downloads/stadhouder/ currently has staged for local
# dev, which only ever matches the host OS (see stage-stadhouder.sh) - using
# the same STADHOUDER_VERSION/STADHOUDER_RELEASE_BASE config as
# fetch-stadhouder.sh (dev_env/stadhouder.conf).
#
# All required tools are checked up front - the script fails loudly, listing
# everything missing, before building.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
APP="$REPO_ROOT/app"
DOWNLOADS_DIR="$REPO_ROOT/tools/downloads"

die() { echo "ERROR: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

case "$(uname -s)" in
    Linux) HOST_OS=linux ;;
    MINGW* | MSYS* | CYGWIN*) HOST_OS=windows ;;
    *) die "unsupported host OS '$(uname -s)'" ;;
esac

# --- Parse args -------------------------------------------------------------
WINDOWS_TOOLCHAIN=gnu
MINGW_CC=""
TARGETS=()
targets_set=""
while [ $# -gt 0 ]; do
    case "$1" in
        --all) TARGETS=(linux windows); targets_set=1; shift ;;
        --target-os)
            case "${2:-}" in
                windows | linux) TARGETS=("$2"); targets_set=1; shift 2 ;;
                *) die "--target-os needs 'windows' or 'linux'" ;;
            esac
            ;;
        --windows-msvc) WINDOWS_TOOLCHAIN=msvc; shift ;;
        *) die "unknown argument '$1' (use --all, --target-os <os>, --windows-msvc, or no argument)" ;;
    esac
done
[ -n "$targets_set" ] || TARGETS=("$HOST_OS")

# --- stadhouder release config (same defaults/override as fetch-stadhouder.sh) ---
STADHOUDER_VERSION="0_1_0"
STADHOUDER_RELEASE_BASE="http://acer.patersonst:3000/ward/stadhouder/releases/download/${STADHOUDER_VERSION}/"
if [ -f "$REPO_ROOT/dev_env/stadhouder.conf" ]; then
    # shellcheck source=/dev/null
    source "$REPO_ROOT/dev_env/stadhouder.conf"
fi

# --- Per-target build/output details ----------------------------------------
win_triple() { [ "$WINDOWS_TOOLCHAIN" = msvc ] && echo x86_64-pc-windows-msvc || echo x86_64-pc-windows-gnu; }
bin_dir_for() {
    case "$1" in
        linux) echo "$APP/target/x86_64-unknown-linux-musl/release" ;;
        windows) echo "$APP/target/$(win_triple)/release" ;;
    esac
}
suffix_for() { [ "$1" = windows ] && echo ".exe" || echo ""; }
ext_for() { [ "$1" = windows ] && echo "zip" || echo "tar.gz"; }
stadhouder_archive_for() { [ "$1" = windows ] && echo "stadhouder_windows_${STADHOUDER_VERSION}.zip" || echo "stadhouder_linux_${STADHOUDER_VERSION}.tar.gz"; }

# --- Fail loudly up front if any required tool is missing -------------------
MISSING=()
need_cmd() { have "$1" || MISSING+=("$2"); }

# See stadhouder repo's own package.sh for why this checks the compiler's
# sysroot rather than asking rustup.
need_rust_target() {
    local sysroot
    sysroot=$(rustc --print sysroot 2>/dev/null)
    if [ -z "$sysroot" ] || [ ! -d "$sysroot/lib/rustlib/$1/lib" ]; then
        MISSING+=("rust std for target $1  (rustup target add $1, or your distro's rust-std package for it)")
    fi
}

need_cmd cargo "cargo  (install Rust: https://rustup.rs)"
need_cmd curl "curl  (fetches the per-target stadhouder client release)"

[ -d "$DOWNLOADS_DIR/stadhouder/src/common" ] || die "tools/downloads/stadhouder/src/ missing - run tools/scripts/fetch-stadhouder.sh && tools/scripts/stage-stadhouder.sh first (app/Cargo.toml depends on that source; it's identical for every target, so any host's staged copy will do)."

for t in "${TARGETS[@]}"; do
    if [ "$t" = linux ]; then
        need_rust_target x86_64-unknown-linux-musl
        if [ "$HOST_OS" != linux ]; then
            need_cmd cargo-zigbuild "cargo-zigbuild  (cargo install cargo-zigbuild)"
            need_cmd zig "zig  (https://ziglang.org/download - put it on PATH)"
        fi
    elif [ "$WINDOWS_TOOLCHAIN" = msvc ]; then
        [ "$HOST_OS" = windows ] || die "--windows-msvc needs a Windows host; on Linux only the default GNU Windows build is available. Drop --windows-msvc."
        need_rust_target x86_64-pc-windows-msvc
    else
        need_rust_target x86_64-pc-windows-gnu
        if have x86_64-w64-mingw32-gcc; then
            MINGW_CC=x86_64-w64-mingw32-gcc
        elif have gcc && gcc -dumpmachine 2>/dev/null | grep -q '^x86_64.*mingw'; then
            MINGW_CC=gcc
        else
            MISSING+=("an x86_64 mingw-w64 gcc  (Debian/Ubuntu: sudo apt install gcc-mingw-w64-x86-64; Windows: an x86_64 WinLibs/MSYS2 toolchain on PATH)")
        fi
    fi

    if [ "$(ext_for "$t")" = zip ]; then
        if [ "$HOST_OS" = windows ]; then
            need_cmd powershell.exe "powershell.exe  (built into Windows)"
            need_cmd cygpath "cygpath  (ships with Git for Windows)"
        else
            need_cmd zip "zip  (Debian/Ubuntu: sudo apt install zip)"
        fi
    else
        need_cmd tar "tar"
    fi
done

if [ ${#MISSING[@]} -gt 0 ]; then
    {
        echo "Cannot build the requested package(s) - missing tools:"
        printf '  - %s\n' "${MISSING[@]}"
    } >&2
    exit 1
fi

# --- Version (0.1.0 -> 0_1_0) -----------------------------------------------
VERSION=$(grep -m1 '^version = ' "$APP/Cargo.toml" | sed -E 's/^version = "([^"]+)".*/\1/')
[ -n "$VERSION" ] || die "couldn't read the version from app/Cargo.toml"
VERSION_US=${VERSION//./_}

echo "==> Packaging stadhouder_example $VERSION for: ${TARGETS[*]}  (host: $HOST_OS)"

# --- Build this app's service binary, per target -----------------------------
build_app_for() {
    local t="$1"
    echo "==> Building stadhouder-example for $t (release)"
    if [ "$t" = linux ]; then
        if [ "$HOST_OS" = linux ]; then
            (cd "$APP" && cargo build --release --target x86_64-unknown-linux-musl)
        else
            (cd "$APP" && cargo zigbuild --release --target x86_64-unknown-linux-musl)
        fi
    elif [ "$WINDOWS_TOOLCHAIN" = msvc ]; then
        (cd "$APP" && cargo build --release --target x86_64-pc-windows-msvc)
    else
        local mingw_bin
        mingw_bin="$(dirname "$(command -v "$MINGW_CC")")"
        (cd "$APP" \
            && PATH="$mingw_bin:$PATH" \
               CC_x86_64_pc_windows_gnu="$MINGW_CC" \
               CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER="$MINGW_CC" \
               RUSTFLAGS="-C target-feature=+crt-static" \
               cargo build --release --target x86_64-pc-windows-gnu)
    fi
}

# --- Fetch (or reuse) the pre-built stadhouder client binary, per target -----
fetch_client_bin_for() {
    local t="$1"
    local suffix; suffix="$(suffix_for "$t")"
    local archive; archive="$(stadhouder_archive_for "$t")"
    local archive_path="$DOWNLOADS_DIR/$archive"
    local extract_dir="$DOWNLOADS_DIR/client-$t"

    if [ ! -f "$archive_path" ]; then
        local url="${STADHOUDER_RELEASE_BASE%/}/$archive"
        echo "==> Fetching $url" >&2
        mkdir -p "$DOWNLOADS_DIR"
        curl -fL "$url" -o "$archive_path" || die "download of $archive failed - build/publish it first (in the stadhouder repo: tools/scripts/package.sh --target-os $t), or point dev_env/stadhouder.conf's STADHOUDER_RELEASE_BASE at it"
    else
        echo "==> Reusing already-downloaded tools/downloads/$archive" >&2
    fi

    echo "==> Extracting $t client binary from $archive" >&2
    rm -rf "$extract_dir"
    mkdir -p "$extract_dir"
    case "$archive" in
        *.tar.gz)
            tar -xzf "$archive_path" -C "$extract_dir"
            ;;
        *.zip)
            if have unzip; then
                # unzip exits 1 (not 0) on a mere warning, e.g. the
                # backslash-path-separator notice for zips built via
                # PowerShell's Compress-Archive - extraction itself still
                # succeeds, so only treat exit codes above 1 as a real
                # failure (same tolerance as stage-stadhouder.sh).
                status=0
                unzip -qo "$archive_path" -d "$extract_dir" || status=$?
                [ "$status" -le 1 ] || die "unzip failed extracting $archive (exit $status)"
            else
                powershell.exe -NoProfile -Command \
                    "Expand-Archive -Path '$(cygpath -w "$archive_path")' -DestinationPath '$(cygpath -w "$extract_dir")' -Force" \
                    || die "Expand-Archive failed extracting $archive"
            fi
            ;;
    esac
    local client_bin="$extract_dir/bin/client$suffix"
    [ -f "$client_bin" ] || die "extracted $archive but found no bin/client$suffix in it - not a stadhouder release archive for $t?"
    echo "$client_bin"
}

# --- Marshal + archive, per target -------------------------------------------
marshal_and_archive() {
    local t="$1"
    local pkg_dir="$REPO_ROOT/package/$t"
    local archive="$REPO_ROOT/package/stadhouder_example_${t}_${VERSION_US}.$(ext_for "$t")"
    local bin_dir suffix
    bin_dir="$(bin_dir_for "$t")"
    suffix="$(suffix_for "$t")"

    echo "==> Marshalling into $pkg_dir"
    rm -rf "$pkg_dir"
    mkdir -p "$pkg_dir/public_html/cgi-bin/stadhouder" "$pkg_dir/stadhouder/bin" "$pkg_dir/stadhouder/cfg"

    local client_bin
    client_bin="$(fetch_client_bin_for "$t")"
    cp "$client_bin" "$pkg_dir/public_html/cgi-bin/stadhouder/"

    local app_src="$bin_dir/stadhouder-example$suffix"
    [ -f "$app_src" ] || die "missing release binary '$app_src' - did the app build for $t succeed?"
    cp "$app_src" "$pkg_dir/stadhouder/bin/"

    cp "$REPO_ROOT/site-assets/chat.html" "$pkg_dir/public_html/chat.html"
    cp "$REPO_ROOT/site-assets/chat.html" "$pkg_dir/public_html/index.html"
    # stadhouder/cfg/ stays empty - the deployer writes stadhouder.conf here
    # (see README.md); a missing config file is also valid.

    echo "==> Creating $archive"
    rm -f "$archive"
    if [ "$(ext_for "$t")" = tar.gz ]; then
        tar -czf "$archive" -C "$pkg_dir" .
    elif [ "$HOST_OS" = windows ]; then
        powershell.exe -NoProfile -Command \
            "Compress-Archive -Path '$(cygpath -w "$pkg_dir")\\*' -DestinationPath '$(cygpath -w "$archive")' -Force" \
            || die "Compress-Archive failed"
    else
        (cd "$pkg_dir" && zip -qr "$archive" .)
    fi
    echo "==> Done: $archive"
}

for t in "${TARGETS[@]}"; do
    build_app_for "$t"
    marshal_and_archive "$t"
done
