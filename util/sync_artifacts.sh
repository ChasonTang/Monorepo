#!/bin/sh
set -eu
artifact_lib=$(dirname "$0")/artifact_store.sh
. "$artifact_lib"
tab=$(printf '\t')
newline='
'

usage="用法：$0 --store REPO LOCKFILE"
parse_store_options "$@"
shift "$option_count"
[ "$#" -eq 1 ] && [ -n "$1" ] || usage_error
case $1 in /*) manifest=$1 ;; *) manifest=$PWD/$1 ;; esac
[ -f "$manifest" ] || die "找不到依赖清单：$manifest"
cd -P "${manifest%/*}/"
set_host_os
arch=$(uname -m)
case $arch in
    x86_64) arch=amd64 ;;
    aarch64) arch=arm64 ;;
esac
host=$os-$arch

# Some versions of awk silently truncate text records at NUL.
tr -d '\000' < "$manifest" | cmp -s "$manifest" - || die "清单含有 NUL 或无法读取：$manifest"
rows=$(awk -F '\t' -v host="$host" '
    function fail(msg) { print FILENAME ":" FNR ": " msg | "cat >&2"; exit 1 }
    { sub(/\r$/, "") }
    /^#/ || /^$/ { next }
    NF != 3 { fail("每条记录需要用 TAB 分隔的宿主类型、ID 和 to") }
    $1 !~ /^[a-z0-9][a-z0-9._]*-[a-z0-9][a-z0-9._]*$/ { fail("宿主类型应为 <系统>-<架构>：" $1) }
    $1 != host { next }
    $3 == "" || $3 ~ /(^\/|\/$|\/\/|(^|\/)(\.|\.\.)(\/|$))/ { fail("非法 to：" $3) }
    {
        for (i = 1; i <= n; i++)
            if (index($3 "/", path[i] "/") == 1 || index(path[i] "/", $3 "/") == 1)
                fail("安装目录冲突：[" line[i] "] [" $0 "]")
        path[++n] = $3
        line[n] = $0
        # Put the ID last so sh read preserves an empty ID for the diagnostic.
        printf "%d\t%s\t%s\n", FNR, $3, $2
    }
' "$manifest") || exit 1
[ -n "$rows" ] || exit 0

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

# Finish the preflight for every active dependency before opening the store.
printf '%s\n' "$rows" | while IFS="$tab" read -r line_no to id; do
    is_id "$id" || die "$manifest:$line_no: 非法工件 ID：$id"
    check_path "$to"
done
check_store

# Immediate tree names cannot contain '/'. Use that byte for embedded newlines
# while comparing records as text. xargs validates raw names before encoding.
read_tree() {
    { git_repo ls-tree --full-tree -z "$1" && printf 'tree-end\000'; } |
        xargs -0 sh -c '
            for entry do
                case $entry in */*) echo "tree 条目含有斜杠" >&2; exit 255 ;; esac
            done
            printf "%s\000" "$@" | tr "\012\000" "/\012"
        ' sh
}

# Read a complete local listing too. The end records carry producer failures
# across POSIX pipelines. No action is emitted until both listings are complete.
directory_plan() {
    {
        printf '%s\n' "$1"
        {
            find . ! -name . -prune \( \
                -type f -perm -0100 -exec printf '100755\t%s\000' {} + -o \
                -type f -exec printf '100644\t%s\000' {} + -o \
                -exec printf 'other\t%s\000' {} + \) && printf 'local-end\000'
        } | tr '\012\000' '/\012'
    } | awk -v width="$oid_length" -v check="$2" '
        function fail(msg) { print msg | "cat >&2"; bad = 1; exit 1 }
        $0 == "tree-end" && phase == 0 { phase = 1; next }
        $0 == "local-end" && phase == 1 { phase = 2; next }
        {
            t = index($0, "\t")
            if (!t) fail("无效的目录条目")
            header = substr($0, 1, t - 1)
            name = substr($0, t + 1)
            if (phase == 0) {
                key = "./" name
                if (name == "" || name == "." || name == ".." || (key in wanted) ||
                    split(header, h, " ") != 3 || length(h[3]) != width || h[3] ~ /[^0-9a-f]/ ||
                    (h[1] " " h[2]) !~ /^(040000 tree|100644 blob|100755 blob|120000 blob)$/)
                    fail("无效的 Git tree 条目：" $0)
                order[++n] = key
                wanted[key] = h[1] " " h[3]
            } else if (phase == 1 && substr(name, 1, 2) == "./") {
                actual[name] = header
            } else fail("无效的本地目录条目：" $0)
        }
        END {
            if (bad || phase != 2) exit 1
            for (key in actual) {
                if (key in wanted) continue
                if (check) fail("多余的安装条目：" key)
                print "extra remove -\t" substr(key, 3)
            }
            for (i = 1; i <= n; i++) {
                key = order[i]
                if (check && !(key in actual)) fail("安装卷无法保留条目原名：" key)
                if (!check) print ((key in actual) ? actual[key] : "missing") " " wanted[key] "\t" substr(key, 3)
            }
        }
    '
}

