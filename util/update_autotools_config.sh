#!/bin/sh
# Generate configuration for the five Apple targets and, on Linux, Linux x64.
# Usage: ./util/update_autotools_config.sh {c-ares|ngtcp2|icu|all} [--check]
set -eu

usage() {
    printf 'Usage: ./util/update_autotools_config.sh {c-ares|ngtcp2|icu|all} [--check]\n'
}

fail() {
    printf 'update_autotools_config: %s\n' "$*" >&2
    exit 1
}

if [ "$#" -eq 1 ] && { [ "$1" = --help ] || [ "$1" = -h ]; }; then
    usage
    exit 0
fi
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || fail "expected a project and optional --check; see --help"
REQUESTED_PROJECT="$1"
case "$REQUESTED_PROJECT" in
    c-ares|ngtcp2|icu) PROJECTS="$REQUESTED_PROJECT" ;;
    all) PROJECTS='ngtcp2 c-ares icu' ;;
    *) fail "unknown project: $REQUESTED_PROJECT" ;;
esac
CHECK=0
if [ "$#" -eq 2 ]; then
    case "$2" in
        --check) CHECK=1 ;;
        --help|-h) usage; exit 0 ;;
        *) fail "unknown option: $2" ;;
    esac
fi

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$REPO_ROOT"
export LC_ALL=C
CLANG_BIN="$REPO_ROOT/tool/clang/bin"
state=$(mktemp -d "${TMPDIR:-/tmp}/autotools-config.XXXXXX")
TEMP_FILE=
trap 'rm -rf "$state"; if [ -n "$TEMP_FILE" ]; then rm -f "$TEMP_FILE"; fi' 0
trap 'exit 1' HUP INT TERM

# Keep triples and deployment versions in sync with build/toolchain/BUILD.gn.
cat > "$state/targets" <<'TARGETS'
mac_arm64|arm64-apple-macos11.0|MacOSX.sdk
mac_x64|x86_64-apple-macos10.15|MacOSX.sdk
ios_arm64|arm64-apple-ios15.0|iPhoneOS.sdk
ios_sim_arm64|arm64-apple-ios15.0-simulator|iPhoneSimulator.sdk
ios_sim_x64|x86_64-apple-ios15.0-simulator|iPhoneSimulator.sdk
TARGETS
APPLE_NAMES=$(cut -d '|' -f 1 "$state/targets")
tools='clang clang++ ld64.lld llvm-ar llvm-ranlib llvm-nm llvm-strip'
HOST_OS=$(uname -s)
HOST_CPU=$(uname -m)
case "$HOST_OS/$HOST_CPU" in
    Darwin/x86_64) native_name=mac_x64 ;;
    Linux/x86_64)
        native_name=linux_x64
        printf '%s\n' 'linux_x64|x86_64-unknown-linux-gnu|linux-amd64-sysroot' >> "$state/targets"
        tools="$tools ld.lld"
        ;;
    *) fail "unsupported host $HOST_OS/$HOST_CPU (expected x86_64 macOS or Linux)" ;;
esac
TARGET_NAMES=$(cut -d '|' -f 1 "$state/targets")
while IFS='|' read -r name triple sdk; do
    if [ "$name" = "$native_name" ]; then
        native_triple=$triple
        native_sdk=$sdk
    fi
    [ -d "build/sdk/$sdk" ] || fail "missing build/sdk/$sdk; see README.md"
done < "$state/targets"
for tool in $tools; do
    [ -x "$CLANG_BIN/$tool" ] || fail "missing tool/clang/bin/$tool; sync artifacts.lock as described in README.md"
done
case "$REQUESTED_PROJECT" in
    icu|all) [ -x /usr/bin/make ] || fail "ICU requires GNU make; see README.md" ;;
esac

