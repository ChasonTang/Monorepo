#!/bin/sh
set -eu

util_dir=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
artifact_lib=$util_dir/artifact_store.sh
. "$artifact_lib"

usage="Usage: $0 --store REPO {gn|ninja} CATEGORY:TAG_NAME

Download the linux-amd64 and mac-amd64 CIPD packages and publish only the named
executable under PRODUCT/PLATFORM/CATEGORY/TAG_NAME.
REPO must be an existing bare SHA-1 Git repository."
parse_store_options "$@"
shift "$option_count"
[ "$#" -eq 2 ] || usage_error

product=$1
locator=$2
case $product in
    gn) package=gn/gn ;;
    ninja) package=infra/3pp/tools/ninja ;;
    *) usage_error "unknown tool '$product' (expected gn or ninja)" ;;
esac
case $locator in
    */*) usage_error "locator components cannot contain '/'" ;;
    *:*) tag_suffix=${locator%%:*}/${locator#*:} ;;
    *) usage_error "expected a CIPD locator of the form CATEGORY:TAG_NAME" ;;
esac
is_tag_name "$product/$tag_suffix" || usage_error "invalid artifact tag derived from '$locator'"
check_store

work=$(mktemp -d "${TMPDIR:-/tmp}/publish-$product.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

# Stage and check both executables before publishing either tag.
platforms='linux-amd64 mac-amd64'
for platform in $platforms; do
    root=$work/$platform
    archive=$work/$platform.zip
    url="https://chrome-infra-packages.appspot.com/dl/$package/$platform/+/$locator"
    printf 'Downloading %s/%s at %s\n' "$package" "$platform" "$locator" >&2
    mkdir "$root"
    curl -fsSL --retry 3 -o "$archive" "$url"
    unzip -q "$archive" "$product" -d "$root" </dev/null

    binary=$root/$product
    [ -f "$binary" ] && [ ! -L "$binary" ] && [ -x "$binary" ] || die "missing executable '$product' in $package/$platform"
done

for platform in $platforms; do
    tag=$product/$platform/$tag_suffix
    tree=$("$util_dir/publish_artifact.sh" --store "$repo" "$work/$platform" "$tag")
    printf '%s\t%s\n' "$tag" "$tree"
done
