# Upgrade third-party libraries

Run these commands from the repository root with the dependencies from
[Quick Start](../README.md#quick-start) installed.

## Git submodules

Update `boringssl`, `googletest`, or `ghidra`. Keep `xquic` frozen at
`852c74aea8fccf37bc6fcf62acdadd96f10921c4` until its replacement by `ngtcp2`.

```sh
dependency=ghidra
git -C "$dependency" fetch origin --tags
git -C "$dependency" tag --list --sort=-version:refname
```

Select the target tag or commit. For Ghidra, select a release tag such as
`Ghidra_12.2_build`.

```sh
revision='<tag-or-commit>'
git -C "$dependency" checkout --detach "$revision"
git -C "$dependency" submodule update --init --recursive
case "$dependency" in
    ghidra) ./util/update_ghidra_sources.sh ;;
    googletest) ./util/update_googletest_headers.sh ;;
esac
```

## Release archives

Run the steps below on x86_64 Debian for all six targets or on x86_64 macOS
for the five Apple targets. For ICU, install GNU make as described in
[Requirements](../README.md#requirements).

| Directory | Upstream tag | Release asset | SHA256 |
| --- | --- | --- | --- |
| `c-ares` | [v1.34.9](https://github.com/c-ares/c-ares/releases/tag/v1.34.9) | `c-ares-1.34.9.tar.gz` | `9364b70a12eb59a06830fb488d9357f90100dff0d98b23ea3593a183d43e6f2f` |
| `ngtcp2` | [v1.25.0](https://github.com/ngtcp2/ngtcp2/releases/tag/v1.25.0) | `ngtcp2-1.25.0.tar.xz` | `2a34d2484ba17847a5d11965704e9dd0fac4c6d8efc75ffe1ec7de66d8c6b6fb` |
| `icu` | [release-79.1](https://github.com/unicode-org/icu/releases/tag/release-79.1) | `icu4c-79.1-sources.tgz` | `06fa63ecb521048f8082f12ad988f6b678d90cbd88aafce24cbc94902b191d99` |

Set the directory, version and exact upstream tag for the new release.
The following values select ICU 79.1.

```sh
dependency=icu
version=79.1
tag=release-79.1
```

Download the release asset, retain the GN adapter, and regenerate the
source lists and target configurations.

```sh
set -e
case "$dependency" in
    c-ares) upstream=c-ares/c-ares; asset="c-ares-$version.tar.gz"; source_dir="c-ares-$version" ;;
    ngtcp2) upstream=ngtcp2/ngtcp2; asset="ngtcp2-$version.tar.xz"; source_dir="ngtcp2-$version" ;;
    icu)    upstream=unicode-org/icu; asset="icu4c-$version-sources.tgz"; source_dir=icu ;;
    *) exit 1 ;;
esac

mkdir -p out/dependency-upgrades
work=$(mktemp -d "$PWD/out/dependency-upgrades/$dependency.XXXXXX")
curl -fL --retry 3 -o "$work/$asset" \
    "https://github.com/$upstream/releases/download/$tag/$asset"
tar -xf "$work/$asset" -C "$work"
cp "$dependency/BUILD.gn" "$work/$source_dir/BUILD.gn"
mv "$dependency" "$work/previous"
mv "$work/$source_dir" "$dependency"

./util/update_autotools_sources.sh "$dependency"
./util/update_autotools_config.sh "$dependency"
```

After a macOS run, run `./util/update_autotools_config.sh "$dependency"` on
Debian to add Linux x64. Update the tag, asset name and upstream SHA256 in
the table above.
