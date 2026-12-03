#!/bin/sh
set -eu
artifact_lib=$(dirname "$0")/artifact_store.sh
. "$artifact_lib"
tab=$(printf '\t')
newline='
'

usage="Usage: $0 --store REPO LOCKFILE

Install this host's artifacts at paths relative to the lockfile's directory."
parse_store_options "$@"
shift "$option_count"
[ "$#" -eq 1 ] && [ -n "$1" ] || usage_error
case $1 in /*) manifest=$1 ;; *) manifest=$PWD/$1 ;; esac
[ -f "$manifest" ] || die "expected the artifact lockfile '$manifest' to be a regular file"
cd -P "${manifest%/*}/"
set_host_os
arch=$(uname -m)
case $arch in
    x86_64) arch=amd64 ;;
    aarch64) arch=arm64 ;;
esac
host=$os-$arch

# Some versions of awk silently truncate text records at NUL.
tr -d '\000' < "$manifest" | cmp -s "$manifest" - || die "lockfile '$manifest' contains a NUL byte or could not be read"
rows=$(awk -F '\t' -v host="$host" '
    function fail(msg) { print FILENAME ":" FNR ": " msg | "cat >&2"; exit 1 }
    { sub(/\r$/, "") }
    /^#/ || /^$/ { next }
    NF != 3 { fail("expected three tab-separated fields (host, tag, and install path)") }
    $1 !~ /^[a-z0-9][a-z0-9._]*-[a-z0-9][a-z0-9._]*$/ {
        fail("invalid host \"" $1 "\" (expected <os>-<arch>, such as mac-arm64)")
    }
    $1 != host { next }
    $3 == "" || $3 ~ /(^\/|\/$|\/\/|(^|\/)(\.|\.\.)(\/|$))/ {
        fail("invalid install path \"" $3 "\" (use a relative path without empty, \".\", or \"..\" components)")
    }
    {
        for (i = 1; i <= n; i++)
            if (index($3 "/", path[i] "/") == 1 || index(path[i] "/", $3 "/") == 1)
                fail("install paths overlap between [" line[i] "] and [" $0 "]")
        path[++n] = $3
        line[n] = $0
        # Put the tag last so sh read preserves an empty tag for the diagnostic.
        printf "%d\t%s\t%s\n", FNR, $3, $2
    }
' "$manifest") || exit 1
[ -n "$rows" ] || exit 0

check_path() {
    pending=$1 prefix=.
    while :; do
        prefix=$prefix/${pending%%/*}
        if [ -L "$prefix" ] || { exists "$prefix" && [ ! -d "$prefix" ]; }; then
            die "a symlink or non-directory blocks the install path '$prefix'"
        fi
        case $pending in
            */*)
                if [ -d "$prefix" ] && [ ! -x "$prefix" ]; then die "cannot traverse install directory '$prefix'"; fi
                pending=${pending#*/} ;;
            *) break ;;
        esac
    done
}

# Check every active name and path before opening the store.
printf '%s\n' "$rows" | while IFS="$tab" read -r line_no to tag; do
    is_tag_name "$tag" || die "$manifest:$line_no: invalid artifact tag '$tag'"
    check_path "$to"
done
check_store
# Resolve the whole group before changing any installation directory.
resolved_rows=$(
    printf '%s\n' "$rows" | while IFS="$tab" read -r line_no to tag; do
        id=$(tag_tree_id "$tag") || die "$manifest:$line_no: cannot resolve artifact tag '$tag'"
        printf '%s\t%s\t%s\n' "$tag" "$id" "$to"
    done
) || exit 1

# Immediate tree names cannot contain '/'. Use that byte for embedded newlines
# while comparing records as text. xargs validates raw names before encoding.
read_tree() {
    { git_repo ls-tree --full-tree -z "$1" && printf 'tree-end\000'; } |
        xargs -0 sh -c '
            for entry do
                case $entry in */*) echo "Git tree entry contains a slash in its name" >&2; exit 255 ;; esac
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
    } | awk -v width="$oid_length" '
        function fail(msg) { print msg | "cat >&2"; bad = 1; exit 1 }
        $0 == "tree-end" && phase == 0 { phase = 1; next }
        $0 == "local-end" && phase == 1 { phase = 2; next }
        {
            t = index($0, "\t")
            if (!t) fail("directory listing entry is missing its tab separator")
            header = substr($0, 1, t - 1)
            name = substr($0, t + 1)
            if (phase == 0) {
                key = "./" name
                if (name == "" || name == "." || name == ".." || (key in wanted) ||
                    split(header, h, " ") != 3 || length(h[3]) != width || h[3] ~ /[^0-9a-f]/ ||
                    (h[1] " " h[2]) !~ /^(040000 tree|100644 blob|100755 blob|120000 blob)$/)
                    fail("invalid or unsupported Git tree entry [" $0 "]")
                order[++n] = key
                wanted[key] = h[1] " " h[3]
            } else if (phase == 1 && substr(name, 1, 2) == "./") {
                actual[name] = header
            } else fail("unexpected entry in local directory listing [" $0 "]")
        }
        END {
            if (bad || phase != 2) exit 1
            for (key in actual) {
                if (key in wanted) continue
                print "extra remove -\t" substr(key, 3)
            }
            for (i = 1; i <= n; i++) {
                key = order[i]
                print ((key in actual) ? actual[key] : "missing") " " wanted[key] "\t" substr(key, 3)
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
        if exists "$path"; then die "an existing entry blocks installation at '$PWD/$path'"; fi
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
                die "cannot read blob $oid for '$PWD/$path'"
            case $size in ''|*[!0-9]*) die "Git reported an invalid size '$size' for blob $oid" ;; esac
            clear_path || exit 1
            if [ "$mode" = 120000 ]; then
                target=$(dd bs=1 count="$size" <&3 2>/dev/null && printf .) || exit 1
                target=${target%.}
                [ "${#target}" -eq "$size" ] && ln -s -- "$target" "$path" ||
                    die "cannot restore symlink '$PWD/$path'"
            else
                write_file || die "cannot restore file '$PWD/$path' from blob $oid"
            fi
            IFS= read -r separator <&3 && [ -z "$separator" ] || die "expected a newline after the contents of blob $oid"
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
                    is_id "$actual" || die "Git returned an invalid blob ID for symlink '$PWD/$path'"
                    if [ "$actual" = "$oid" ]; then continue; fi
                fi ;;
            *)
                if hashable_file; then
                    actual=${hashes%%"$newline"*}
                    hashes=${hashes#*"$newline"}
                    is_id "$actual" || die "Git returned an invalid blob ID for file '$PWD/$path'"
                    if [ "$actual" = "$oid" ]; then
                        [ "$before" = "$mode" ] || fix_file_mode || return 1
                        continue
                    fi
                fi ;;
        esac
        set -- "$@" "$entry"
    done
    [ -z "$hashes" ] || die "git hash-object returned more IDs than there are files in the batch"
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
        *) die "incomplete listing for Git tree $1" ;;
    esac
    cd -P "$2" || exit 1
    plan=$(directory_plan "$listing") || die "cannot compare '$PWD' with Git tree $1"
    apply_plan
)

pull_failed() { die "cannot install artifact '$tag' at '$to'"; }

sync_one() {
    dest=./$to
    mkdir -p "$dest" || pull_failed
    sync_directory "$id" "$dest" || pull_failed
}

printf '%s\n' "$resolved_rows" | while IFS="$tab" read -r tag id to; do
    sync_one
done
