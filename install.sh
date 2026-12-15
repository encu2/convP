#!/usr/bin/env bash
set -euo pipefail

# convP installer — Pure Zig PDF-to-PNG Converter
# Supports local repository builds and one-line remote installation:
#   curl -fsSL https://raw.githubusercontent.com/encu2/convP/main/install.sh | bash

REPO_URL="${CONVP_REPO_URL:-https://github.com/encu2/convP.git}"
BRANCH="${CONVP_BRANCH:-main}"
REQUIRED_ZIG_VERSION="0.17.1"
OPTIMIZE="fast"
PREFIX=""
RUN_TESTS=0
AUTO_ZIG=1
UNINSTALL=0

# Official Zig 0.17.1 SHA-256 checksums (from https://ziglang.org/download/index.json)
ZIG_SHA256_x86_64_linux="3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a"
ZIG_SHA256_aarch64_linux="a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795"
ZIG_SHA256_x86_64_macos="9af07b20319fbd0c92ee46ad23e81d6a782b1aaea2cfb8dcbff35f1d2c7ddbb7"
ZIG_SHA256_aarch64_macos="75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d"

info()  { printf '[convP] %s\n' "$*" >&2; }
warn()  { printf '[convP] Warning: %s\n' "$*" >&2; }
error() { printf '[convP] Error: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
convP installer

Usage:
  ./install.sh [options]
  curl -fsSL https://raw.githubusercontent.com/encu2/convP/main/install.sh | bash -s -- [options]

Options:
  --prefix <dir>      Install prefix (binary placed in <dir>/bin/convP).
                      Default: /usr/local (if writable/root) or $HOME/.local
  --optimize <mode>   Zig optimization mode: fast (default), safe, small, debug
                      (legacy names ReleaseFast/ReleaseSafe/ReleaseSmall/Debug also accepted)
  --test              Run the full unit test suite before installing
  --branch <ref>      Git branch or tag to clone during remote install (default: main)
  --repo <url>        Override Git repository URL (default: https://github.com/encu2/convP.git)
  --no-auto-zig       Do not download a temporary Zig 0.17.1 toolchain if system Zig is missing
  --uninstall         Remove convP from <prefix>/bin/convP
  -h, --help          Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --prefix)
            [ "$#" -ge 2 ] || error "--prefix requires a directory argument"
            PREFIX="$2"
            shift 2
            ;;
        --optimize)
            [ "$#" -ge 2 ] || error "--optimize requires a mode argument"
            OPTIMIZE="$2"
            shift 2
            ;;
        --test)
            RUN_TESTS=1
            shift
            ;;
        --branch)
            [ "$#" -ge 2 ] || error "--branch requires a branch/tag argument"
            BRANCH="$2"
            shift 2
            ;;
        --repo)
            [ "$#" -ge 2 ] || error "--repo requires a URL argument"
            REPO_URL="$2"
            shift 2
            ;;
        --no-auto-zig)
            AUTO_ZIG=0
            shift
            ;;
        --uninstall)
            UNINSTALL=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            error "Unknown option: $1 (use --help for usage)"
            ;;
    esac
done

case "$OPTIMIZE" in
    fast|safe|small|debug) ;;
    ReleaseFast)  OPTIMIZE="fast" ;;
    ReleaseSafe)  OPTIMIZE="safe" ;;
    ReleaseSmall) OPTIMIZE="small" ;;
    Debug)        OPTIMIZE="debug" ;;
    *) error "Invalid --optimize mode '$OPTIMIZE'. Expected fast, safe, small, or debug (legacy ReleaseFast, ReleaseSafe, ReleaseSmall, Debug also accepted)." ;;
esac

# Resolve default install prefix
if [ -z "$PREFIX" ]; then
    if [ "$(id -u)" -eq 0 ] || [ -w "/usr/local/bin" ]; then
        PREFIX="/usr/local"
    else
        PREFIX="${HOME}/.local"
    fi
fi
BIN_DIR="${PREFIX%/}/bin"
TARGET_BIN="${BIN_DIR}/convP"

