#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
source_dir="$project_dir/nodejs-mobile"
if [[ ! -f "$source_dir/configure" ]]; then
    echo 'Run git submodule update --init --recursive to check out Node.js Mobile.' >&2
    exit 1
fi
python="$(command -v python3.11)" || {
    echo 'Python 3.11 is required to build Node.js Mobile.' >&2
    exit 1
}
export PATH="$(dirname "$python"):$PATH"

patches="$project_dir/scripts/patches"
revision="$(git -C "$source_dir" rev-parse HEAD)"
work_dir="$project_dir/build/nodeMobile/source"
runtime="$project_dir/Runtime/NodeMobile.xcframework"
platform="$(uname -s)"
case "$platform" in
    Darwin)
        sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
        ;;
    Linux)
        xtool_sdk="$HOME/.config/xtool/darwin.xtoolsdk"
        sdk="${IOS_SDK_DIR:-$xtool_sdk/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk}"
        linker="${IOS_LINKER:-$xtool_sdk/toolset/bin/ld64.lld}"
        if [[ ! -f "$sdk/SDKSettings.plist" || ! -x "$linker" ]]; then
            echo 'Install the xtool Darwin SDK or set IOS_SDK_DIR and IOS_LINKER.' >&2
            exit 1
        fi
        ;;
    *) echo 'Building Node.js Mobile for iOS requires macOS or Linux.' >&2; exit 1 ;;
esac

build_id="$(printf '%s\n' "$revision" "$platform" "$sdk"; git hash-object "$sdk/SDKSettings.plist" "$0" "$project_dir/scripts/link-ios-node-runtime.sh" "$patches/"*.patch)"
stamp="$project_dir/Runtime/.nodejs-mobile-build"
if [[ -f "$stamp" && -f "$runtime/Info.plist" && "$(cat "$stamp")" == "$build_id" ]]; then
    printf '%s\n' "$runtime"
    exit 0
fi

mkdir -p "$(dirname "$work_dir")" "$(dirname "$runtime")"
if [[ ! -f "$work_dir/.entrance-revision" || "$(cat "$work_dir/.entrance-revision")" != "$revision" ]]; then
    candidate="$(mktemp -d "$work_dir.XXXXXXXX")"
    trap 'rm -rf -- "$candidate"' EXIT
    git -C "$source_dir" archive "$revision" | tar -xf - -C "$candidate"
    printf '%s\n' "$revision" > "$candidate/.entrance-revision"
    rm -rf -- "$work_dir"
    mv "$candidate" "$work_dir"
    trap - EXIT
fi
cd "$work_dir"

apply_patch_if_needed() {
    local directory="$1" patch_file="$2"
    if ! patch --dry-run --force --reverse -p1 -d "$directory" -i "$patch_file" >/dev/null 2>&1; then
        patch --force -p1 -d "$directory" -i "$patch_file"
    fi
}

apply_patch_if_needed deps/v8 "$patches/v8-char16-t.patch"
apply_patch_if_needed . "$patches/apple-zlib.patch"

if [[ "$platform" == Darwin ]]; then
    rm -rf -- "$work_dir/out_ios/NodeMobile.xcframework"
    bash tools/ios_framework_prepare.sh
    framework="$work_dir/out_ios/NodeMobile.xcframework"
    for slice in "$framework"/*/NodeMobile.framework; do
        cp LICENSE "$slice/"
    done
else
    apply_patch_if_needed . "$patches/ios-linux-gyp.patch"
    # GYP builds V8's generators for the host and libnode for the iPhone.
    unset SDKROOT
    CC="clang -target arm64-apple-ios17.0 -isysroot $sdk" \
    CXX="clang++ -target arm64-apple-ios17.0 -isysroot $sdk" \
    CC_host=gcc CXX_host=g++ AR=llvm-ar AR_host=ar \
    GYP_DEFINES='target_arch=arm64 host_os=linux target_os=ios OS=ios' \
        ./configure --dest-os=ios --dest-cpu=arm64 --with-intl=none --cross-compiling \
        --enable-static --openssl-no-asm --v8-options=--jitless --without-node-code-cache --without-node-snapshot

    # Apple's linker expects regular Darwin archives, so disable GNU thin archives.
    sed -i 's/$(AR\.$(TOOLSET)) crsT /$(AR.$(TOOLSET)) crs /g' out/Makefile
    make -C out -j"${NODE_MOBILE_JOBS:-8}" BUILDTYPE=Release \
        'AR.target=llvm-ar --format=darwin' \
        'CFLAGS.host=-std=gnu17 -Wno-error=old-style-definition' \
        'CFLAGS.target=-std=gnu17 -Wno-error=macro-redefined -Wno-error=deprecated-non-prototype' \
        'CXXFLAGS.host=-std=gnu++17 -Wno-error=deprecated-declarations -Wno-error=return-type -Wno-error=stringop-overflow' \
        'CXXFLAGS.target=-std=gnu++17 -Wno-error=deprecated-declarations' \
        libnode ada base64 base64_neon64 brotli cares histogram llhttp nghttp2 nghttp3 ngtcp2 openssl simdutf \
        libuv uvwasi v8_base_without_compiler v8_compiler v8_initializers v8_libbase v8_libplatform \
        v8_snapshot v8_zlib zlib zlib_inflate_chunk_simd

    framework="$work_dir/out_ios/NodeMobile.xcframework"
    bash "$project_dir/scripts/link-ios-node-runtime.sh" "$work_dir" "$sdk" "$linker" "$framework"
fi

test -f "$framework/Info.plist"
candidate="$(mktemp -d "$(dirname "$runtime")/.nodejs-mobile.XXXXXXXX")"
trap 'rm -rf -- "$candidate"' EXIT
cp -R "$framework" "$candidate/"
if [[ -d "$runtime" ]]; then
    mv "$runtime" "$candidate/previous.xcframework"
fi
mv "$candidate/NodeMobile.xcframework" "$runtime"
printf '%s\n' "$build_id" > "$stamp"
printf '%s\n' "$runtime"
