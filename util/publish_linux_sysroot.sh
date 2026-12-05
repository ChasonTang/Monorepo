#!/bin/sh
set -eu

util_dir=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
artifact_lib=$util_dir/artifact_store.sh
. "$artifact_lib"
. "$util_dir/linux_sysroot.sh"

usage="Usage: $0 --store REPO PACKAGE SHA256

PACKAGE is the artifact package name, e.g. debian-bullseye-sysroot/linux-arm64.
SHA256 is the 64-digit hexadecimal version identifying the archive in Chromium GCS.
Publish its contents under PACKAGE/sha256/<digest> and print the tag and Git tree ID.
REPO must be an existing bare SHA-1 Git repository."
parse_store_options "$@"
shift "$option_count"
[ "$#" -eq 2 ] || usage_error

package=$1
digest=$2
[ "${#digest}" -eq 64 ] || usage_error "expected a 64-digit SHA-256 digest"
case $digest in
    *[!0-9a-fA-F]*) usage_error "invalid hexadecimal SHA-256 digest '$digest'" ;;
esac
digest=$(printf '%s' "$digest" | tr 'A-F' 'a-f')
tag=$package/sha256/$digest
is_tag_name "$tag" || usage_error "invalid artifact package name '$package'"
check_store

work=$(mktemp -d)
trap 'rm -rf "$work"' 0
trap 'exit 1' HUP INT TERM

fetch_linux_sysroot "$digest" "$work"
tree=$("$util_dir/publish_artifact.sh" --store "$repo" "$work/root" "$tag")
printf '%s\t%s\n' "$tag" "$tree"
