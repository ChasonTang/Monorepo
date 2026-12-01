#!/usr/bin/env bash
# Import the five native tools from an extracted Ghidra source archive.
set -euo pipefail
export LC_ALL=C
if [ "$#" -ne 2 ]; then
    printf 'Usage: %s <extracted-ghidra-source> <new-snapshot-directory>\n' "$0" >&2
    exit 2
fi
adapter=$(cd "$(dirname "$0")/../ghidra" && pwd -P)
upstream=$(cd "$1" && pwd -P)
parent=$(cd "$(dirname "$2")" && pwd -P)
snapshot="$parent/$(basename "$2")"
# Reserve a fresh directory. A failed import leaves the working tree intact.
mkdir "$snapshot"
trap 'rm -rf "$snapshot"' EXIT
trap 'exit 1' HUP INT TERM
scratch="$snapshot/.import"
mkdir "$scratch" "$snapshot/gn"
cd "$upstream"

write_tool() {
    local module=$1 manifest=$2 target=$3
    (
        cd "$module"
        find . -type d | sed 's/^/d /'
        find . -type f | sed 's/^/f /'
    ) | sort > "$scratch/paths"

    awk -v module="$module" -v target="$target" -v copy_list="$scratch/files" '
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
        # Resolve includes such as cpp/../zlib/zlib.h within the module.
        function lookup(dir, name,    parts, stack, n, depth, i, path) {
            if (name ~ /^\//) return ""
            n = split(dir "/" name, parts, "/")
            for (i = 1; i <= n; i++) {
                if (parts[i] == "" || parts[i] == ".") continue
                if (parts[i] == "..") {
                    if (!depth) return ""
                    depth--
                } else stack[++depth] = parts[i]
            }
            path = stack[1]
            for (i = 2; i <= depth; i++) path = path "/" stack[i]
            return (path in available) ? path : ""
        }
        function enqueue(path) {
            if (path in seen) return
            if (path !~ /\.(c|cc|cpp|cxx|h|hh|hpp|hxx|inc|inl|ipp|tcc)$/)
                fail("unexpected native source or header: " path)
            seen[path] = 1
            queue[++queued] = path
        }
        function collect_files(    i, k, file, dir, input, status, line, rest, name, local_file) {
            for (i = 1; i <= path_count; i++) {
                if (paths[i] in sources) enqueue(paths[i])
                if (paths[i] in headers) search_dirs[++search_count] = paths[i]
            }
            # Follow local includes in every preprocessor branch so the snapshot
            # also contains headers selected by other target platforms.
            for (i = 1; i <= queued; i++) {
                file = queue[i]
                print module "/" file >> copy_list
                dir = file
                sub(/\/?[^\/]+$/, "", dir)
                input = module "/" file
                comment = 0
                while ((status = (getline line < input)) > 0) {
                    while (sub(/\\\r?$/, "", line)) {
                        if ((getline rest < input) <= 0) fail("incomplete line in " file)
                        line = line rest
                    }
                    line = uncomment(line)
                    if (!sub(/^[[:space:]]*#[[:space:]]*include[[:space:]]*/, "", line)) continue
                    if (!match(line, /^"[^"]+"|^<[^>]+>/))
                        fail("unsupported #include in " file ": " line)
                    name = substr(line, 2, RLENGTH - 2)
                    local_file = (substr(line, 1, 1) == "\"") ? lookup(dir, name) : ""
                    for (k = 1; !local_file && k <= search_count; k++)
                        local_file = lookup(search_dirs[k], name)
                    if (local_file) enqueue(local_file)
                }
                if (status < 0) fail("cannot read " input)
                close(input)
            }
            close(copy_list)
        }
        FILENAME == ARGV[1] {
            path = substr($0, 5)  # Strip the type and leading "./".
            if ($1 == "d") directories[path] = 1
            else {
                files[++file_count] = path
                available[path] = 1
            }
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
            collect_files()
            print "  {"
            print "    name = \"" target "\""
            print "    module = \"" module "\""
            write_list("include_dirs", headers)
            write_list("sources", sources)
            print "  },"
        }
    ' "$scratch/paths" "$module/$manifest"
}

{
    printf '# Generated by util/update_ghidra_sources.sh.\n\nghidra_native_tools = [\n'
    write_tool Ghidra/Features/Decompiler buildNatives.gradle decompile
    write_tool Ghidra/Features/Decompiler buildNatives.gradle sleigh
    write_tool Ghidra/Features/FileFormats buildNatives.gradle lzfse
    write_tool GPL/DemanglerGnu build.gradle demangler_gnu_v2_24
    write_tool GPL/DemanglerGnu build.gradle demangler_gnu_v2_41
    printf ']\n'
} > "$snapshot/gn/sources.gni"

sort -u "$scratch/files" > "$scratch/import"
rsync -a --files-from="$scratch/import" ./ "$snapshot/"
cp "$adapter/BUILD.gn" "$adapter/LICENSE" "$snapshot/"
rm -r "$scratch"
trap - EXIT