# Do not inherit SDKROOT, flags, CONFIG_SITE or cached probes from the shell.
clean_env() {
    env -i HOME="$HOME" LC_ALL=C "PATH=$CLANG_BIN:/usr/bin:/bin:/usr/sbin:/sbin" \
        CONFIG_SITE=/dev/null PKG_CONFIG=/usr/bin/false "$@"
}
if [ "$HOST_OS" = Linux ]; then
    darwin_runtime="$REPO_ROOT/tool/darwin-runtime"
    [ -d "$darwin_runtime/lib/darwin" ] || fail "missing $darwin_runtime/lib/darwin; see README.md"
    clang_resource_dir=$(clean_env "$CLANG_BIN/clang" -print-resource-dir)
fi

configure_target() (
    name=$1 triple=$2 sdk=$3
    shift 3
    work="$RUN_DIR/$name"
    sysroot="$REPO_ROOT/build/sdk/$sdk"
    case "$sdk" in
        *.sdk)
            host="${triple%%-*}-apple-darwin"
            platform_flags="--target=$triple -isysroot $sysroot"
            cxx_flags="-stdlib=libc++ -nostdinc++ -isystem $sysroot/usr/include/c++/v1"
            link_flags="-fuse-ld=lld"
            if [ "$HOST_OS" = Linux ]; then
                # The Darwin runtime package supplies libraries only.
                link_flags="$link_flags -resource-dir $darwin_runtime -isystem $clang_resource_dir/include"
            fi
            linker="$CLANG_BIN/ld64.lld"
            ;;
        *)
            host=$triple
            platform_flags="--target=$triple --sysroot=$sysroot --gcc-toolchain=$sysroot/usr -fPIC"
            cxx_flags="-stdlib=libstdc++"
            link_flags="-fuse-ld=lld --rtlib=compiler-rt --unwindlib=libgcc"
            linker="$CLANG_BIN/ld.lld"
            ;;
    esac
    if [ "$PROJECT" = icu ]; then
        # ICU generates make variables and data rules as well as icudefs.mk.
        if [ "$name" = native ]; then
            host=$BUILD_TRIPLE
        else
            set -- "--with-cross-build=$ICU_CROSS_ROOT" "$@"
        fi
    else
        set -- --no-create "$@"
    fi
    set -- /bin/sh "$REPO_ROOT/$CONFIGURE_SCRIPT" --cache-file=/dev/null \
        "--host=$host" "--build=$BUILD_TRIPLE" "$@"
    # On a case-insensitive volume Clang's endian.h wrapper can include the
    # iOS SDK's Endian.h. Use the SDK's sys/endian.h for every Apple target.
    case "$PROJECT/$sdk" in
        ngtcp2/*.sdk) set -- ac_cv_header_endian_h=no "$@" ;;
    esac
    mkdir -p "$work"
    printf 'Configuring %s / %s...\n' "$PROJECT" "$name"
    cd "$work"
    clean_env \
        CC="$CLANG_BIN/clang $platform_flags" CXX="$CLANG_BIN/clang++ $platform_flags $cxx_flags" \
        CFLAGS="-O2 -std=gnu17" CXXFLAGS=-O2 CPPFLAGS= LIBS= \
        LDFLAGS="$link_flags" LD="$linker" \
        AR="$CLANG_BIN/llvm-ar" RANLIB="$CLANG_BIN/llvm-ranlib" \
        NM="$CLANG_BIN/llvm-nm" STRIP="$CLANG_BIN/llvm-strip" \
        "$@" >configure.log 2>&1 &&
        clean_env /bin/sh ./config.status $CONFIG_HEADERS >>configure.log 2>&1 ||
        fail "$PROJECT/$name failed; see $work/configure.log and config.log"
    for header in $CONFIG_HEADERS; do
        [ -s "$header" ] || fail "configure did not generate $work/$header"
    done
    if [ "$PROJECT" = c-ares ]; then
        for macro in CARES_THREADS CARES_SYMBOL_HIDING; do
            awk -v macro="$macro" '
                $1 == "#define" && $2 == macro && $3 == "1" { found = 1 }
                END { exit !found }
            ' src/lib/ares_config.h || fail "$name: requested feature missing: $macro"
        done
    fi
    if [ "$PROJECT" = icu ] && [ "$name" != native ]; then
        clean_env "$REPO_ROOT/util/icu_gn.sh" config --build-dir "$work" \
            --output "$work/config.gni" --data-output "$work/icudata.S"
    fi
)

queue_output() {
    printf '%s\n%s\n' "$1" "$2" >> "$state/outputs"
}

group_cares_config() (
    header=src/lib/ares_config.h
    {
        printf '# Generated by util/update_autotools_config.sh c-ares. Do not edit.\n'
        printf '# ares_config.h is grouped by identical contents.\n'
        printf 'cares_config_dirs = {\n'
    } > "$RUN_DIR/targets.gni"
    for name in $APPLE_NAMES; do
        members=
        for other in $APPLE_NAMES; do
            if cmp -s "$RUN_DIR/$name/$header" "$RUN_DIR/$other/$header"; then
                members="${members:+$members }$other"
            fi
        done
        case "$members" in
            'mac_arm64 mac_x64 ios_arm64 ios_sim_arm64 ios_sim_x64') directory=apple ;;
            'mac_arm64 mac_x64') directory=mac ;;
            'ios_arm64 ios_sim_arm64 ios_sim_x64') directory=ios ;;
            'ios_sim_arm64 ios_sim_x64') directory=ios_sim ;;
            *) directory=$(printf '%s\n' "$members" | sed 's/ /_and_/g') ;;
        esac
        if [ "$name" = "${members%% *}" ]; then
            queue_output "$RUN_DIR/$name/$header" "$CONFIG_DIR/$directory/${header##*/}"
            printf '  %s/%s: %s\n' "$directory" "${header##*/}" "$members"
        fi
        printf '  %s = "//%s/%s"\n' "$name" "$CONFIG_DIR" "$directory" >> "$RUN_DIR/targets.gni"
    done
    printf '  linux_x64 = "//%s/linux"\n}\n' "$CONFIG_DIR" >> "$RUN_DIR/targets.gni"
)

