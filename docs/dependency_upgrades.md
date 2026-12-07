# Dependency upgrades

GN, Ninja, and Clang are pinned to the versions in **Flutter 3.50.2**. For an
upgrade, substitute values from the target Flutter release in the commands below.
Find the artifact tags and install directories for each host in [artifacts.lock](../artifacts.lock).

Run the commands from the repository root. Set `store` to the path of an existing
local bare SHA-1 Git repository and publish the dependencies that changed.

```sh
store="$HOME/Downloads/artifacts.git"
```

## Publish GN, Ninja, Clang, and the Darwin runtime

Copy the full CIPD locators for `gn/gn/${{platform}}` and
`infra/3pp/tools/ninja/${{platform}}` and the value of `clang_version` from the
target release's [DEPS](https://github.com/flutter/flutter/blob/3.50.2/DEPS).

```sh
gn='git_revision:81b24e01531ecf0eff12ec9359a555ec3944ec4e'
ninja='version:2@1.11.1.chromium.4'
clang='git_revision:07d67299a15ce03b053736e2d31a668ee0576987'

./util/publish_cipd_tool.sh --store "$store" gn "$gn"
./util/publish_cipd_tool.sh --store "$store" ninja "$ninja"
./util/publish_cipd_tool.sh --store "$store" clang "$clang"
./util/publish_cipd_tool.sh --store "$store" clang-mac-runtime-library "$clang"
```

Each GN, Ninja, or Clang invocation publishes both `mac-amd64` and `linux-amd64`.
Whenever Clang changes, publish `clang-mac-runtime-library` with the same locator.
The script extracts seven runtime libraries from `fuchsia/third_party/clang/mac-arm64`
and publishes them under `lib/darwin/` for the Linux host.

On a Clang upgrade, check the bundled `ld64.lld` source for LLVM commit
`788ea1105438bd866752d7758f4c305d4675e0cc` or an equivalent backport.
Once confirmed, add `-faddrsig` to `cflags` and `-Wl,--icf=safe` alongside
`-Wl,-dead_strip` in the macOS/iOS branch of `config("release")` and remove
the comment disabling ICF. See [LLVM #188400](https://github.com/llvm/llvm-project/pull/188400)
and [build/BUILD.gn](../build/BUILD.gn).

## Publish the Linux sysroot

Copy `Sha256Sum` from the `bullseye_amd64` entry in the target release's
[sysroots.json](https://github.com/flutter/flutter/blob/3.50.2/engine/src/build/linux/sysroot_scripts/sysroots.json).
If Flutter switches Debian releases, use the new amd64 entry and package name.

```sh
sysroot_sha256='36a164623d03f525e3dfb783a5e9b8a00e98e1ddd2b5cff4e449bd016dd27e50'
./util/publish_linux_sysroot.sh --store "$store" debian-bullseye-sysroot/linux-amd64 "$sysroot_sha256"
```

## Publish the Apple SDKs

### Select the Xcode build

1. Read the Engine revision at the target Flutter release tag in
   [bin/internal/engine.version](https://github.com/flutter/flutter/blob/3.50.2/bin/internal/engine.version).
2. At that revision, read `sdk_version` under `$flutter/osx_sdk` for the
   `Mac mac_host_engine` and `Mac mac_ios_engine` release tasks. Check each
   builder for overrides. See the [release tasks](https://github.com/flutter/flutter/blob/243fd893673d44defeb76ee3f6d310a5f386b419/engine/src/flutter/.ci.yaml),
   [macOS builder](https://github.com/flutter/flutter/blob/243fd893673d44defeb76ee3f6d310a5f386b419/engine/src/flutter/ci/builders/mac_host_engine.json)
   and [iOS builder](https://github.com/flutter/flutter/blob/243fd893673d44defeb76ee3f6d310a5f386b419/engine/src/flutter/ci/builders/mac_ios_engine.json).
3. Download the Xcode build matching `sdk_version`. For Flutter 3.50.2,
   use **Xcode 26.2 (17C52)**. [Apple Developer Downloads](https://developer.apple.com/download/all/)

### Locate the SDK directories

In the same shell where you set `store`, set `xcode_app` to the absolute path
of the downloaded Xcode.app. Resolve each SDK symlink to its directory.

```sh
set -e
xcode_app='/Applications/Xcode.app'
developer_dir="$xcode_app/Contents/Developer"
platforms="$developer_dir/Platforms"

macos_sdk=$(cd "$platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" && pwd -P)
ios_sdk=$(cd "$platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk" && pwd -P)
simulator_sdk=$(cd "$platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk" && pwd -P)
```

### Tag and publish each SDK

Read `Version` from `SDKSettings.json` or `SDKSettings.plist` in each SDK
directory. Look up the SDK's `ProductBuildVersion` using one of these methods.

| Available input | Build lookup |
| --- | --- |
| Runnable Xcode, all SDKs | Run `DEVELOPER_DIR="$developer_dir" xcodebuild -version -sdk` and read `ProductBuildVersion` in each SDK's output block. |
| Runnable Xcode, one SDK | Run `DEVELOPER_DIR="$developer_dir" xcrun --sdk iphoneos --show-sdk-build-version`. Use `macosx`, `iphoneos`, or `iphonesimulator`. |
| SDK directory on disk | Read `System/Library/CoreServices/SystemVersion.plist` inside the SDK. For the iOS device SDK on macOS, run `/usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' "$ios_sdk/System/Library/CoreServices/SystemVersion.plist"`. Read `ProductVersion` in the same file for the SDK version. |
| Xcode 26.2 bundle on disk | Read `ProductBuildVersion` from `$platforms/<platform>.platform/version.plist` for `MacOSX`, `iPhoneOS`, or `iPhoneSimulator`. For the iOS device SDK on macOS, run `/usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' "$platforms/iPhoneOS.platform/version.plist"`. |

Tag every SDK as `PRODUCT/VERSION-BUILD`, including the first build of a version.
Substitute each SDK's version and lowercase build number in these Xcode 26.2 examples.

```sh
./util/publish_artifact.sh --store "$store" "$macos_sdk" macos-sdk/26.2-25c57
./util/publish_artifact.sh --store "$store" "$ios_sdk" ios-sdk/26.2-23c53
./util/publish_artifact.sh --store "$store" "$simulator_sdk" ios-simulator-sdk/26.2-23c53
```

## Update the lockfile and sync

After publishing, replace the affected tags in [artifacts.lock](../artifacts.lock).
Keep the three tab-separated fields `host`, `artifact tag`, and `install directory`.

- For GN, Ninja, and Clang, copy each published tag to its matching host row.
- Use the same three Apple SDK tags for both hosts.
- Update the Darwin runtime (`tool/darwin-runtime`) and Linux sysroot
  (`build/sdk/linux-amd64-sysroot`) in the `linux-amd64` rows.

On each x86_64 macOS or Linux build host, set `store` to the local path of the
populated artifact repository and sync the locked dependencies. Then verify the build.

```sh
./util/sync_artifacts.sh --store "$store" artifacts.lock
./tool/gn/gn gen out --check
./tool/ninja/ninja -C out
```

Update the Flutter version, source links, and examples in this document with the lockfile.
