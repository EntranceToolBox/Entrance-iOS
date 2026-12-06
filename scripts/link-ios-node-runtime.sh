#!/usr/bin/env bash
set -euo pipefail

source_dir="$1"
sdk="$2"
linker="$3"
xcframework="$4"
developer_dir="$(cd -- "$sdk/../../../../.." && pwd)"
resources="$developer_dir/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/clang"
framework="$xcframework/ios-arm64/NodeMobile.framework"
node_mobile="$source_dir/tools/ios-framework/NodeMobile"

archives=()
for name in ada base64 base64_neon64 brotli cares histogram llhttp nghttp2 nghttp3 ngtcp2 node \
    openssl simdutf uv uvwasi v8_base_without_compiler v8_compiler v8_initializers v8_libbase \
    v8_libplatform v8_snapshot v8_zlib zlib zlib_inflate_chunk_simd; do
    archive="$(find "$source_dir/out/Release/obj.target" -name "lib$name.a" -print)"
    if [[ ! -f "$archive" ]]; then
        echo "Missing Node.js Mobile iOS archive for $name." >&2
        exit 1
    fi
    archives+=("$archive")
done

mkdir -p "$framework/Headers" "$framework/Modules"
clang++ -target arm64-apple-ios17.0 -isysroot "$sdk" -std=c++17 -fPIC \
    -c "$node_mobile/NodeMobile.cpp" -o "$source_dir/out/NodeMobile.o"
clang++ -target arm64-apple-ios17.0 -isysroot "$sdk" -fuse-ld=lld --ld-path="$linker" \
    -resource-dir "$resources" -dynamiclib "$source_dir/out/NodeMobile.o" \
    -Wl,-install_name,@rpath/NodeMobile.framework/NodeMobile -Wl,-all_load \
    -framework CoreFoundation -framework Security -framework SystemConfiguration \
    "${archives[@]}" -o "$framework/NodeMobile"
cp "$node_mobile/NodeMobile.h" "$framework/Headers/"
cp "$source_dir/LICENSE" "$framework/LICENSE"
printf 'framework module NodeMobile { umbrella header "NodeMobile.h" export * }\n' > "$framework/Modules/module.modulemap"

python3.11 - "$node_mobile/Info.plist" "$xcframework" "$framework" <<'PY'
import plistlib
from pathlib import Path
import sys

source, xcframework, framework = map(Path, sys.argv[1:])
info = plistlib.loads(source.read_bytes())
info.update(CFBundleExecutable='NodeMobile', CFBundleName='NodeMobile',
            CFBundleIdentifier='org.nodejs-mobile.NodeMobile', CFBundleVersion='1',
            MinimumOSVersion='17.0', CFBundleSupportedPlatforms=['iPhoneOS'])
(framework / 'Info.plist').write_bytes(plistlib.dumps(info))
(xcframework / 'Info.plist').write_bytes(plistlib.dumps({
    'CFBundlePackageType': 'XFWK',
    'XCFrameworkFormatVersion': '1.0',
    'AvailableLibraries': [{
        'LibraryIdentifier': 'ios-arm64',
        'LibraryPath': 'NodeMobile.framework',
        'BinaryPath': 'NodeMobile.framework/NodeMobile',
        'SupportedArchitectures': ['arm64'],
        'SupportedPlatform': 'ios',
    }],
}))
PY
