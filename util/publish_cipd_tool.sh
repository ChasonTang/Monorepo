#!/bin/sh
set -eu

util_dir=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
artifact_lib=$util_dir/artifact_store.sh
. "$artifact_lib"

usage="Usage: $0 --store REPO {gn|ninja|clang} CATEGORY:TAG_NAME

Download the linux-amd64 and mac-amd64 CIPD packages and publish each under
PRODUCT/PLATFORM/CATEGORY/TAG_NAME. GN and Ninja extract just the root entry named after the tool.
Clang publishes the toolchain, excluding .cipdpkg/ and the root source_manifest.json.
REPO must be an existing bare SHA-1 Git repository."
parse_store_options "$@"
shift "$option_count"
[ "$#" -eq 2 ] || usage_error

product=$1
locator=$2
case $product in
    gn) package=gn/gn ;;
    ninja) package=infra/3pp/tools/ninja ;;
    clang) package=fuchsia/third_party/clang ;;
    *) usage_error "unknown tool '$product' (expected gn, ninja or clang)" ;;
esac
case $locator in
    */*) usage_error "locator components cannot contain '/'" ;;
    *:*) tag_suffix=${locator%%:*}/${locator#*:} ;;
    *) usage_error "expected a CIPD locator of the form CATEGORY:TAG_NAME" ;;
esac

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

for platform in linux-amd64 mac-amd64; do
    root=$work/$platform
    archive=$work/$platform.zip
    url="https://chrome-infra-packages.appspot.com/dl/$package/$platform/+/$locator"
    printf 'Downloading %s/%s at %s\n' "$package" "$platform" "$locator" >&2
    mkdir "$root"
    curl -fsSL --retry 3 -o "$archive" "$url"
    if [ "$product" = clang ]; then
        unzip -q "$archive" -x '.cipdpkg/*' source_manifest.json -d "$root" </dev/null
    else
        unzip -q "$archive" "$product" -d "$root" </dev/null
    fi

    tag=$product/$platform/$tag_suffix
    tree=$("$util_dir/publish_artifact.sh" --store "$repo" "$root" "$tag")
    printf '%s\t%s\n' "$tag" "$tree"
    rm -rf "$root" "$archive"
done
