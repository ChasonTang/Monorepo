# Shared by the artifact store's /bin/sh entry points and their find workers.
LC_ALL=C
case $artifact_lib in /*) ;; *) artifact_lib=$PWD/$artifact_lib ;; esac
export LC_ALL artifact_lib
unset CDPATH GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_QUARANTINE_PATH
GIT_NO_REPLACE_OBJECTS=1
export GIT_NO_REPLACE_OBJECTS
oid_length=40

die() { printf '%s\n' "$*" >&2; exit 1; }
exists() { [ -e "$1" ] || [ -L "$1" ]; }

usage_error() {
    if [ "$#" -gt 0 ]; then printf '%s\n' "$1" >&2; fi
    printf '%s\n' "$usage" >&2
    exit 2
}

# The caller shifts option_count to obtain the operands after --store.
parse_store_options() {
    option_count=$#
    repo=
    while [ "$#" -gt 0 ]; do
        case $1 in
            -h|--help) printf '%s\n' "$usage"; exit 0 ;;
            --) shift; break ;;
            --store)
                [ "$#" -ge 2 ] || usage_error
                value=$2
                shift 2 ;;
            --store=*) value=${1#*=}; shift ;;
            -*) usage_error ;;
            *) break ;;
        esac
        [ -n "$value" ] || usage_error
        set_store "$value"
    done
    option_count=$((option_count - $#))
    [ -n "$repo" ] || usage_error
}

is_id() {
    case $1 in *[!0-9a-f]*) return 1 ;; esac
    [ "${#1}" -eq "$oid_length" ]
}

is_tag_name() {
    case $1 in ''|[!a-z0-9]*|*[!a-z0-9._/@-]*) return 1 ;; esac
    if is_id "$1"; then return 1; fi
    git check-ref-format "refs/tags/$1"
}

git_repo() { git --git-dir="$repo" "$@"; }
hash_blob() { git_repo hash-object --no-filters "$@"; }

set_store() {
    case $1 in /*) repo=$1 ;; *) repo=$PWD/$1 ;; esac
    export repo
}

set_host_os() {
    os=$(uname -s) || return 1
    case $os in
        Darwin) os=mac ;;
        Linux) os=linux ;;
        *) die "unsupported host operating system '$os' (expected Darwin or Linux)" ;;
    esac
}

check_store() {
    [ "$(git_repo rev-parse --is-bare-repository)" = true ] ||
        { printf 'cannot open %s as a bare Git repository\n' "$repo" >&2; return 1; }
    # The empty tree exposes the native OID width even on Catalina's Git.
    empty_tree=$(git_repo hash-object -t tree --stdin </dev/null) || return 1
    is_id "$empty_tree" ||
        { printf 'artifact store %s must use the SHA-1 object format\n' "$repo" >&2; return 1; }
}

tag_tree_id() {
    tag_ref=refs/tags/$1
    # A literal filter can include descendants. Compare the spelling Git enumerated.
    tag_record=$(git_repo for-each-ref --count=1 \
        --format='%(refname) %(objecttype) %(objectname) %(flag)' "$tag_ref") ||
        die "cannot look up tag '$1' in $repo"
    printf '%s\n' "$tag_record" | {
        IFS=' ' read -r stored_ref object_type tag_id flags
        [ "$stored_ref" = "$tag_ref" ] || die "no readable tag named '$1' in $repo"
        case ,$flags, in *,symref,*) die "tag '$1' is a symbolic reference" ;; esac
        [ "$object_type" = tree ] || die "expected tag '$1' to point directly to a tree (found $object_type)"
        printf '%s\n' "$tag_id"
    }
}

create_tag() {
    tag_ref=refs/tags/$1
    # An empty old OID can also match a dangling symref.
    if git_repo symbolic-ref -q "$tag_ref" >/dev/null; then
        # A differently spelled loose symref may shadow the requested packed tag.
        current_id=$(tag_tree_id "$1" 2>/dev/null) || die "a symbolic reference occupies the tag name '$1'"
    else
        [ "$?" -eq 1 ] || die "cannot inspect Git reference '$tag_ref'"
        if ref_error=$(git_repo update-ref --no-deref "$tag_ref" "$2" "" 2>&1); then
            return 0
        fi
        current_id=$(tag_tree_id "$1") || {
            printf '%s\n' "$ref_error" >&2
            die "cannot create tag '$1'"
        }
    fi
    [ "$current_id" = "$2" ] || die "tag '$1' already points to tree $current_id"
}

# The sentinel preserves trailing newlines in the link text.
hash_link() {
    target=$(readlink -n "$1" && printf .) || return 1
    shift
    printf '%s' "${target%.}" | hash_blob "$@" --stdin
}

unsupported() {
    if [ -p "$1" ]; then kind=FIFO
    elif [ -S "$1" ]; then kind=socket
    elif [ -b "$1" ]; then kind='block device'
    elif [ -c "$1" ]; then kind='character device'
    else kind=unknown
    fi
    die "unsupported file type ($kind) at '$1'"
}

check_source() {
    # find does not follow symlinks. A failing -exec ... {} + fails find too.
    find . ! -type d ! -type f ! -type l \
        -exec sh -c '. "$artifact_lib"; unsupported "$1"' sh {} +
}

hash_files() {
    mode=$1
    shift
    oids=$(hash_blob -w -- "$@") || return 1
    printf '%s\n' "$oids" | {
        for file do
            IFS= read -r oid && is_id "$oid" || return 1
            printf '%s blob %s\t%s\0' "$mode" "$oid" "${file##*/}" || return 1
        done
        if IFS= read -r extra; then return 1; fi
    }
}

write_dirs_and_links() {
    for path do
        if [ -L "$path" ]; then
            oid=$(hash_link "$path" -w) || return 1
            printf '120000 blob %s\t%s\0' "$oid" "${path##*/}" || return 1
        elif [ -d "$path" ]; then
            oid=$(write_tree "$path") || return 1
            printf '040000 tree %s\t%s\0' "$oid" "${path##*/}" || return 1
        else
            unsupported "$path"
        fi
    done
}

tree_entries() {
    cd -P "$1" || return 1
    # Enumerate only immediate children. A failed batch makes find fail too.
    find . ! -name . -prune \( \
        -type f -perm -0100 -exec sh -c '. "$artifact_lib"; hash_files 100755 "$@"' sh {} + -o \
        -type f -exec sh -c '. "$artifact_lib"; hash_files 100644 "$@"' sh {} + -o \
        -exec sh -c '. "$artifact_lib"; write_dirs_and_links "$@"' sh {} + \)
}

write_tree() {
    # POSIX sh reports only mktree's pipeline status. The producer sends a
    # success prefix to our result pipe before closing mktree's input.
    result=$(
        exec 3>&1
        { tree_entries "$1" && printf 'ok ' >&3; } | git_repo mktree -z
    ) || return 1
    case $result in
        'ok '*) printf '%s\n' "${result#ok }" ;;
        *) return 1 ;;
    esac
}
