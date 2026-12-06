#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
mode="${1:-}"
if [[ "$mode" == --help && $# == 1 ]]; then
    echo "Usage: bash scripts/build-ipa.sh [--unsigned]"
    exit 0
fi
if [[ $# -gt 1 || ( -n "$mode" && "$mode" != --unsigned ) ]]; then
    echo "Usage: bash scripts/build-ipa.sh [--unsigned]" >&2
    exit 2
fi

if ! command -v xcodebuild >/dev/null || ! command -v xcrun >/dev/null; then
    echo "Building an IPA requires macOS with Xcode 26 or newer." >&2
    exit 1
fi
sdk_major="$(xcrun --sdk iphoneos --show-sdk-version | cut -d . -f 1)"
if (( sdk_major < 26 )); then
    echo "Select an Xcode installation with the iOS 26 SDK or newer." >&2
    exit 1
fi
if [[ ! -f "$project_dir/Runtime/NodeMobile.xcframework/Info.plist" ]]; then
    echo "Place the NodeMobile.xcframework in $project_dir/Runtime/." >&2
    exit 1
fi
if ! command -v node >/dev/null || ! command -v npm >/dev/null; then
    echo "Node.js and npm are needed to stage the app's JavaScript resources." >&2
    exit 1
fi

entrance_repo="${ENTRANCE_SOURCE_DIR:-$project_dir/../Entrance}"
archive="$project_dir/build/Entrance-iOS.xcarchive"
export_dir="$project_dir/build/export"
bundle_id="${ENTRANCE_BUNDLE_ID:-com.fcanlnony.Entrance-iOS}"

if [[ "$mode" == --unsigned ]]; then
    mkdir -p "$export_dir"
    staging_dir="$(mktemp -d "$export_dir/.unsigned-ipa.XXXXXXXX")"
    trap 'rm -rf -- "$staging_dir"' EXIT
    archive="$staging_dir/Entrance-iOS.xcarchive"
    signing_settings=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=)
else
    : "${APPLE_TEAM_ID:?Set APPLE_TEAM_ID to your signing team ID.}"
    : "${EXPORT_OPTIONS_PLIST:?Set EXPORT_OPTIONS_PLIST to the export options plist for your signing method.}"
    if [[ ! -f "$EXPORT_OPTIONS_PLIST" ]]; then
        echo "Export options plist not found: $EXPORT_OPTIONS_PLIST" >&2
        exit 1
    fi
    signing_settings=(DEVELOPMENT_TEAM="$APPLE_TEAM_ID")
fi

node "$project_dir/scripts/stage-entrance.js" "$entrance_repo" "$project_dir/build/runtime" "$project_dir/Web"

xcodebuild archive \
    -project "$project_dir/Entrance-iOS.xcodeproj" \
    -scheme Entrance-iOS -configuration Release -destination "generic/platform=iOS" \
    -archivePath "$archive" \
    PRODUCT_BUNDLE_IDENTIFIER="$bundle_id" "${signing_settings[@]}"

if [[ "$mode" == --unsigned ]]; then
    app="$archive/Products/Applications/Entrance.app"
    if [[ ! -f "$app/Entrance" || ! -f "$app/Frameworks/NodeMobile.framework/NodeMobile" ||
          ! -f "$app/runtime/server.js" ]]; then
        echo "The device archive is missing the app executable, NodeMobile framework, or JavaScript runtime." >&2
        exit 1
    fi

    mkdir "$staging_dir/Payload"
    mv "$app" "$staging_dir/Payload/"
    app="$staging_dir/Payload/Entrance.app"
    for bundle in "$app/Frameworks/NodeMobile.framework" "$app"; do
        if codesign --display "$bundle" >/dev/null 2>&1; then
            codesign --remove-signature "$bundle"
        fi
    done

    ipa_name=Entrance-iOS-unsigned.ipa
    ditto -c -k --norsrc --keepParent "$staging_dir/Payload" "$staging_dir/$ipa_name"
    mv -f "$staging_dir/$ipa_name" "$export_dir/$ipa_name"
    printf '%s\n' "$export_dir/$ipa_name"
    exit 0
fi

xcodebuild -exportArchive \
    -archivePath "$archive" -exportPath "$export_dir" -exportOptionsPlist "$EXPORT_OPTIONS_PLIST"
find "$export_dir" -maxdepth 1 -name '*.ipa' -print
