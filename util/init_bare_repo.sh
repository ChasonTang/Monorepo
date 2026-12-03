#!/bin/sh
set -eu
artifact_lib=$(dirname "$0")/artifact_store.sh
. "$artifact_lib"

usage="用法：$0 仓库路径"
case ${1-} in
    -h|--help) printf '%s\n' "$usage"; exit 0 ;;
    --) shift ;;
    -*) usage_error ;;
esac
[ "$#" -eq 1 ] && [ -n "$1" ] || usage_error
command -v git >/dev/null 2>&1 || die '找不到 git，请先安装 Git。'

set_store "$1"
if exists "$repo"; then
    [ -d "$repo" ] || die "制品库路径已被占用：$repo"
    [ -r "$repo" ] && [ -x "$repo" ] || die "无法检查目标目录：$repo"
    for entry in "$repo"/* "$repo"/.[!.]* "$repo"/..?*; do
        if exists "$entry"; then die "目标目录非空：$repo"; fi
    done
fi
GIT_DEFAULT_HASH=sha1 git init --bare --template= -- "$repo"
