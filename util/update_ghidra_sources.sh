#!/bin/sh
# Generate the five native tool targets from the Ghidra submodule's Gradle files.
set -eu
export LC_ALL=C

if [ "$#" -ne 0 ]; then
    printf 'Usage: %s\n' "$0" >&2
    exit 2
fi
root=$(cd "$(dirname "$0")/.." && pwd -P)
output="$root/build/secondary/ghidra/sources.gni"
cd "$root/ghidra"
[ -e .git ] || { echo 'Initialize the ghidra submodule first.' >&2; exit 1; }
work=$(mktemp -d "${output%/*}/.sources.XXXXXX")
trap 'rm -rf "$work"' 0
trap 'exit 1' HUP INT TERM

write_tool() (
    module=$1 manifest=$2 target=$3
    git -C "$module" ls-tree -r -t HEAD -- . > "$work/tree"

    awk -v module="$module" -v target="$target" '
        function fail(message) {
            printf "%s:%d (%s): %s\n", FILENAME, FNR, target, message > "/dev/stderr"
            failed = 1
            exit 1
        }
        # Quoted text can contain comment delimiters, as in "subdir/*.c".
        function uncomment(line,    out, token, end) {
            while (length(line)) {
                if (comment) {
                    end = index(line, "*/")
                    if (!end) break
                    line = substr(line, end + 2)
                    comment = 0
                } else if (match(line, /"([^"\\]|\\.)*"|\047([^\047\\]|\\.)*\047|\/\/|\/\*/)) {
                    out = out substr(line, 1, RSTART - 1)
                    token = substr(line, RSTART, RLENGTH)
                    line = substr(line, RSTART + RLENGTH)
                    if (token == "//") break
                    if (token == "/*") { comment = 1; out = out " " }
                    else out = out token
                } else return out line
            }
            return out
        }
        function literal(value) {
            if (value !~ /^"[^"$\\]+"$/) fail("expected a quoted path: " value)
            return substr(value, 2, length(value) - 2)
        }
        # Match Gradle/Ant path patterns against module-relative filenames.
        function glob_regex(pattern,    regex, c, i, at_segment_start) {
            for (i = 1; i <= length(pattern); i++) {
                c = substr(pattern, i, 1)
                at_segment_start = (i == 1 || substr(pattern, i - 1, 1) == "/")
                if (at_segment_start && substr(pattern, i, 3) == "**/") {
                    regex = regex "([^/]+/)*"
                    i += 2
                } else if (at_segment_start && substr(pattern, i) == "**") {
                    regex = regex ".*"
                    i++
                } else if (c == "*") regex = regex "[^/]*"
                else if (c == "?") regex = regex "[^/]"
                else if (index(".+^$[](){}|\\", c)) regex = regex "\\" c
                else regex = regex c
            }
            return "^" regex "$"
        }
        function finish_set(    d, p, f, regex, matched) {
            if (!dir_count) fail("missing srcDir in " field)
            if (field == "exportedHeaders") {
                for (d = 1; d <= dir_count; d++) headers[dirs[d]] = 1
            } else {
                if (!pattern_count) {
                    if (language != "c") fail("expected explicit C++ source patterns")
                    patterns[++pattern_count] = "**/*.c"
                }
                for (p = 1; p <= pattern_count; p++) {
                    matched = 0
                    for (d = 1; d <= dir_count; d++) {
                        regex = glob_regex(dirs[d] "/" patterns[p])
                        for (f = 1; f <= file_count; f++) {
                            if (files[f] ~ regex) {
                                sources[files[f]] = 1
                                matched = have_sources = 1
                            }
                        }
                    }
                    if (!matched) fail("no files match " patterns[p])
                }
            }
            dir_count = pattern_count = 0
        }
        function write_list(name, selected,    i, count, item, lines) {
            for (i = 1; i <= path_count; i++) {
                if (!(paths[i] in selected)) continue
                item = "\"//ghidra/$module/" paths[i] "\""
                lines = lines "      " item ",\n"
                count++
            }
            if (!count) print "    " name " = []"
            else if (count == 1) print "    " name " = [ " item " ]"
            else printf "    %s = [\n%s    ]\n", name, lines
        }
        FILENAME == ARGV[1] {
            path = substr($0, index($0, "\t") + 1)
            if ($2 == "tree") directories[path] = 1
            else if ($2 == "blob") files[++file_count] = path
            else next
            paths[++path_count] = path
            next
        }
        {
            $0 = uncomment($0)
            sub(/^[[:space:]]+/, "")
            sub(/[[:space:]]+$/, "")
            if ($0 == "") next
            if (!component) {
                if ($1 == "def" && $3 == "=" && NF == 4 && $4 ~ /^"[^"$\\]+"$/)
                    variables[$2] = literal($4)
                if ($0 ~ ("^" target "[[:space:]]*\\([[:space:]]*NativeExecutableSpec[[:space:]]*\\)[[:space:]]*\\{$"))
                    component = 1
                next
            }
            if (!in_sources) {
                if ($0 ~ /^sources[[:space:]]*\{$/) in_sources = 1
                else if ($0 == "}") fail("missing sources block")
                next
            }
            if ($0 == "}") {
                if (field) { finish_set(); field = "" }
                else if (language) language = ""
                else { complete = 1; exit }
            } else if (!language && $0 ~ /^(c|cpp)[[:space:]]*\{$/) {
                sub(/[[:space:]]*\{$/, "")
                language = $0
            } else if (language && !field && $0 ~ /^(source|exportedHeaders)[[:space:]]*\{$/) {
                sub(/[[:space:]]*\{$/, "")
                field = $0
            } else if (field && $1 == "srcDir") {
                if (NF == 4 && $3 == "+" && ($2 in variables)) dir = variables[$2] literal($4)
                else if (NF == 2) dir = literal($2)
                else fail("unsupported srcDir: " $0)
                if (!(dir in directories)) fail("missing directory: " dir)
                dirs[++dir_count] = dir
            } else if (field == "source" && $1 == "include") {
                sub(/^include[[:space:]]+/, "")
                patterns[++pattern_count] = literal($0)
            } else fail("unsupported source declaration: " $0)
        }
        END {
            if (failed) exit 1
            if (!complete || !have_sources) fail("missing or incomplete native source set")
            print "  {"
            print "    name = \"" target "\""
            print "    module = \"" module "\""
            write_list("include_dirs", headers)
            write_list("sources", sources)
            print "  },"
        }
    ' "$work/tree" "$module/$manifest"
)

{
    printf '# Generated by util/update_ghidra_sources.sh.\n\nghidra_native_tools = [\n'
    write_tool Ghidra/Features/Decompiler buildNatives.gradle decompile
    write_tool Ghidra/Features/Decompiler buildNatives.gradle sleigh
    write_tool Ghidra/Features/FileFormats buildNatives.gradle lzfse
    write_tool GPL/DemanglerGnu build.gradle demangler_gnu_v2_24
    write_tool GPL/DemanglerGnu build.gradle demangler_gnu_v2_41
    printf ']\n'
} > "$work/sources.gni"

if ! cmp -s "$work/sources.gni" "$output"; then
    chmod 644 "$work/sources.gni"
    mv -f "$work/sources.gni" "$output"
fi
