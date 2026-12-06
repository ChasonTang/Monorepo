## Requirements

- GN builds require an **x86_64 macOS or Linux** host. On macOS, install the
  Command Line Tools for Xcode (`xcode-select --install`). Full Xcode is
  recommended for macOS development.
- The artifact scripts on **Linux** require `git`, `curl`, `ca-certificates`,
  `unzip`, and `xz`.

  ```sh
  apt-get install --no-install-recommends git curl ca-certificates unzip xz-utils
  ```

## Quick Start

ARTIFACT_STORE is the path to the local bare Git repository containing the
artifacts pinned in `artifacts.lock`.

```bash
git submodule update --init --recursive
./util/sync_artifacts.sh --store ARTIFACT_STORE artifacts.lock
./tool/gn/gn gen out --check
./tool/ninja/ninja -C out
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
| `is_asan`            | `false` | Enable AddressSanitizer for macOS or Linux targets. |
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

C++ targets, including mixed C/C++ targets, automatically link libc++ from
the Apple SDK or libstdc++ from the Linux sysroot. Available library features
depend on the target SDK or sysroot.

## Tests

For native tests, ensure `python3` and `openssl` are on `PATH` for test helpers
and TLS fixture generation:

```bash
./tool/gn/gn gen out --check
./tool/ninja/ninja -C out tests
./out/odin_unittests
./out/argcv_unittests
```

The `tests` target also builds Odin's CLI artifacts and generates TLS fixtures
under `out/gen/thor/odin_test_certs/`.

## Formatting and Static Analysis

These checks cover `argcv/`, `odin/`, `ipsw/`, and `catalina/`, using bundled
tools and the root `.clang-format` / `.clang-tidy` rules.

`tidy.sh` requires `python3` for its Clang-Tidy runner. The optional Odin scope
checks and `docs/rfc_lint.py` also require `python3`; the default build does not.

For local source/header changes (`.c`, `.cc`, `.cpp`, `.h`, `.hpp`), stage the
intended files and prefer `./tidy.sh --staged`. Configuration, script, and
documentation-only changes do not need Tidy.

```bash
./tidy.sh --staged
JOBS=12 BUILD_DIR=out ./tidy.sh --staged # optional overrides
```

`JOBS` defaults to the logical CPU count and `BUILD_DIR` to `out/` relative to
the repository root. Use an existing build directory appropriate for the change.
Analysis uses working-tree contents. The command may first compile missing or
outdated objects; it does not run unit tests. GN configuration edits are allowed;
other sources rebuilt by accompanying GN edits may also be checked.

Full analysis with `./tidy.sh` is normally reserved for the CI gate and can take
over 10 minutes. If a local Tidy run reports an error, note the reason and skip
Tidy for that change; do not automatically switch to a full run. Report the
check as skipped or failed, not passed.

| Error | Reason |
| ----- | ------ |
| `not executable` | A required local tool is missing or cannot be executed. |
| GN or Ninja exits with an error | The selected build cannot be generated or compiled; see the preceding diagnostics. |
| `no compilation unit covers staged path(s)` | A staged source is outside the selected build, or a header has no compiled consumer there. |
| clang-tidy reports warnings or errors | The analyzer found issues in the selected code; retain the diagnostics when reporting the failed check. |

Other checks are available when relevant:

```bash
./format.sh        # format project C/C++ files in place
./tool/gn/gn check out # check header dependencies in an existing build
```

## Adding a Component

1. Create `your_component/BUILD.gn` and add its target to the root `BUILD.gn`'s
   `default` group. Import `//build/component.gni` and use `component()` for
   libraries that should be `shared_library` when `is_component_build=true`
   and `static_library` when `is_component_build=false`.
2. Declare `deps`; use `public_deps` when consumers need dependency headers.
   List exported headers in `public` and private headers in `sources`.
3. Add an export macro in a public `export.h` and configure it through
   `public_configs`, as shown below.
4. Use repository-relative includes, such as `"argcv/argcv.h"`.
5. Add `//your_component/*` to `check_targets` in `.gn` for header checks.

GN does not evaluate preprocessor guards. For false positives from conditional
test includes or wrappers including production `.c` files, add a per-include
`nogncheck` with an explanation; keep target header checking enabled.

Put settings required by public headers in `public_configs` and
implementation-only settings in `configs`. Use a component-specific macro
and config name, following [argcv/BUILD.gn](argcv/BUILD.gn):

```gn
config("your_component_public_config") {
  # Match the shared-library branch of //build/component.gni.
  if (is_component_build) {
    defines = [ "YOUR_COMPONENT_SHARED_LIBRARY" ]
  }
}
```

Attach the config to each component target exposing these headers:

```gn
public_configs = [ ":your_component_public_config" ]
```

Include `export.h` from public headers and annotate API declarations with
`YOUR_COMPONENT_EXPORT`. Follow [argcv/export.h](argcv/export.h):

```c
#if defined(YOUR_COMPONENT_SHARED_LIBRARY)
#define YOUR_COMPONENT_EXPORT __attribute__((visibility("default")))
#else
#define YOUR_COMPONENT_EXPORT
#endif
```

Match the macro condition to the shared-library branch of
[component.gni](build/component.gni). Leave `YOUR_COMPONENT_SHARED_LIBRARY`
undefined in static builds; do not define it as `0`.