entry_fields() {
    path=./${1#*"$tab"}
    header=${1%%"$tab"*}
    before=${header%% *}
    rest=${header#* }
    mode=${rest%% *}
    oid=${rest##* }
}

hashable_file() {
    case $before:$mode in 100*:100*) return 0 ;; *) return 1 ;; esac
}

hash_batch() {
    for entry do
        shift
        entry_fields "$entry"
        if hashable_file; then set -- "$@" "$path"; fi
    done
    if [ "$#" -gt 0 ]; then hash_blob -- "$@"; fi
}

# Only a name found with its exact spelling may be removed. A missing name
# that now resolves can be an alias of a different entry on this volume.
clear_path() {
    if [ "$before" = missing ]; then
        if exists "$path"; then die "安装时条目路径冲突：$PWD/$path"; fi
    else
        rm -rf "$path"
    fi
}

fix_file_mode() {
    shared=$(find "$path" -prune -links +1 -print) || return 1
    if [ -n "$shared" ]; then
        # Detach this hard link without fetching its already verified bytes.
        (exec 4< "$path" && clear_path && set -C && cat <&4 > "$path") || return 1
    fi
    chmod "${mode#100}" "$path"
}

# dd never requests bytes beyond this blob. A pipe may return short blocks.
# Use the actual output size before reading again so the next header stays intact.
write_file() {
    (umask 077; set -C; : > "$path") || return 1
    written=0
    while [ "$written" -lt "$size" ]; do
        left=$((size - written))
        if [ "$left" -ge 4096 ]; then
            block=4096 count=$((left / 4096))
        else
            block=$left count=1
        fi
        dd bs="$block" count="$count" <&3 >> "$path" 2>/dev/null || return 1
        length=$(wc -c < "$path") || return 1
        [ "$length" -gt "$written" ] || return 1
        written=$length
    done
    chmod "${mode#100}" "$path"
}

fetch_batch() {
    {
        for entry do
            entry_fields "$entry"
            printf '%s\n' "$oid" || exit 1
        done | git_repo cat-file --batch && printf 'batch-end\n'
    } | (
        exec 3<&0
        for entry do
            entry_fields "$entry"
            IFS=' ' read -r result type size extra <&3 &&
                [ "$result" = "$oid" ] && [ "$type" = blob ] && [ -z "$extra" ] ||
                die "无法读取 blob：$oid ($PWD/$path)"
            case $size in ''|*[!0-9]*) die "无效的 blob 长度：$oid" ;; esac
            clear_path || exit 1
            if [ "$mode" = 120000 ]; then
                target=$(dd bs=1 count="$size" <&3 2>/dev/null && printf .) || exit 1
                target=${target%.}
                [ "${#target}" -eq "$size" ] && ln -s -- "$target" "$path" ||
                    die "无法还原软链接：$PWD/$path"
            else
                write_file || die "无法完整写入：$PWD/$path"
            fi
            IFS= read -r separator <&3 && [ -z "$separator" ] || die "blob 内容不完整：$oid"
        done
        IFS= read -r marker <&3 && [ "$marker" = batch-end ]
    )
}

sync_batch() {
    hashes=$(hash_batch "$@") || return 1
    if [ -n "$hashes" ]; then hashes=$hashes$newline; fi
    for entry do
        shift
        entry_fields "$entry"
        case $mode in
            remove) clear_path || return 1; continue ;;
            040000)
                if [ "$before" = missing ] || [ -L "$path" ] || [ ! -d "$path" ]; then
                    clear_path && mkdir "$path" || return 1
                fi
                sync_directory "$oid" "$path" || return 1
                continue ;;
            120000)
                if [ "$before" != missing ] && [ -L "$path" ]; then
                    actual=$(hash_link "$path") || return 1
                    is_id "$actual" || die "无法校验软链接：$PWD/$path"
                    if [ "$actual" = "$oid" ]; then continue; fi
                fi ;;
            *)
                if hashable_file; then
                    actual=${hashes%%"$newline"*}
                    hashes=${hashes#*"$newline"}
                    is_id "$actual" || die "无法校验：$PWD/$path"
                    if [ "$actual" = "$oid" ]; then
                        [ "$before" = "$mode" ] || fix_file_mode || return 1
                        continue
                    fi
                fi ;;
        esac
        set -- "$@" "$entry"
    done
    [ -z "$hashes" ] || die "git hash-object 返回多余结果"
    if [ "$#" -gt 0 ]; then fetch_batch "$@" || return 1; fi
}

apply_plan() {
    # Only unescaped record separators split the list. Names are passed to Git
    # as individual arguments, including names containing literal newlines.
    IFS=$newline
    set -f
    set --
    for line in $plan; do
        decoded=
        while [ "${line#*/}" != "$line" ]; do
            decoded=$decoded${line%%/*}$newline
            line=${line#*/}
        done
        set -- "$@" "$decoded$line"
        if [ "$#" -eq 128 ]; then
            sync_batch "$@" || return 1
            set --
        fi
    done
    if [ "$#" -gt 0 ]; then sync_batch "$@" || return 1; fi
}

sync_directory() (
    listing=$(read_tree "$1") || exit 1
    case "$newline$listing" in
        *"$newline"tree-end) ;;
        *) die "无法完整读取 tree：$1" ;;
    esac
    cd -P "$2" || exit 1
    plan=$(directory_plan "$listing" 0) || die "无法完整比对目录：$PWD"
    apply_plan || exit 1
    case "$newline$plan" in
        *"$newline"missing' '*) directory_plan "$listing" 1 || exit 1 ;;
    esac
)

pull_failed() { die "工件 $id 拉取失败：$to"; }

sync_one() {
    dest=./$to
    published "$id" || pull_failed
    mkdir -p "$dest" || pull_failed
    sync_directory "$id" "$dest" || pull_failed
}

printf '%s\n' "$rows" | while IFS="$tab" read -r line_no to id; do
    sync_one
done
