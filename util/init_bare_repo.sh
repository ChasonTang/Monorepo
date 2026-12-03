#!/bin/sh
set -eu
artifact_lib=$(dirname "$0")/artifact_store.sh
. "$artifact_lib"

usage="Usage: $0 REPO

Create a bare SHA-1 artifact store in a new or empty directory."
case ${1-} in
    -h|--help) printf '%s\n' "$usage"; exit 0 ;;
    --) shift ;;
    -*) usage_error ;;
esac
[ "$#" -eq 1 ] && [ -n "$1" ] || usage_error

set_store "$1"
if exists "$repo"; then
    [ -d "$repo" ] || die "cannot initialize '$repo' as an artifact store (expected a directory)"
    [ -r "$repo" ] && [ -x "$repo" ] || die "cannot inspect '$repo' without read and search permissions"
    for entry in "$repo"/* "$repo"/.[!.]* "$repo"/..?*; do
        if exists "$entry"; then die "initializing '$repo' requires an empty directory"; fi
    done
fi
GIT_DEFAULT_HASH=sha1 git init --bare --template= -- "$repo"