if [ "$UNINSTALL" -eq 1 ]; then
    if [ -e "$TARGET_BIN" ]; then
        rm -f "$TARGET_BIN"
        info "Uninstalled ${TARGET_BIN}"
    else
        info "Nothing to uninstall (${TARGET_BIN} not found)"
    fi
    exit 0
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/convP-install.XXXXXX")"
cleanup() {
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# Compare semantic versions: returns 0 if $1 >= $2
# Rejects non-numeric versions and treats pre-release suffixes (e.g. 0.17.1-dev.1)
# as strictly older than the matching release (0.17.1).
version_ge() {
    local raw1="$1"
    local raw2="$2"
    local no_meta1="${raw1%%+*}"
    local no_meta2="${raw2%%+*}"
    local core1="${no_meta1%%-*}"
    local core2="${no_meta2%%-*}"
    local pre1="" pre2=""
    if [ "$core1" != "$no_meta1" ]; then pre1="${no_meta1#*-}"; fi
    if [ "$core2" != "$no_meta2" ]; then pre2="${no_meta2#*-}"; fi

    [[ "$core1" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || return 1
    [[ "$core2" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || return 1

    local IFS='.'
    # shellcheck disable=SC2206
    local a=($core1) b=($core2)
    local i
    for i in 0 1 2; do
        local x="${a[$i]:-0}"
        local y="${b[$i]:-0}"
        if [ "$((10#$x))" -gt "$((10#$y))" ]; then
            return 0
        elif [ "$((10#$x))" -lt "$((10#$y))" ]; then
            return 1
        fi
    done

    if [ -n "$pre1" ] && [ -z "$pre2" ]; then
        return 1
    fi
    return 0
}

list_zig_candidates() {
    local candidate
    if candidate="$(command -v zig 2>/dev/null)"; then
        printf '%s\n' "$candidate"
    fi
    for candidate in \
        "${HOME}/.zvm/bin/zig" \
        "${HOME}/.local/bin/zig" \
        "/usr/local/bin/zig" \
        "/opt/zig/zig"; do
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
        fi
    done
}

download_file() {
    local url="$1"
    local dest="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$url" -o "$dest"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO "$dest" "$url"
    else
        error "Neither 'curl' nor 'wget' is available to download $url"
    fi
}

verify_sha256() {
    local file="$1"
    local expected="$2"
    local actual=""
    if command -v sha256sum >/dev/null 2>&1; then
        actual="$(sha256sum "$file" | awk '{print $1}')"
    elif command -v shasum >/dev/null 2>&1; then
        actual="$(shasum -a 256 "$file" | awk '{print $1}')"
    else
        warn "Neither sha256sum nor shasum found; skipping checksum verification"
        return 0
    fi
    if [ "$actual" != "$expected" ]; then
        error "SHA-256 mismatch for $(basename "$file") (expected $expected, got $actual)"
    fi
}

bootstrap_zig() {
    local os arch zig_os zig_arch expected_sha=""
    os="$(uname -s)"
    arch="$(uname -m)"

    case "$os" in
        Linux)  zig_os="linux" ;;
        Darwin) zig_os="macos" ;;
        *) error "Unsupported OS '$os' for automatic Zig bootstrap. Please install Zig ${REQUIRED_ZIG_VERSION}+ manually." ;;
    esac

    case "$arch" in
        x86_64|amd64)  zig_arch="x86_64" ;;
        aarch64|arm64) zig_arch="aarch64" ;;
        *) error "Unsupported architecture '$arch' for automatic Zig bootstrap. Please install Zig ${REQUIRED_ZIG_VERSION}+ manually." ;;
    esac

    local key="${zig_arch}_${zig_os}"
    case "$key" in
        x86_64_linux)  expected_sha="$ZIG_SHA256_x86_64_linux" ;;
        aarch64_linux) expected_sha="$ZIG_SHA256_aarch64_linux" ;;
        x86_64_macos)  expected_sha="$ZIG_SHA256_x86_64_macos" ;;
        aarch64_macos) expected_sha="$ZIG_SHA256_aarch64_macos" ;;
    esac

    local tarball="zig-${zig_arch}-${zig_os}-${REQUIRED_ZIG_VERSION}.tar.xz"
    local url="https://ziglang.org/download/${REQUIRED_ZIG_VERSION}/${tarball}"
    local archive="${TMP_DIR}/${tarball}"

    info "Bootstrapping temporary Zig ${REQUIRED_ZIG_VERSION} (${zig_arch}-${zig_os})..."
    download_file "$url" "$archive"
    if [ -n "$expected_sha" ]; then
        verify_sha256 "$archive" "$expected_sha"
    fi

    tar -xf "$archive" -C "$TMP_DIR"
    local zig_bin="${TMP_DIR}/zig-${zig_arch}-${zig_os}-${REQUIRED_ZIG_VERSION}/zig"
    [ -x "$zig_bin" ] || error "Failed to extract Zig binary from ${tarball}"
    printf '%s\n' "$zig_bin"
}

