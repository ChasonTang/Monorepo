#!/bin/sh
set -eu
artifact_lib=$(dirname "$0")/artifact_store.sh
. "$artifact_lib"

usage="用法：$0 --store REPO ROOT"
parse_store_options "$@"
shift "$option_count"
[ "$#" -eq 1 ] && [ -n "$1" ] || usage_error
check_store
source_dir=$1
while [ "${source_dir%/}" != "$source_dir" ] && [ "$source_dir" != / ]; do source_dir=${source_dir%/}; done
[ -d "$source_dir" ] && [ ! -L "$source_dir" ] || die "需要真实的工件根目录：$1"
case $source_dir in /*) ;; *) source_dir=$PWD/$source_dir ;; esac

set_host_os
id=$(cd -P "$source_dir" && check_source && write_tree .) || die "无法发布工件：$source_dir"
if ! ref_error=$(create_ref "refs/artifacts/$id" "$id" 2>&1); then
    published "$id" || { printf '%s\n' "$ref_error" >&2; die "工件引用冲突或写入失败：$id"; }
fi
printf '%s\n' "$id"
