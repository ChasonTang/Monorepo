## Requirements

- GN builds require an **x86_64 macOS or Linux** host. On macOS, install the
  Command Line Tools for Xcode (`xcode-select --install`). Full Xcode is
  recommended for macOS development.
- The artifact scripts on **Linux** require `git`, `curl`, `ca-certificates`,
  `unzip`, and `xz`.

  ```sh
  apt-get install --no-install-recommends git curl ca-certificates unzip xz-utils
  ```

- Regenerating ICU configuration during an upgrade requires GNU make. On
  Debian, install it with `apt-get install --no-install-recommends make`.
  On macOS, the Xcode Command Line Tools provide `make`.

- Static analysis also requires Python 3.8 or newer for the bundled LLVM
  runner. On Debian, install it with
  `apt-get install --no-install-recommends python3`. The optional Odin scope
  checks and `docs/rfc_lint.py` also use Python.

## Quick Start

ARTIFACT_STORE is the path to the local bare Git repository containing the
artifacts pinned in `artifacts.lock`.

The Linux sysroot contains headers whose names differ only in case. If your
macOS checkout is on a case-insensitive filesystem, mount a case-sensitive
volume at `build/sdk` before syncing. See [macOS SDK volume](#macos-sdk-volume).

```bash
git submodule update --init --recursive
./util/sync_artifacts.sh --store ARTIFACT_STORE artifacts.lock
./tool/gn/gn gen out --check
./tool/ninja/ninja -C out
```

### macOS SDK volume

Run these commands in Terminal from the repository root. In `diskutil apfs list`,
find the `APFS Container Reference` of the container that will hold the SDKs and
substitute it for `CONTAINER_ID`. To use the checkout's own APFS container,
match the device shown by `df -P .` to its volume in that listing. The new volume
uses space from the container on demand.

| Action | Command |
| --- | --- |
| Create the case-sensitive volume once | `diskutil apfs addVolume CONTAINER_ID APFSX MonorepoSDK` |
| Mount before syncing or building, including after a restart | `./util/mount_sdk.sh` |
| Unmount and keep the SDKs, for example before moving the checkout | `diskutil unmount "$PWD/build/sdk"` |

The first mount needs an empty or absent `build/sdk`. If it already contains
SDKs, move them aside before mounting and copy them back afterward.

To permanently delete the volume and **all files on it**, locate `MonorepoSDK`
under its container in `diskutil apfs list`. Substitute the UUID from its
`Volume` line for `SDK_VOLUME_UUID`. This lookup also works after unmounting.

```sh
diskutil apfs deleteVolume SDK_VOLUME_UUID
```

## Build Arguments

GN detects the build host. The target matrix covers `host_os="mac"` and
`host_os="linux"`, both with `host_cpu="x64"`.

| Build host | macOS | iOS Simulator | iOS device | Linux | Total targets |
| ---------- | ----- | ------------- | ---------- | ----- | ------------- |
| macOS x64 | x64, arm64 | x64, arm64 | arm64 | — | 5 |
| Linux x64 | x64, arm64 | x64, arm64 | arm64 | x64 | 6 |

Pass build arguments to `./tool/gn/gn gen` with `--args=`. Defaults and
validation are in [build/BUILDCONFIG.gn](build/BUILDCONFIG.gn).

| Argument             | Default | Effect |
| -------------------- | ------- | ------ |
| `is_debug`           | `true` | Set to `false` for ThinLTO and link-time size optimization. |
| `is_component_build` | `is_debug` | `true` builds shared component libraries (Debug default). `false` builds static component libraries (Release default). |
| `is_asan`            | `false` | Enable AddressSanitizer for macOS and Linux targets. iOS device and simulator targets ignore this setting. |
| `target_os`          | `host_os` (`"mac"` or `"linux"`) | Select `"mac"` or `"ios"` on either host. Linux x64 hosts also support `"linux"`. |
| `target_environment` | `"simulator"` on iOS, `""` otherwise | Applies only to iOS. Select `"simulator"` or `"device"`. |
| `target_cpu`         | `"arm64"` for iOS devices, otherwise `host_cpu` (`"x64"`) | Select an architecture listed for the build host and target platform above. |

c-ares is always built as a shared library, independently of `is_component_build`.
Include the c-ares shared library in deployments that use it.

The bundled macOS ASan runtime requires macOS 11.0+, so x64 ASan builds may
warn about the 10.15 deployment target.

## Cross-compilation

Both x86_64 hosts can target macOS (x86_64 or ARM64), iOS devices (ARM64),
and iOS Simulator (x86_64 or ARM64). The Apple SDKs are in
`build/sdk/{MacOSX,iPhoneOS,iPhoneSimulator}.sdk/`.

```bash
./tool/gn/gn gen out/mac --check --args='target_os="mac" target_cpu="arm64"'
./tool/gn/gn gen out/ios --check --args='target_os="ios" target_environment="device"'
./tool/gn/gn gen out/ios_sim --check --args='target_os="ios" target_environment="simulator" target_cpu="arm64"'
./tool/gn/gn gen out/ios_sim_x64 --check --args='target_os="ios"'
```

Build with `./tool/ninja/ninja -C {BUILD_DIR}`, substituting your output directory.
The minimum deployment versions are macOS 10.15 (x64), macOS 11.0 (arm64),
and iOS 15.0.

## Compiler Defaults

Defaults: GNU C17 (`gnu17`), GNU C++17 (`gnu++17`), warnings as errors, hidden
symbols, and disabled C++ RTTI/exceptions. Append per-target overrides as needed:

```gn
configs += [ "//build:rtti" ]                # Enable C++ RTTI.
configs += [ "//build:exceptions" ]          # Enable C++ exceptions.
configs += [ "//build:visibility_default" ]  # Restore default and inline visibility.
```

Overrides affect only the target's own sources. Use `configs +=`: configs can
override flags set directly on a target.

Objective-C and Objective-C++ use ARC by default. Targets can disable it with
`cflags_objc = [ "-fno-objc-arc" ]` for `.m` sources and
`cflags_objcc = [ "-fno-objc-arc" ]` for `.mm` sources.

Apple targets use Clang's builtin headers and the SDK's `usr/include/c++/v1`
headers. Both build hosts link the system libc++ with `ld64.lld` and
`-dead_strip_dylibs` and pass `-resource-dir` pointing to `tool/darwin-runtime`.
The `clang/mac-arm64` compiler-rt archives there provide the ARM64 SME helper
`__arm_sme_state` missing from the pinned `clang/mac-amd64` archives.

Linux x64 targets use the Bullseye sysroot's GCC 10 headers and libstdc++,
Clang's compiler-rt builtins, and the sysroot's libgcc_s for unwinding.
`ld.lld` uses `--as-needed` to omit unused shared-library dependencies.

## Formatting and Static Analysis

For routine local checks, use the GN build initialized in Quick Start.

```sh
./format.sh    # check formatting across all four projects
./tidy.sh      # build incrementally, then check staged source files
```

`./tidy.sh` builds the default Ninja target in `out`. The `BUILD_DIR` override
applies only to local runs. After Ninja succeeds, tidy checks staged `.c`,
`.cc`, and `.cpp` files in the active target. It takes paths from the Git index,
skips deleted files, and reads the remaining sources from the working tree.
A header-only change still goes through the build. CI analyzes project headers
through their translation units.

**Full tidy runs are slow. Leave them to the explicit CI commands below.**

| CI check | Supported hosts | Command | Coverage |
| --- | --- | --- | --- |
| Format | macOS x64 or Linux x64 | `./format.sh` | C/C++ sources and headers in `argcv`, `odin`, `ipsw`, and `catalina` |
| Tidy Linux x64 | Linux x64 | `./tidy.sh --ci linux-x64` | All compiled project sources and tests for the Linux target (`argcv`, `odin`) |
| Tidy macOS x64 | macOS x64 or Linux x64 | `./tidy.sh --ci macos-x64` | All compiled project sources and tests for the macOS target (all four projects) |

Each CI tidy run deletes and recreates its target's dedicated directory,
`out/tidy-linux-x64` or `out/tidy-macos-x64`. It generates a GN Debug
component build, compiles the `default` and `tests` targets with Ninja, then
runs the full analysis after the build succeeds. Runs for the same target in
one checkout wait for each other. The two CI configurations cover the Linux
and Darwin backends and the Catalina x64 compatibility libraries. Code specific
to iOS, arm64, or a release configuration needs a build for that target.

Format uses the bundled `clang-format`. GN exports `compile_commands.json`
for LLVM's bundled `run-clang-tidy` during normal build generation. Set `JOBS`
to limit parallelism for both Ninja and tidy. Every reported tidy warning
fails the check.

Use `// NOLINT(check-name)` on the diagnostic line or
`// NOLINTNEXTLINE(check-name)` immediately above it. The formatter preserves
the corresponding physical line. For a statement with diagnostics on multiple
lines, enclose just that statement with matching `NOLINTBEGIN(check-name)` and
`NOLINTEND(check-name)` comments. Its body can still be formatted normally.

## Adding a Component

1. Create `your_component/BUILD.gn` and add its target to the root `BUILD.gn`'s
   `default` group. Import `//build/component.gni` and use `component()` for
   libraries that should be `shared_library` when `is_component_build=true`
   and `static_library` when `is_component_build=false`.
2. Declare `deps`; use `public_deps` when consumers need dependency headers.
   List exported headers in `public` and private headers in `sources`.
3. Annotate public API declarations with a component-specific export macro.
4. Use repository-relative includes, such as `"argcv/argcv.h"`.
5. Add `//your_component/*` to `check_targets` in `.gn` for header checks.

GN does not evaluate preprocessor guards. For false positives from conditional
test includes or wrappers including production `.c` files, add a per-include
`nogncheck` with an explanation; keep target header checking enabled.

With the repository's `-fvisibility=hidden`, an ordinary C function exported
from a shared library on Linux, macOS, or iOS needs default visibility in the
source file that defines it. Including the annotated API declaration before
the definition is sufficient. A caller can use a plain function declaration,
so the shared-library define can go directly on the library target.

```gn
import("//build/component.gni")

component("your_component") {
  sources = [ "your_component.c" ]
  public = [ "your_component.h" ]

  if (is_component_build) {
    defines = [ "YOUR_COMPONENT_SHARED_LIBRARY" ]
  }
}
```

For example, `your_component.h` can define the export macro alongside the
public functions it declares.

```c
#if defined(YOUR_COMPONENT_SHARED_LIBRARY)
#define YOUR_COMPONENT_EXPORT __attribute__((visibility("default")))
#else
#define YOUR_COMPONENT_EXPORT
#endif

YOUR_COMPONENT_EXPORT int your_component_version(void);
```

Leave `YOUR_COMPONENT_SHARED_LIBRARY` undefined in static builds because the
header tests it with `defined`. Use `public_configs` for settings consumers
need, such as default visibility on a C++ exception type thrown across library
boundaries. Both `argcv` library targets set `ARGCV_SHARED_LIBRARY` through
the same private config. See [argcv/BUILD.gn](argcv/BUILD.gn).