# 1. Resolve Zig compiler (>= 0.17.1)
ZIG_BIN=""
ZIG_VER=""
OLD_ZIG_BIN=""
OLD_ZIG_VER=""
while IFS= read -r candidate; do
    [ -n "$candidate" ] && [ -x "$candidate" ] || continue
    ver="$("$candidate" version 2>/dev/null || true)"
    if [ -n "$ver" ] && version_ge "$ver" "$REQUIRED_ZIG_VERSION"; then
        ZIG_BIN="$candidate"
        ZIG_VER="$ver"
        break
    elif [ -z "$OLD_ZIG_BIN" ]; then
        OLD_ZIG_BIN="$candidate"
        OLD_ZIG_VER="${ver:-unknown}"
    fi
done < <(list_zig_candidates)

if [ -n "$ZIG_BIN" ]; then
    info "Using system Zig ${ZIG_VER} (${ZIG_BIN})"
else
    if [ -n "$OLD_ZIG_BIN" ]; then
        warn "Found Zig ${OLD_ZIG_VER} (${OLD_ZIG_BIN}), but convP requires Zig >= ${REQUIRED_ZIG_VERSION}."
    fi
    if [ "$AUTO_ZIG" -eq 1 ]; then
        ZIG_BIN="$(bootstrap_zig)"
    elif [ -n "$OLD_ZIG_BIN" ]; then
        error "Please upgrade Zig to ${REQUIRED_ZIG_VERSION}+ (https://ziglang.org/download/)."
    else
        error "Zig ${REQUIRED_ZIG_VERSION}+ not found. Install Zig or re-run without --no-auto-zig."
    fi
fi

# 2. Locate source directory (local checkout or remote clone)
SRC_DIR=""
SCRIPT_SOURCE="${BASH_SOURCE[0]:-}"
if [ -n "$SCRIPT_SOURCE" ] && [ -f "$SCRIPT_SOURCE" ]; then
    SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_SOURCE")" && pwd)"
    if [ -f "${SCRIPT_DIR}/build.zig" ] && [ -f "${SCRIPT_DIR}/src/main.zig" ]; then
        SRC_DIR="$SCRIPT_DIR"
        info "Building from local source: ${SRC_DIR}"
    fi
fi

if [ -z "$SRC_DIR" ]; then
    command -v git >/dev/null 2>&1 || error "'git' is required for remote installation"
    SRC_DIR="${TMP_DIR}/convP"
    info "Cloning ${REPO_URL} (branch: ${BRANCH})..."
    git clone --depth 1 --branch "$BRANCH" "$REPO_URL" "$SRC_DIR"
fi

# 3. Optional test suite
CACHE_DIR="${TMP_DIR}/zig-cache"
GLOBAL_CACHE_DIR="${ZIG_GLOBAL_CACHE_DIR:-${TMP_DIR}/zig-global-cache}"
STAGE_PREFIX="${TMP_DIR}/stage"

if [ "$RUN_TESTS" -eq 1 ]; then
    info "Running unit test suite..."
    (
        cd "$SRC_DIR"
        ZIG_GLOBAL_CACHE_DIR="$GLOBAL_CACHE_DIR" "$ZIG_BIN" build test \
            --cache-dir "$CACHE_DIR"
    )
fi

# 4. Build optimized pure-Zig executable
info "Compiling convP (-Doptimize=${OPTIMIZE})..."
(
    cd "$SRC_DIR"
    ZIG_GLOBAL_CACHE_DIR="$GLOBAL_CACHE_DIR" "$ZIG_BIN" build \
        -Doptimize="$OPTIMIZE" \
        --cache-dir "$CACHE_DIR" \
        --prefix "$STAGE_PREFIX"
)

BUILT_BIN="${STAGE_PREFIX}/bin/convP"
[ -x "$BUILT_BIN" ] || error "Build succeeded but binary not found at ${BUILT_BIN}"

# 5. Install executable
mkdir -p "$BIN_DIR"
if command -v install >/dev/null 2>&1; then
    install -m 755 "$BUILT_BIN" "$TARGET_BIN"
else
    cp "$BUILT_BIN" "$TARGET_BIN"
    chmod 755 "$TARGET_BIN"
fi

info "Installed successfully to ${TARGET_BIN}"
"$TARGET_BIN" --version

case ":${PATH}:" in
    *":${BIN_DIR}:"*) ;;
    *)
        warn "${BIN_DIR} is not currently in your PATH."
        printf 'Add it to your shell profile:\n  export PATH="%s:$PATH"\n' "$BIN_DIR"
        ;;
esac
