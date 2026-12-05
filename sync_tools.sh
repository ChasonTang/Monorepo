#!/bin/bash

# Download pinned jq, cfssl, and cfssljson binaries for the current host.
set -euo pipefail

JQ_VERSION="1.8.2"
CFSSL_VERSION="1.7.1"

# SHA-256 digests from the corresponding release checksum files.
HOST="$(uname -s) $(uname -m)"
case "$HOST" in
    "Linux x86_64")
        JQ_PLATFORM="linux-amd64"
        JQ_SHA256="b1c22172dd303f3be49e935aa56aa48a8b7a46e0bc838b4997d3bb451495870f"
        CFSSL_PLATFORM="linux_amd64"
        CFSSL_SHA256="a0fc7012d326705f5a318a0c5de7ef79a8a096e70ece13cebfc9c4af671ee02e"
        CFSSLJSON_SHA256="56783aa96f1554c765670b1ea6182bfb863a3cbfcd87032aa4423bdc1604dc74"
        SHA256=(sha256sum)
        ;;
    "Darwin x86_64")
        JQ_PLATFORM="macos-amd64"
        JQ_SHA256="e94b266e3c26690550006abe63152b782280f4e14374accdf04cbde844f00bc0"
        CFSSL_PLATFORM="darwin_amd64"
        CFSSL_SHA256="0f1d59edb87b53cc2f37f3027096914833444ca68a7add43b1b34af0ad54401c"
        CFSSLJSON_SHA256="b6357cf9277f0290156eeee6e93bb4da127663247060520e5ab9190aa1c653f0"
        SHA256=(shasum -a 256)
        ;;
    *)
        echo "Error: unsupported host $HOST (expected Linux x86_64 or macOS x86_64)" >&2
        exit 1
        ;;
esac

TOOL_DIR="$(cd "$(dirname "$0")" && pwd)/tool"
mkdir -p "$TOOL_DIR"
WORK=$(mktemp -d "$TOOL_DIR/.sync-tools.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"

has_version() {
    local binary="$1" version_arg="$2" expected_line="$3"
    [ -f "$binary" ] && [ -x "$binary" ] || return 1
    "$binary" "$version_arg" 2>/dev/null | grep -Fx "$expected_line" >/dev/null
}

sync_tool() {
    local name="$1" url="$2" sha256="$3" version_arg="$4" expected_line="$5"

    if has_version "$TOOL_DIR/$name" "$version_arg" "$expected_line"; then
        echo "$name already installed, skipping"
        return
    fi

    echo "==> Downloading $url"
    curl -fL --retry 3 -o "$name" "$url"
    printf '%s  %s\n' "$sha256" "$name" | "${SHA256[@]}" -c -
    chmod +x "$name"
    if ! has_version "./$name" "$version_arg" "$expected_line"; then
        echo "Error: $name download does not report '$expected_line'" >&2
        return 1
    fi
    mv -f "$name" "$TOOL_DIR/"
}

echo "Syncing tools for $HOST into $TOOL_DIR"
JQ_BASE_URL="https://github.com/jqlang/jq/releases/download/jq-$JQ_VERSION"
CFSSL_BASE_URL="https://github.com/cloudflare/cfssl/releases/download/v$CFSSL_VERSION"

sync_tool jq "$JQ_BASE_URL/jq-$JQ_PLATFORM" "$JQ_SHA256" --version "jq-$JQ_VERSION"
sync_tool cfssl "$CFSSL_BASE_URL/cfssl_${CFSSL_VERSION}_$CFSSL_PLATFORM" "$CFSSL_SHA256" \
    version "Version: $CFSSL_VERSION"
sync_tool cfssljson "$CFSSL_BASE_URL/cfssljson_${CFSSL_VERSION}_$CFSSL_PLATFORM" "$CFSSLJSON_SHA256" \
    -version "Version: $CFSSL_VERSION"

echo "Verifying tools..."
"$TOOL_DIR/jq" --version
"$TOOL_DIR/cfssl" version
"$TOOL_DIR/cfssljson" -version
echo "Tools synced successfully at $TOOL_DIR"
