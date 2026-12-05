# Fetch the Chromium GCS object identified by SHA256 and extract it into WORK/root.
fetch_linux_sysroot() (
    expected=$1
    work=$2
    url=https://commondatastorage.googleapis.com/chrome-linux-sysroot/$expected
    archive=$work/sysroot.tar.xz
    printf 'Downloading %s\n' "$url" >&2
    curl -fsSL --retry 3 -o "$archive" -- "$url"
    if command -v sha256sum >/dev/null 2>&1; then
        digest=$(sha256sum < "$archive")
    else
        digest=$(shasum -a 256 < "$archive")
    fi
    digest=${digest%% *}
    if [ "$digest" != "$expected" ]; then
        printf 'SHA-256 mismatch: expected %s, got %s\n' "$expected" "$digest" >&2
        exit 1
    fi

    mkdir "$work/root"
    tar -mxf "$archive" -C "$work/root"
)
