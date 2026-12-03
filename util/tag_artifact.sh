#!/bin/sh
set -eu
artifact_lib=$(dirname "$0")/artifact_store.sh
. "$artifact_lib"

usage="Usage: $0 --store REPO EXISTING_TAG NEW_TAG

Point NEW_TAG at the same artifact tree as EXISTING_TAG."
parse_store_options "$@"
shift "$option_count"
[ "$#" -eq 2 ] || usage_error
for tag do
    is_tag_name "$tag" || usage_error "invalid artifact tag '$tag'"
done
check_store
id=$(tag_tree_id "$1")
create_tag "$2" "$id"
