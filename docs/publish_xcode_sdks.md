# Publish the macOS, iOS, and iOS Simulator SDKs from Xcode.app

## 1. Locate the SDK directories

Run the numbered steps in one `sh` session from the monorepo root. Replace `<xcode-app>` with the absolute path to the requested Xcode.app and `<artifact-store>` with the absolute path to the existing bare SHA-1 Git repository.

```sh
set -e
xcode_app='<xcode-app>'
store='<artifact-store>'
platforms="$xcode_app/Contents/Developer/Platforms"

macos_sdk="$platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
ios_sdk="$platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
simulator_sdk="$platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk"
```

If any of these paths is a symlink in the supplied Xcode.app, set that variable to its target directory.

## 2. Set the artifact tags

Use `PRODUCT/VERSION` for each tag, for example `ios-sdk/14.4`. Read `Version` from `SDKSettings.json` or `SDKSettings.plist` in the corresponding SDK directory.

To distinguish builds of the same SDK version, use `PRODUCT/VERSION-BUILD`. Choose one lookup below and lowercase the SDK build number in the tag. For example, iOS SDK `14.4` with build `18D46` becomes `ios-sdk/14.4-18d46`.

| Available input | How to get the SDK build number |
| --- | --- |
| Runnable Xcode, one SDK | Run `DEVELOPER_DIR="$xcode_app/Contents/Developer" xcrun --sdk iphoneos --show-sdk-build-version`. Select `macosx`, `iphoneos`, or `iphonesimulator` for the target SDK. |
| Runnable Xcode, all SDKs | Run `DEVELOPER_DIR="$xcode_app/Contents/Developer" xcodebuild -version -sdk`. Read `ProductBuildVersion` from each target SDK's output block. |
| SDK directory on disk | Read `ProductBuildVersion` from `System/Library/CoreServices/SystemVersion.plist` inside the SDK. On macOS, for example, run `/usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' "$ios_sdk/System/Library/CoreServices/SystemVersion.plist"`. The same file also contains the SDK version in `ProductVersion`. |
| Xcode 26.2 bundle on disk | Read `ProductBuildVersion` from `$platforms/<platform>.platform/version.plist`. Use `MacOSX`, `iPhoneOS`, or `iPhoneSimulator` for `<platform>`. For example, on macOS run `/usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' "$platforms/iPhoneOS.platform/version.plist"`. |

Replace each placeholder with that SDK's version, including the build suffix if needed.

```sh
macos_tag='macos-sdk/<macos-sdk-version>'
ios_tag='ios-sdk/<ios-device-sdk-version>'
simulator_tag='ios-simulator-sdk/<ios-simulator-sdk-version>'
```

## 3. Publish each SDK

```sh
./util/publish_artifact.sh --store "$store" "$macos_sdk" "$macos_tag"
./util/publish_artifact.sh --store "$store" "$ios_sdk" "$ios_tag"
./util/publish_artifact.sh --store "$store" "$simulator_sdk" "$simulator_tag"
```
