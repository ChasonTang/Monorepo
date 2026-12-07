#!/bin/sh
set -eu

die() { printf '%s\n' "$*" >&2; exit 1; }
if [ "$#" -ne 0 ]; then
    printf 'Usage: %s\n' "$0" >&2
    exit 2
fi
[ "$(uname -s)" = Darwin ] || die "Mounting the SDK volume requires macOS."

repo=$(CDPATH= cd -P "$(dirname "$0")/.." && pwd)
sdk="$repo/build/sdk"
plist=$(mktemp -t monorepo-sdk)
held_lock=
restore_uuid=

query() { /usr/bin/xmllint --nonet --xpath "$1" "$plist"; }
field() { query "string(/plist/dict/key[.='$1']/following-sibling::*[1])"; }

cleanup() {
    result=$?
    trap - 0
    if [ "$result" -ne 0 ] && [ -n "$restore_uuid" ] &&
        /usr/sbin/diskutil info -plist "$restore_uuid" > "$plist" &&
        mounted=$(field MountPoint) && [ -z "$mounted" ]; then
        /usr/sbin/diskutil mount "$restore_uuid" ||
            printf 'Could not remount MonorepoSDK. Run diskutil mount %s to retry.\n' "$restore_uuid" >&2
    fi
    if [ -n "$held_lock" ]; then rm -f "$held_lock"; fi
    rm -f "$plist"
    exit "$result"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

# Device numbers can change at boot. Resolve the unique named volume to its UUID.
/usr/sbin/diskutil apfs list -plist > "$plist"
volumes='//dict[key[.="Name"]/following-sibling::*[1]="MonorepoSDK"]/key[.="APFSVolumeUUID"]/following-sibling::*[1]'
count=$(query "count($volumes)")
[ "$count" = 1 ] || die "Expected one APFS volume named MonorepoSDK, found $count."
uuid=$(query "string($volumes)")

prepare_mount() {
    /usr/sbin/diskutil info -plist "$uuid" > "$plist"
    [ "$(field FilesystemName)" = "Case-sensitive APFS" ] || die "MonorepoSDK must use case-sensitive APFS."
    device=$(field DeviceNode)
    [ -b "$device" ] || die "Could not resolve the device for MonorepoSDK."
    [ ! -L "$repo/build" ] && [ ! -L "$sdk" ] || die "The SDK mount path contains a symbolic link."

    current=$(field MountPoint)
    if [ -n "$current" ]; then
        if [ "$current" -ef "$sdk" ]; then
            printf 'MonorepoSDK is mounted at %s\n' "$sdk"
            exit 0
        fi
        [ "$(dirname "$current")" = /Volumes ] || die "MonorepoSDK is already mounted at $current."
    fi
    mkdir -p "$sdk"
    [ "$(stat -f %d "$sdk")" = "$(stat -f %d "$repo/build")" ] || die "Another filesystem is mounted at $sdk."
    [ -n "$(find "$sdk" -prune -type d -empty -print)" ] || die "Move the contents of $sdk aside before mounting."
}

prepare_mount
/usr/bin/sudo -v

# Other checkouts can claim the volume while sudo is waiting for a password.
user_tmp=$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)
lock="${user_tmp%/}/monorepo-sdk-$uuid.lock"
/usr/bin/shlock -f "$lock" -p "$$" || die "Another mount of MonorepoSDK is in progress."
held_lock=$lock
prepare_mount
if [ -n "$current" ]; then
    restore_uuid=$uuid
    /usr/sbin/diskutil unmount "$uuid"
    prepare_mount
    [ -z "$current" ] || die "MonorepoSDK was remounted at $current."
fi
/usr/bin/sudo /sbin/mount_apfs "$device" "$sdk" || die "Could not mount MonorepoSDK at $sdk."
/usr/sbin/diskutil info -plist "$uuid" > "$plist"
[ "$(field MountPoint)" -ef "$sdk" ] || die "Could not verify the mount at $sdk."
printf 'MonorepoSDK is mounted at %s\n' "$sdk"
