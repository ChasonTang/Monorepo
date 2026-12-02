#!/bin/sh
set -eu
artifact_lib=$(dirname "$0")/artifact_store.sh
. "$artifact_lib"

usage="用法：$0 --store REPO LOCKFILE
      $0 LOCKFILE REPO"
store=
while [ "$#" -gt 0 ]; do
    case $1 in
        -h|--help) printf '%s\n' "$usage"; exit 0 ;;
        --store)
            [ "$#" -ge 2 ] && [ -n "$2" ] || die "$usage"
            store=$2
            shift 2 ;;
        --) shift; break ;;
        -*) die "$usage" ;;
        *) break ;;
    esac
done
if [ -z "$store" ] && [ "$#" -eq 2 ]; then store=$2; set -- "$1"; fi
[ "$#" -eq 1 ] && [ -n "$store" ] || die "$usage"
set_store "$store"
case $1 in /*) manifest=$1 ;; *) manifest=$PWD/$1 ;; esac
[ -f "$manifest" ] || die "找不到依赖清单：$manifest"
cd -P "${manifest%/*}/"
os=$(uname -s)
case $os in
    Darwin) os=mac ;;
    Linux) os=linux ;;
    *) die "不支持的宿主系统：$os" ;;
esac
arch=$(uname -m)
case $arch in
    x86_64) arch=amd64 ;;
    aarch64) arch=arm64 ;;
esac
host=$os-$arch

# Some versions of awk silently truncate text records at NUL.
tr -d '\000' < "$manifest" | cmp -s "$manifest" - || die "清单含有 NUL 或无法读取：$manifest"
rows=$(awk -F '\t' -v host="$host" '
    function fail(msg) { print FILENAME ":" FNR ": " msg > "/dev/stderr"; exit 1 }
    { sub(/\r$/, "") }
    /^#/ || /^$/ { next }
    NF != 3 { fail("每条记录需要用 TAB 分隔的宿主类型、ID 和 to") }
    $1 !~ /^[a-z0-9][a-z0-9._]*-[a-z0-9][a-z0-9._]*$/ { fail("宿主类型应为 <系统>-<架构>：" $1) }
    $1 != host { next }
    (length($2) != 40 && length($2) != 64) || $2 ~ /[^0-9a-f]/ { fail("非法工件 ID：" $2) }
    $3 == "" || $3 ~ /(^\/|\/$|\/\/|(^|\/)(\.|\.\.)(\/|$))/ { fail("非法 to：" $3) }
    {
        for (i = 1; i <= n; i++)
            if (index($3 "/", path[i] "/") == 1 || index(path[i] "/", $3 "/") == 1)
                fail("安装目录冲突：[" line[i] "] [" $0 "]")
        path[++n] = $3
        line[n] = $0
        print
    }
' "$manifest") || exit 1
[ -n "$rows" ] || exit 0
tab=$(printf '\t')

check_path() {
    pending=$1 prefix=.
    while :; do
        prefix=$prefix/${pending%%/*}
        if [ -L "$prefix" ] || { exists "$prefix" && [ ! -d "$prefix" ]; }; then
            die "安装路径被占用：$prefix"
        fi
        case $pending in
            */*)
                if [ -d "$prefix" ] && [ ! -x "$prefix" ]; then die "无法检查安装路径：$prefix"; fi
                pending=${pending#*/} ;;
            *) break ;;
        esac
    done
}

# Preflight every active destination before creating scratch or touching Git.
temp_dir=$(CDPATH= cd -P "${TMPDIR:-/tmp}" && printf '%s.' "$PWD") || die '无法访问临时目录'
temp_dir=${temp_dir%.}
while IFS="$tab" read -r condition id to; do
    check_path "$to"
    # TMPDIR may itself be inside a managed directory. In that case keep all
    # scratch in the project root, outside every allowed destination.
    case "$temp_dir/" in "${PWD%/}/$to/"*) TMPDIR=$PWD ;; esac
