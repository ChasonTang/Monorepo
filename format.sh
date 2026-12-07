#!/bin/sh
# Check formatting for the project's C/C++ sources and headers.
set -eu

unset CDPATH
cd "$(dirname "$0")"
formatter="$PWD/tool/clang/bin/clang-format"

if [ ! -x "$formatter" ]; then
    echo "format: missing $formatter (see the artifact setup in README.md)" >&2
    exit 1
fi

files=$(mktemp "${TMPDIR:-/tmp}/monorepo-format.XXXXXX")
trap 'rm -f "$files"' 0
find argcv odin ipsw catalina -type f \
    \( -name '*.c' -o -name '*.cc' -o -name '*.cpp' -o -name '*.h' -o -name '*.hpp' \) \
    -print0 > "$files"
if [ ! -s "$files" ]; then
    echo 'format: no project sources or headers found' >&2
    exit 1
fi
xargs -0 "$formatter" --dry-run --Werror < "$files"
