#!/bin/sh
set -eu
artifact_lib=$(dirname "$0")/artifact_store.sh
. "$artifact_lib"

usage="用法：$0 --store REPO ID TAG"
parse_store_options "$@"
shift "$option_count"
[ "$#" -eq 2 ] || usage_error
id=$1
tag=$2
is_id "$id" || usage_error "非法工件 ID：$id"
case $tag in ''|[!a-z0-9]*|*[!a-z0-9._-]*) usage_error "非法标签：$tag" ;; esac
ref=refs/tags/$tag
git check-ref-format "$ref" || usage_error "非法标签：$tag"
if is_id "$tag"; then usage_error "标签名保留给工件 ID：$tag"; fi
check_store
published "$id" || die "工件未发布：$id"

reject_symbolic_tag() {
    if git_repo symbolic-ref -q "$ref" >/dev/null; then
        die "标签冲突：$tag 是符号引用"
    else
        [ "$?" -eq 1 ] || die "无法检查标签：$tag"
    fi
}

# update-ref's empty old OID also matches a dangling symbolic ref.
reject_symbolic_tag
if ref_error=$(create_ref "$ref" "$id" 2>&1); then exit 0; fi
if current=$(git_repo show-ref --verify --hash "$ref" 2>/dev/null); then
    [ "$current" = "$id" ] || die "标签冲突：$tag 已被占用"
    reject_symbolic_tag
    exit 0
fi
printf '%s\n' "$ref_error" >&2
die "标签写入失败：$tag"
