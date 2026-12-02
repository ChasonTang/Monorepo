#!/bin/sh
set -eu
artifact_lib=$(dirname "$0")/artifact_store.sh
. "$artifact_lib"

usage="用法：$0 --store REPO ID TAG"
case ${1-} in -h|--help) printf '%s\n' "$usage"; exit 0 ;; esac
[ "$#" -eq 4 ] && [ "$1" = --store ] || die "$usage"
set_store "$2"
id=$3
tag=$4
format=$(id_format "$id") || die "非法工件 ID：$id"
case $tag in ''|[!a-z0-9]*|*[!a-z0-9._-]*) die "非法标签：$tag" ;; esac
if [ "${#tag}" -eq "${#id}" ] && is_id "$tag"; then die "标签名保留给工件 ID：$tag"; fi
check_store "$format"
published "$id" || die "工件未发布：$id"
make_work
blob=$(printf '%s' "$id" | git_repo hash-object -w --stdin)
ref=refs/artifact-tags
tab=$(printf '\t')

tag_root() {
    if git_repo show-ref --verify --quiet "$ref"; then git_repo show-ref --verify --hash "$ref"
    else status=$?; [ "$status" -eq 1 ] || return "$status"
    fi
}

while :; do
    old=$(tag_root)
    : > "$work/tags"
    if [ -n "$old" ]; then
        [ "$(git_repo cat-file -t "$old")" = tree ] || die "标签目录损坏：$ref"
        entry=$(git_repo ls-tree "$old" -- "$tag")
        if [ -n "$entry" ]; then
            [ "$entry" = "120000 blob $blob$tab$tag" ] || die "标签冲突：$tag 已被占用"
            exit 0
        fi
        git_repo ls-tree -z "$old" > "$work/tags"
    fi
    printf '120000 blob %s\t%s\0' "$blob" "$tag" >> "$work/tags"
    new=$(git_repo mktree -z < "$work/tags")
    if git_repo update-ref --no-deref "$ref" "$new" "$old" 2> "$work/ref-error"; then exit 0; fi
    # A concurrent publisher won. Rebuild on its snapshot, retaining its tags.
    current=$(tag_root)
    [ "$current" != "$old" ] || { cat "$work/ref-error" >&2; die "标签写入失败：$tag"; }
done
