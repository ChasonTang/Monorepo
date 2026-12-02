# Shared by the three /bin/sh entry points and their xargs workers.
LC_ALL=C
case $artifact_lib in /*) ;; *) artifact_lib=$PWD/$artifact_lib ;; esac
export LC_ALL artifact_lib
unset CDPATH GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_QUARANTINE_PATH
GIT_NO_REPLACE_OBJECTS=1
export GIT_NO_REPLACE_OBJECTS

die() { printf '%s\n' "$*" >&2; exit 1; }
exists() { [ -e "$1" ] || [ -L "$1" ]; }

is_id() {
    case $1 in *[!0-9a-f]*) return 1 ;; esac
    case ${#1} in 40|64) return 0 ;; *) return 1 ;; esac
}

id_format() {
    is_id "$1" || return 1
    if [ "${#1}" -eq 40 ]; then printf '%s\n' sha1; else printf '%s\n' sha256; fi
}

git_repo() { git --git-dir="$repo" "$@"; }

set_store() {
    [ -n "$1" ] || die '制品库路径为空'
    case $1 in /*) repo=$1 ;; *) repo=$PWD/$1 ;; esac
    export repo
}

init_store() {
    # Older Apple Git only knows SHA-1 and predates --object-format.
    case $(git init -h 2>&1) in
        *--object-format*) git init -q --bare --template= --object-format="$2" "$1" ;;
        *) [ "$2" = sha1 ] || die '当前 Git 不支持 SHA-256，请使用支持该对象格式的 Git'
           git init -q --bare --template= "$1" ;;
    esac
}

check_store() {
    [ "$(git_repo rev-parse --is-bare-repository)" = true ] ||
        { printf '需要当前 Git 可读取的裸仓库：%s\n' "$repo" >&2; return 1; }
    # hash-object reports a native OID even on Git without --show-object-format.
    empty_tree=$(git_repo hash-object -t tree --stdin </dev/null) || return 1
    store_format=$(id_format "$empty_tree") ||
        { printf '无法识别制品库对象格式：%s\n' "$repo" >&2; return 1; }
    [ -z "${1-}" ] || [ "$1" = "$store_format" ] ||
        { printf '制品库对象格式为 %s，要求 %s：%s\n' "$store_format" "$1" "$repo" >&2; return 1; }
}

published() {
    [ "$(git_repo show-ref --verify --hash "refs/artifacts/$1")" = "$1" ] &&
        [ "$(git_repo cat-file -t "$1")" = tree ]
}

discard_work() {
    if [ -n "${work-}" ]; then rm -rf "$work" || return 1; work=; fi
}

cleanup() { discard_work; }

make_work() {
    work=$(mktemp -d "${TMPDIR:-/tmp}/artifact-store.XXXXXXXX") || die '无法创建临时目录'
    # Worker processes may run with the artifact root as their current directory.
    case $work in /*) ;; *) work=$PWD/$work ;; esac
    export work
    trap cleanup 0
    trap 'exit 1' HUP INT TERM
}

# Resolve each component of a link target relative to its physical parent.
# $2... is the stack of links currently being expanded. A repeated link in a
# later component is fine once its earlier expansion has finished.
resolve_target() {
    case $1 in /*) die "绝对软链接目标：$origin → $1" ;; esac
    while [ -n "$1" ]; do
        part=${1%%/*}
        case $1 in */*) rest=${1#*/} ;; *) rest= ;; esac
        shift
        set -- "$rest" "$@"
        case $part in
            ''|.) ;;
            ..)
                [ "$resolved" != . ] || die "软链接越出工件根：$origin"
                resolved=${resolved%/*} ;;
            *)
                next=$resolved/$part
                if [ -L "$next" ]; then
                    expand_link "$next" "$@"
                else
                    resolved=$next
                fi ;;
        esac
        if [ -n "$1" ] && exists "$resolved" && [ ! -d "$resolved" ]; then
            die "无法解析软链接：$origin（$resolved 不是目录）"
        fi
    done
}

expand_link() {
    link=$1
    shift 2  # The caller retains the unprocessed suffix of its own target.
    for ancestor do
        [ "$link" != "$ancestor" ] || die "循环软链接：$origin（$link）"
    done
    # The sentinel protects trailing newlines from command substitution.
    target=$(readlink -n "$link" && printf .) || die "无法读取软链接：$link"
    resolve_target "${target%.}" "$link" "$@"
}

unsupported() {
    if [ -p "$1" ]; then kind=FIFO
    elif [ -S "$1" ]; then kind=socket
    elif [ -b "$1" ]; then kind='block device'
    elif [ -c "$1" ]; then kind='character device'
    else kind=unknown
    fi
    die "不支持的节点：$1 ($kind)"
}

check_source() (
    cd -P "$1" || exit 1
    # find does not follow symlinks. A failing -exec ... {} + fails find too.
    find . ! -type d ! -type f -exec sh -c '
        . "$artifact_lib"
        for origin do
            [ -L "$origin" ] || unsupported "$origin"
            resolved=${origin%/*}
            expand_link "$origin" ""
        done
    ' sh {} +
)

hash_files() {
    # xargs gives each raw pathname its own argument, even across batch splits.
    # shellcheck disable=SC2086 # write_objects is either empty or -w.
    git_repo hash-object $write_objects --no-filters -- "$@" > "$work/oids" || return 1
    case $system in
        Darwin) stat -f %Lp "$@" ;;
        Linux)  stat -c %a -- "$@" ;;
    esac > "$work/modes" || return 1
    {
        for file do
            IFS= read -r oid <&3 && is_id "$oid" && IFS= read -r perm <&4 || return 1
            if [ "$((0$perm & 0100))" -ne 0 ]; then mode=100755; else mode=100644; fi
            printf '%s blob %s\t%s\0' "$mode" "$oid" "${file##*/}" || return 1
        done
        if IFS= read -r extra <&3 || IFS= read -r extra <&4; then return 1; fi
    } 3< "$work/oids" 4< "$work/modes"
}