done <<EOF
$rows
EOF

work= txn=
remove_tree() {
    # Drift can include read-only directories. Only adjust a directory after
    # it has been retired, and never follow symlinks while removing a backup.
    if ! rm -rf "$1" 2>/dev/null; then
        find "$1" -type d -exec chmod u+rwx {} \; && rm -rf "$1"
    fi
}

finish_txn() {
    if [ -n "$txn" ]; then
        remove_tree "$txn/new" && remove_tree "$txn/old" &&
            rm -f "$txn/destination" && rmdir "$txn" || die "无法清理恢复记录：$txn"
        txn=
    fi
}

cleanup() {
    # A backup is the recovery record's last live copy between the two renames.
    if [ -n "$txn" ]; then
        if exists "$txn/old"; then remove_tree "$txn/new"; else finish_txn; fi
    fi
    discard_work
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

record() { printf 'artifact-sync-v1\n%s\n%s\n' "$to" "${1##*/}"; }

# Callers serialize syncs to overlapping destinations. A matching record is from an interrupted sync.
recover() {
    found=
    for candidate in "$parent"/.artifact-sync.????????; do
        [ -d "$candidate" ] && [ ! -L "$candidate" ] && [ "$candidate" != "$dest" ] || continue
        [ -f "$candidate/destination" ] && [ ! -L "$candidate/destination" ] || continue
        record "$candidate" | cmp -s - "$candidate/destination" || continue
        [ -z "$found" ] || die "存在多份安装恢复记录：$to"
        found=$candidate
    done
    txn=$found
    if [ -n "$txn" ] && exists "$txn/old"; then
        [ ! -L "$txn/old" ] && [ -d "$txn/old" ] || die "安装备份损坏：$txn/old"
        if ! exists "$dest"; then mv "$txn/old" "$dest" || die "无法恢复备份：$txn/old → $to"; fi
    fi
}

pull_failed() { die "工件 $id 拉取失败：$to"; }

sync_one() {
    dest=./$to
    parent=${dest%/*}
    # A previous install on a case-insensitive volume may have populated a
    # differently spelled parent since the group preflight.
    check_path "$to"
    recover
    format=$(id_format "$id") || pull_failed
    if [ -d "$dest" ]; then
        [ -n "$work" ] || make_work
        verify_repo=$work/verify-$format.git
        if [ ! -d "$verify_repo" ]; then init_store "$verify_repo" "$format"; fi
        if actual=$(tree_id "$dest" "$verify_repo" "") && [ "$actual" = "$id" ]; then
            finish_txn
            return 0
        fi
    fi
    check_store "$format" && published "$id" || pull_failed
    if [ -d "$dest" ]; then
        (cd -P "$repo" && case "$PWD/" in "${project%/}/$to/"*) exit 1 ;; esac) ||
            die "制品库位于待替换的安装目录内：$to"
    fi
    mkdir -p "$parent" || pull_failed
    if [ -z "$txn" ]; then
        txn=$(mktemp -d "$parent/.artifact-sync.XXXXXXXX") || pull_failed
        record "$txn" > "$txn/destination" || pull_failed
    fi
    [ -n "$work" ] || make_work
    remove_tree "$txn/new" || pull_failed
    mkdir "$txn/new" && restore_tree "$id" "$txn/new" 0 || pull_failed
    # From here through both renames, all recovery state lives beside dest.
    discard_work
    if [ -d "$dest" ]; then
        # An older interrupted install can still have both dest and old.
        remove_tree "$txn/old"
        mv "$dest" "$txn/old" || die "无法备份安装目录：$to"
    fi
    if ! mv "$txn/new" "$dest"; then
        if [ -d "$txn/old" ]; then mv "$txn/old" "$dest" || die "回退失败，保留备份：$txn/old"; fi
        die "无法替换安装目录：$to"
    fi
    finish_txn
}

project=$PWD
while IFS="$tab" read -r condition id to; do
    sync_one
done <<EOF
$rows
EOF
