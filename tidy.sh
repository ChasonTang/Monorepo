#!/bin/sh
# Run the pinned LLVM driver on the GN compilation database.
set -eu

usage='usage: ./tidy.sh [--ci {linux-x64,macos-x64}]
  With no options, build incrementally and check staged sources.
  --ci deletes and rebuilds out/tidy-<target>, then runs full analysis.
  linux-x64 requires Linux x64. macos-x64 supports macOS x64 and Linux x64.'
fail() { printf 'tidy: %s\n' "$*" >&2; exit 1; }
bad_usage() { printf '%s\n' "$usage" >&2; exit 2; }
bad_jobs() { printf 'tidy: JOBS must be a positive integer\n' >&2; exit 2; }
require_tool() {
    [ -f "$1" ] && [ -x "$1" ] || fail "missing executable $1 (see the artifact setup in README.md)"
}

ci_target=
build_dir=${BUILD_DIR:-out}
case "$#:${1:-}" in
    0:) ;;
    1:-h|1:--help) printf '%s\n' "$usage"; exit 0 ;;
    2:--ci|1:--ci=*)
        ci_target=${2:-${1#--ci=}}
        host=$(uname -sm)
        case "$ci_target" in
            linux-x64)
                [ "$host" = 'Linux x86_64' ] || fail "--ci linux-x64 requires a Linux x64 host (got $host)"
                target_os=linux
                ;;
            macos-x64)
                case "$host" in
                    'Darwin x86_64'|'Linux x86_64') ;;
                    *) fail "--ci macos-x64 requires a macOS x64 or Linux x64 host (got $host)" ;;
                esac
                target_os=mac
                ;;
            *) bad_usage ;;
        esac
        build_dir=out/tidy-$ci_target
        ;;
    *) bad_usage ;;
esac
case ${JOBS:-} in
    *[!0-9]*) bad_jobs ;;
    ''|*[1-9]*) ;;
    *) bad_jobs ;;
esac

unset CDPATH
cd -P -- "$(dirname "$0")"
root=$PWD
gn=$root/tool/gn/gn
ninja=$root/tool/ninja/ninja
tidy=$root/tool/clang/bin/clang-tidy
runner=$root/tool/clang/bin/run-clang-tidy

require_tool "$ninja"
set -- -C "$build_dir"
if [ -n "${JOBS:-}" ]; then
    set -- "$@" -j "$JOBS"
fi
if [ -n "$ci_target" ]; then
    require_tool "$gn"
    [ ! -L out ] && [ ! -L "$build_dir" ] || fail "cannot clean a symlinked CI build directory: $build_dir"
    mkdir -p out
    # Hold the target lock across cleanup, compilation and analysis in this checkout.
    exec 9>>"out/.tidy-$ci_target.lock"
    python3 -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_EX)'
    rm -rf -- "$build_dir"
    "$gn" gen "$build_dir" --check \
        "--args=target_os=\"$target_os\" target_cpu=\"x64\" is_debug=true is_component_build=true"
    set -- "$@" default tests
elif [ ! -f "$build_dir/build.ninja" ]; then
    fail "no Ninja build in $build_dir (initialize it with ./tool/gn/gn gen \"$build_dir\" --check)"
fi
"$ninja" "$@"

# The upstream filters are Python regexes. Quote metacharacters in literal paths.
root_regex=$(python3 -c 'import re, sys; print(re.escape(sys.argv[1]))' "$root/")
set -- argcv odin ipsw catalina
project_regex=$(IFS='|'; printf '%s' "$*")
source_filter="(?s)\A$root_regex($project_regex)/.*\.(c|cc|cpp)\Z"

scratch=$(mktemp -d "${TMPDIR:-/tmp}/monorepo-tidy.XXXXXX")
trap 'rm -rf -- "$scratch"' 0
# The upstream runner can return success after Ctrl-C.
trap 'exit 130' INT

if [ -z "$ci_target" ]; then
    git diff --cached --no-renames --name-only --diff-filter=ACMRT -z -- "$@" > "$scratch/staged"
    # Encode embedded newlines as \n so sh can read one literal regex per line.
    python3 -c '
import os
import re
import sys

for path in sys.stdin.buffer.read().split(b"\0"):
    if path.endswith((b".c", b".cc", b".cpp")) and os.path.isfile(path):
        pattern = br"\n".join(re.escape(part) for part in os.path.abspath(path).split(b"\n"))
        sys.stdout.buffer.write(br"\A" + pattern + br"\Z" + b"\n")
' < "$scratch/staged" > "$scratch/filters"
    set --
    while IFS= read -r pattern; do
        set -- "$@" "$pattern"
    done < "$scratch/filters"
    if [ "$#" -eq 0 ]; then
        echo 'tidy: no staged implementation files to check'
        exit 0
    fi
fi

require_tool "$tidy"
require_tool "$runner"
[ -f "$build_dir/compile_commands.json" ] ||
    fail "missing $build_dir/compile_commands.json (regenerate it with ./tool/gn/gn gen \"$build_dir\" --check)"
build_dir=$(cd -P -- "$build_dir" && pwd -P)

run_tidy() {
    python3 -u "$runner" -p "$build_dir" -clang-tidy-binary "$tidy" \
        -source-filter "$source_filter" -j "${JOBS:-0}" -quiet "$@"
}
if [ -z "$ci_target" ]; then
    run_tidy "$@"
    exit 0
fi

# POSIX sh reports tee's status for this pipeline. Save the runner's status too.
{
    status=0
    run_tidy '.*' || status=$?
    printf '%s\n' "$status" > "$scratch/status"
} | tee "$scratch/log"
status=$(cat "$scratch/status")
[ "$status" -eq 0 ] || exit "$status"

# LLVM succeeds on an empty selection. Check the pinned driver's completed commands.
LC_ALL=C grep -q '^\[[[:space:]]*\([1-9][0-9]*\)/\1\]\[' "$scratch/log" ||
    fail 'full analysis did not complete any nonempty selection'
completed=$(LC_ALL=C grep -E '^\[[[:space:]]*[0-9]+/[0-9]+\]\[[0-9.]+s\] ' "$scratch/log")
# shlex.join quotes the final source argument if any part of the filename needs it.
quoted_root=$(printf '%s\n' "$root" | sed "s/'/'\"'\"'/g")
if [ "$ci_target" = linux-x64 ]; then
    set -- argcv odin
fi
for project do
    case "$completed" in
        *" -quiet $root/$project/"*|*" -quiet '$quoted_root/$project/"*) ;;
        *) fail "no sources analyzed for $project" ;;
    esac
done