for PROJECT in $PROJECTS; do
    CONFIG_DIR="$PROJECT/gn/config"
    CONFIGURE_SCRIPT="$PROJECT/configure"
    case "$PROJECT" in
        icu)
            CONFIGURE_SCRIPT=icu/source/configure
            CONFIG_GUESS=icu/source/config.guess
            CONFIG_HEADERS=icudefs.mk
            set -- --enable-shared --enable-static --disable-tests --disable-samples \
                --disable-extras --with-data-packaging=library
            ;;
        ngtcp2)
            CONFIG_GUESS=ngtcp2/config.guess
            CONFIG_HEADERS=config.h
            # The BoringSSL probe selects an Automake target. GN uses config.h
            # and builds the adapter directly from crypto/boringssl.
            set -- --enable-lib-only --disable-cryptotest --disable-dependency-tracking \
                --without-openssl --without-gnutls --without-boringssl --without-picotls \
                --without-wolfssl --without-jemalloc --without-libnghttp3 --without-libev \
                --without-libbrotlienc --without-libbrotlidec
            ;;
        c-ares)
            CONFIG_GUESS=c-ares/config/config.guess
            CONFIG_HEADERS='src/lib/ares_config.h include/ares_build.h'
            set -- --disable-tests --disable-dependency-tracking --disable-maintainer-mode \
                --disable-code-coverage --enable-shared --enable-static --enable-symbol-hiding \
                --enable-cares-threads
            ;;
    esac
    [ -f "$CONFIGURE_SCRIPT" ] && [ -f "$CONFIG_GUESS" ] || fail "missing $PROJECT configure inputs"
    BUILD_TRIPLE=$(clean_env /bin/sh "$CONFIG_GUESS")
    mkdir -p "out/$PROJECT-config"
    RUN_DIR=$(mktemp -d "$REPO_ROOT/out/$PROJECT-config/run.XXXXXX")
    printf 'Configure outputs and logs: %s\n' "${RUN_DIR#"$REPO_ROOT/"}"
    if [ "$PROJECT" = icu ]; then
        configure_target native "$native_triple" "$native_sdk" "$@"
        clean_env /usr/bin/make -s -C "$RUN_DIR/native" config/icucross.mk config/icucross.inc
        ICU_CROSS_ROOT="$RUN_DIR/native"
    fi
    while IFS='|' read -r name triple sdk; do
        configure_target "$name" "$triple" "$sdk" "$@" </dev/null
    done < "$state/targets"
    if [ "$PROJECT" = icu ]; then
        for name in $TARGET_NAMES; do
            queue_output "$RUN_DIR/$name/config.gni" "$CONFIG_DIR/$name.gni"
            queue_output "$RUN_DIR/$name/icudata.S" "$PROJECT/gn/data/$name.S"
        done
    elif [ "$PROJECT" = c-ares ]; then
        # ares.h includes this header from its own directory.
        for name in $TARGET_NAMES; do
            if ! cmp -s "$RUN_DIR/mac_arm64/include/ares_build.h" "$RUN_DIR/$name/include/ares_build.h"; then
                diff -u "$RUN_DIR/mac_arm64/include/ares_build.h" "$RUN_DIR/$name/include/ares_build.h" || [ "$?" -eq 1 ]
                fail "c-ares public headers differ; reconcile target differences before overwriting include/ares_build.h"
            fi
        done
        if [ "$HOST_OS" = Linux ]; then
            queue_output "$RUN_DIR/linux_x64/src/lib/ares_config.h" "$CONFIG_DIR/linux/ares_config.h"
        elif [ -f "$CONFIG_DIR/linux/ares_config.h" ] &&
            ! cmp -s "$RUN_DIR/mac_arm64/include/ares_build.h" "$PROJECT/include/ares_build.h"; then
            fail "$PROJECT/include/ares_build.h changed; regenerate on Linux x64 to verify the shared header on all six targets"
        fi
        queue_output "$RUN_DIR/mac_arm64/include/ares_build.h" "$PROJECT/include/ares_build.h"
        group_cares_config
        queue_output "$RUN_DIR/targets.gni" "$CONFIG_DIR/targets.gni"
    else
        for name in $APPLE_NAMES; do
            if ! cmp -s "$RUN_DIR/mac_arm64/config.h" "$RUN_DIR/$name/config.h"; then
                diff -u "$RUN_DIR/mac_arm64/config.h" "$RUN_DIR/$name/config.h" || [ "$?" -eq 1 ]
                fail "ngtcp2 Apple configs differ; split the config groups and update the GN adapter"
            fi
        done
        queue_output "$RUN_DIR/mac_arm64/config.h" "$CONFIG_DIR/apple/config.h"
        if [ "$HOST_OS" = Linux ]; then
            queue_output "$RUN_DIR/linux_x64/config.h" "$CONFIG_DIR/linux/config.h"
        fi
    fi
done

# Complete all probes and grouping before replacing any tracked output.
STALE=0
while IFS= read -r generated && IFS= read -r output; do
    if cmp -s "$generated" "$output"; then
        printf '%s is up to date.\n' "$output"
    elif [ "$CHECK" -eq 1 ]; then
        actual="$output"
        [ -e "$actual" ] || actual=/dev/null
        diff -u -L "$output" -L "$output (generated)" "$actual" "$generated" || [ "$?" -eq 1 ]
        STALE=1
    else
        mkdir -p "$(dirname "$output")"
        TEMP_FILE="$(mktemp "$output.XXXXXX")"
        cp "$generated" "$TEMP_FILE"
        chmod 644 "$TEMP_FILE"
        mv -f "$TEMP_FILE" "$output"
        TEMP_FILE=
        printf 'Updated %s.\n' "$output"
    fi
done < "$state/outputs"
[ "$STALE" -eq 0 ] || fail "Run ./util/update_autotools_config.sh $REQUESTED_PROJECT to update the configuration."
