#!/bin/sh
set -eu
artifact_lib=$(dirname "$0")/artifact_store.sh
. "$artifact_lib"

usage="用法：$0 --store REPO ROOT"
case ${1-} in -h|--help) printf '%s\n' "$usage"; exit 0 ;; esac
[ "$#" -eq 3 ] && [ "$1" = --store ] || die "$usage"
set_store "$2"
source_dir=$3
while [ "${source_dir%/}" != "$source_dir" ] && [ "$source_dir" != / ]; do source_dir=${source_dir%/}; done
[ -d "$source_dir" ] && [ ! -L "$source_dir" ] || die "需要真实的工件根目录：$3"
case $source_dir in /*) ;; *) source_dir=$PWD/$source_dir ;; esac

# Neither Git's object files nor our traversal scratch may become input.
outside_source() (
    cd -P "$source_dir" || exit 1
    root=$PWD
    while [ ! -d "$1" ]; do
        parent=${1%/*}
        set -- "${parent:-/}"
    done
    cd -P "$1" || exit 1
    case "$PWD/" in "${root%/}/"*) exit 1 ;; esac
)
outside_source "$repo" || die "制品库必须位于工件根之外：$repo"
temp_dir=${TMPDIR:-/tmp}
case $temp_dir in /*) ;; *) temp_dir=$PWD/$temp_dir ;; esac
if ! outside_source "$temp_dir"; then
    if outside_source /tmp; then TMPDIR=/tmp
    else
        parent=$(cd -P "$source_dir/.." && printf '%s.' "$PWD")
        TMPDIR=${parent%.}
    fi
fi
check_source "$source_dir"
if [ ! -f "$repo/HEAD" ]; then
    mkdir -p "$repo"
    for item in "$repo"/* "$repo"/.[!.]* "$repo"/..?*; do
        if exists "$item"; then die "制品库路径已被占用：$repo"; fi
    done
    init_sha1 "$repo"
fi
check_store
make_work
id=$(tree_id "$source_dir" "$repo" -w) || die "无法发布工件：$source_dir"
if ! git_repo update-ref --no-deref "refs/artifacts/$id" "$id" "" 2> "$work/ref-error"; then
    published "$id" || { cat "$work/ref-error" >&2; die "工件引用冲突或写入失败：$id"; }
fi
printf '%s\n' "$id"
