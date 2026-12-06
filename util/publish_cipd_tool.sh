#!/bin/sh
set -eu

util_dir=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
artifact_lib=$util_dir/artifact_store.sh
. "$artifact_lib"

usage="Usage: $0 --store REPO {gn|ninja|clang|clang-mac-runtime-library} CATEGORY:TAG_NAME

For gn, ninja and clang, download the linux-amd64 and mac-amd64 CIPD packages and publish each under
PRODUCT/PLATFORM/CATEGORY/TAG_NAME. GN and Ninja extract just the root entry named after the tool.
Clang publishes the toolchain, excluding .cipdpkg/ and the root source_manifest.json.
clang-mac-runtime-library extracts seven runtime libraries from clang/mac-arm64 into lib/darwin/
and publishes the resource directory under clang-mac-runtime-library/CATEGORY/TAG_NAME.
REPO must be an existing bare SHA-1 Git repository."
parse_store_options "$@"
shift "$option_count"
[ "$#" -eq 2 ] || usage_error

product=$1
locator=$2
set -- linux-amd64 mac-amd64
case $product in
    gn) package=gn/gn ;;
    ninja) package=infra/3pp/tools/ninja ;;
    clang) package=fuchsia/third_party/clang ;;
    clang-mac-runtime-library)
        package=fuchsia/third_party/clang
        set -- mac-arm64 ;;
    *) usage_error "unknown tool '$product'" ;;
esac
case $locator in
    */*) usage_error "locator components cannot contain '/'" ;;
    *:*) tag_suffix=${locator%%:*}/${locator#*:} ;;
    *) usage_error "expected a CIPD locator of the form CATEGORY:TAG_NAME" ;;
esac

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

for platform do
    root=$work/$platform
    archive=$work/$platform.zip
    url="https://chrome-infra-packages.appspot.com/dl/$package/$platform/+/$locator"
    printf 'Downloading %s/%s at %s\n' "$package" "$platform" "$locator" >&2
    mkdir "$root"
    curl -fsSL --retry 3 -o "$archive" "$url"
    tag=$product/$platform/$tag_suffix
    case $product in
        clang) unzip -q "$archive" -x '.cipdpkg/*' source_manifest.json -d "$root" </dev/null ;;
        clang-mac-runtime-library)
            darwin='lib/clang/*/lib/darwin'
            mkdir -p "$root/lib/darwin"
            unzip -qj "$archive" \
                "$darwin/libclang_rt.osx.a" \
                "$darwin/libclang_rt.ios.a" \
                "$darwin/libclang_rt.iossim.a" \
                "$darwin/libclang_rt.asan_osx_dynamic.dylib" \
                "$darwin/libclang_rt.profile_osx.a" \
                "$darwin/libclang_rt.tsan_osx_dynamic.dylib" \
                "$darwin/libclang_rt.ubsan_osx_dynamic.dylib" \
                -d "$root/lib/darwin" </dev/null
            tag=$product/$tag_suffix ;;
        gn|ninja) unzip -q "$archive" "$product" -d "$root" </dev/null ;;
    esac

    tree=$("$util_dir/publish_artifact.sh" --store "$repo" "$root" "$tag")
    printf '%s\t%s\n' "$tag" "$tree"
    rm -rf "$root" "$archive"
done
