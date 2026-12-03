#!/bin/sh
set -eu
artifact_lib=$(dirname "$0")/artifact_store.sh
. "$artifact_lib"

usage="Usage: $0 --store REPO ROOT TAG

Publish the contents of ROOT under TAG and print the resulting Git tree ID."
parse_store_options "$@"
shift "$option_count"
[ "$#" -eq 2 ] && [ -n "$1" ] || usage_error
tag=$2
is_tag_name "$tag" || usage_error "invalid artifact tag '$tag'"
check_store
source_dir=$1
while [ "${source_dir%/}" != "$source_dir" ] && [ "$source_dir" != / ]; do source_dir=${source_dir%/}; done
[ -d "$source_dir" ] && [ ! -L "$source_dir" ] || die "expected a source directory at '$1' (the root cannot be a symlink)"
case $source_dir in /*) ;; *) source_dir=$PWD/$source_dir ;; esac

id=$(cd -P "$source_dir" && check_source && write_tree .) || die "cannot publish the contents of '$source_dir'"
create_tag "$tag" "$id"
printf '%s\n' "$id"