hash_directory() (
    entries=$work/entries.$2
    files=$work/files.$2
    [ -r "$1" ] && [ -x "$1" ] || die "无法遍历目录：$1"
    for path in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        if [ -L "$path" ]; then
            readlink -n "$path" > "$work/link" || exit 1
            oid=$(git_repo hash-object $write_objects --no-filters --stdin < "$work/link") || exit 1
            printf '120000 blob %s\t%s\0' "$oid" "${path##*/}" >&3 || exit 1
        elif [ -d "$path" ]; then
            oid=$(hash_directory "$path" "$(($2 + 1))") || exit 1
            printf '040000 tree %s\t%s\0' "$oid" "${path##*/}" >&3 || exit 1
        elif [ -f "$path" ]; then
            printf '%s\0' "$path" >&4 || exit 1
        elif exists "$path"; then
            unsupported "$path"
        fi
    done 3> "$entries" 4> "$files" || exit 1
    if [ -s "$files" ]; then
        xargs -0 sh -c '. "$artifact_lib"; hash_files "$@"' sh < "$files" >> "$entries" || exit 1
    fi
    if [ -n "$write_objects" ]; then git_repo mktree -z < "$entries"
    else git_repo mktree -z --missing < "$entries"
    fi
)

tree_id() (
    cd -P "$1" || exit 1
    repo=$2
    write_objects=$3
    system=$(uname -s) || exit 1
    case $system in Darwin|Linux) ;; *) die "不支持的平台：$system" ;; esac
    export repo write_objects system
    hash_directory . 0
)

parse_entry() {
    name=${1#*"$tab"}
    header=${1%%"$tab"*}
    [ "$header" != "$1" ] || die "无效的 tree 条目：$1"
    case $name in ''|.|..|*/*) die "无效的条目名：$dest/$name" ;; esac
    oid=${header##* }
    is_id "$oid" || die "无效的条目 OID：$dest/$name"
    case ${header% *} in
        '040000 tree') mode=tree ;;
        '100644 blob') mode=644 ;;
        '100755 blob') mode=755 ;;
        '120000 blob') mode=link ;;
        *) die "不支持的 Git 条目：$header ($dest/$name)" ;;
    esac
}

# fd 3 is cat-file's binary stream. A short pipe read counts as one block
# for BSD and GNU dd. Measure the regular output file before requesting more,
# so no read can consume the following separator or object header.
copy_blob() {
    remaining=$1
    : > "$2" || return 1
    while [ "$remaining" -gt 0 ]; do
        if [ "$remaining" -ge 4096 ]; then
            block=4096 count=$((remaining / 4096))
        else
            block=$remaining count=1
        fi
        dd bs="$block" count="$count" <&3 >> "$2" 2>"$work/dd-error" ||
            { cat "$work/dd-error" >&2; return 1; }
        written=$(wc -c < "$2") || return 1
        left=$(($1 - written))
        [ "$left" -lt "$remaining" ] || return 1
        remaining=$left
    done
}

write_entries() {
    for entry do
        parse_entry "$entry"
        path=$dest/$name
        if exists "$path"; then die "还原时条目路径冲突：$path"; fi
        if [ "$mode" = tree ]; then
            mkdir "$path" && restore_tree "$oid" "$path" "$((depth + 1))" || return 1
            continue
        fi
        IFS=' ' read -r result type size extra <&3 || return 1
        [ "$result" = "$oid" ] && [ "$type" = blob ] && [ -z "$extra" ] || die "无法读取 blob：$path ($oid)"
        case $size in ''|*[!0-9]*) die "无效的 blob 长度：$path" ;; esac
        if [ "$mode" = link ]; then
            copy_blob "$size" "$work/link" || return 1
            target=$(cat "$work/link" && printf .) || return 1
            target=${target%.}
            [ "${#target}" -eq "$size" ] && ln -s -- "$target" "$path" || return 1
        else
            copy_blob "$size" "$path" && chmod "$mode" "$path" || return 1
        fi
        IFS= read -r separator <&3 && [ -z "$separator" ] || die "blob 内容不完整：$path"
    done
}

restore_entries() {
    dest=$1 depth=$2
    shift 2
    tab=$(printf '\t')
    requests=$work/requests.$depth
    for entry do
        parse_entry "$entry"
        if [ "$mode" != tree ]; then printf '%s\n' "$oid" || return 1; fi
    done > "$requests" || return 1
    if [ ! -s "$requests" ]; then write_entries "$@"; return; fi

    # Keep Git's exit status as well as the consumer's, without sh pipefail.
    fifo=$work/stream.$depth
    mkfifo "$fifo" || return 1
    git_repo cat-file --batch > "$fifo" < "$requests" &
    producer=$!
    exec 3< "$fifo"
    rm -f "$fifo" || return 1
    status=0
    (write_entries "$@") || status=1
    exec 3<&-
    wait "$producer" || status=1
    return "$status"
}

restore_tree() (
    list=$work/list.$3
    git_repo ls-tree -z "$1" > "$list" || exit 1
    if [ -s "$list" ]; then
        xargs -0 -n 64 sh -c '. "$artifact_lib"; restore_entries "$@"' sh "$2" "$3" < "$list"
    fi
)
