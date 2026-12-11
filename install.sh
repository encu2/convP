#!/usr/bin/env bash
set -euo pipefail

# convP installer — Pure Zig PDF-to-PNG Converter
# Supports local repository builds and one-line remote installation:
#   curl -fsSL https://raw.githubusercontent.com/encu2/convP/main/install.sh | bash

REPO_URL="${CONVP_REPO_URL:-https://github.com/encu2/convP.git}"
BRANCH="${CONVP_BRANCH:-main}"
REQUIRED_ZIG_VERSION="0.15.2"
OPTIMIZE="ReleaseFast"
PREFIX=""
RUN_TESTS=0
AUTO_ZIG=1
UNINSTALL=0

# Official Zig 0.15.2 SHA-256 checksums (from https://ziglang.org/download/index.json)
ZIG_SHA256_x86_64_linux="02aa270f183da276e5b5920b1dac44a63f1a49e55050ebde3aecc9eb82f93239"
ZIG_SHA256_aarch64_linux="958ed7d1e00d0ea76590d27666efbf7a932281b3d7ba0c6b01b0ff26498f667f"
ZIG_SHA256_x86_64_macos="375b6909fc1495d16fc2c7db9538f707456bfc3373b14ee83fdd3e22b3d43f7f"
ZIG_SHA256_aarch64_macos="3cc2bab367e185cdfb27501c4b30b1b0653c28d9f73df8dc91488e66ece5fa6b"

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
  --optimize <mode>   Zig optimization mode: ReleaseFast (default), ReleaseSafe, ReleaseSmall
  --test              Run the full unit test suite before installing
  --branch <ref>      Git branch or tag to clone during remote install (default: main)
  --repo <url>        Override Git repository URL (default: https://github.com/encu2/convP.git)
  --no-auto-zig       Do not download a temporary Zig 0.15.2 toolchain if system Zig is missing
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
    ReleaseFast|ReleaseSafe|ReleaseSmall|Debug) ;;
    *) error "Invalid --optimize mode '$OPTIMIZE'. Expected ReleaseFast, ReleaseSafe, ReleaseSmall, or Debug." ;;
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
version_ge() {
    local v1="${1%%-*}"
    local v2="${2%%-*}"
    v1="${v1%%+*}"
    v2="${v2%%+*}"
    local IFS='.'
    # shellcheck disable=SC2206
    local a=($v1) b=($v2)
    local i
    for i in 0 1 2; do
        local x="${a[$i]:-0}"
        local y="${b[$i]:-0}"
        if [ "$x" -gt "$y" ]; then
            return 0
        elif [ "$x" -lt "$y" ]; then
            return 1
        fi
    done
    return 0
}

find_zig() {
    local candidate
    if candidate="$(command -v zig 2>/dev/null)"; then
        printf '%s\n' "$candidate"
        return 0
    fi
    for candidate in \
        "${HOME}/.zvm/bin/zig" \
        "${HOME}/.local/bin/zig" \
        "/usr/local/bin/zig" \
        "/opt/zig/zig"; do
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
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

# 1. Resolve Zig compiler (>= 0.15.2)
ZIG_BIN=""
if ZIG_BIN="$(find_zig)"; then
    ZIG_VER="$("$ZIG_BIN" version)"
    if version_ge "$ZIG_VER" "$REQUIRED_ZIG_VERSION"; then
        info "Using system Zig ${ZIG_VER} (${ZIG_BIN})"
    else
        warn "Found Zig ${ZIG_VER}, but convP requires Zig >= ${REQUIRED_ZIG_VERSION}."
        if [ "$AUTO_ZIG" -eq 1 ]; then
            ZIG_BIN="$(bootstrap_zig)"
        else
            error "Please upgrade Zig to ${REQUIRED_ZIG_VERSION}+ (https://ziglang.org/download/)."
        fi
    fi
else
    if [ "$AUTO_ZIG" -eq 1 ]; then
        ZIG_BIN="$(bootstrap_zig)"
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
GLOBAL_CACHE_DIR="${TMP_DIR}/zig-global-cache"
STAGE_PREFIX="${TMP_DIR}/stage"

if [ "$RUN_TESTS" -eq 1 ]; then
    info "Running unit test suite..."
    (
        cd "$SRC_DIR"
        "$ZIG_BIN" build test \
            --cache-dir "$CACHE_DIR" \
            --global-cache-dir "$GLOBAL_CACHE_DIR"
    )
fi

# 4. Build optimized pure-Zig executable
info "Compiling convP (-Doptimize=${OPTIMIZE})..."
(
    cd "$SRC_DIR"
    "$ZIG_BIN" build \
        -Doptimize="$OPTIMIZE" \
        --cache-dir "$CACHE_DIR" \
        --global-cache-dir "$GLOBAL_CACHE_DIR" \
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
