# Entrance-iOS

An iPhone client for SSH, SFTP, and VNC based on [Entrance](https://github.com/fcanlnony/Entrance). SwiftUI provides the connection form, navigation, file browser, and system file pickers. On iOS 26, standard controls use Liquid Glass. Terminal and desktop content use the system WKWebView. The embedded Node.js service listens on a dynamically assigned loopback port.

SSH and SFTP support passwords and OpenSSH or PEM keys, including importing an extensionless `id_rsa` from Files. Verify the reported SSH host fingerprint with the server's administrator when connecting for the first time. The UI follows the system's light or dark appearance.

Use **Save server** in a connection form to add a server and an optional remark. Tap a saved server on the home screen to connect using its saved protocol. Profiles and credentials are encrypted with AES-GCM using a device-only key stored in Keychain.

## Build and export

Use macOS with Xcode 26 or newer and the iOS device SDK, plus Node.js and npm for staging. Install Python 3.11, GNU Make, `patch`, and `rsync` to compile Node.js Mobile. On Apple silicon, Rosetta is needed for the upstream x86_64 simulator build. The build compiles the pinned `nodejs-mobile` submodule and places `NodeMobile.xcframework` in `Runtime/`. [Node.js Mobile source](https://github.com/nodejs-mobile/nodejs-mobile)

Initialize the submodule after cloning or updating the repository:

```sh
git submodule update --init --recursive
```

To compile only the runtime, run `bash scripts/build-node-runtime.sh`. On Linux, this builds the iPhone ARM64 framework with Clang, GCC, LLVM tools, and the iOS device SDK. It uses xtool's installed Darwin SDK and linker by default. Set `IOS_SDK_DIR` and `IOS_LINKER` to use other paths. Set `NODE_MOBILE_JOBS` to adjust parallel compilation on Linux.

The build reads the selected Entrance sources from the pinned `main` commit in a local Git checkout. Set `ENTRANCE_SOURCE_DIR` if your checkout is elsewhere.

### Unsigned IPA

```sh
bash scripts/build-ipa.sh --unsigned
```

The script builds the iPhone device archive with signing disabled and packages `Payload/Entrance.app` as `build/export/Entrance-iOS-unsigned.ipa`. Sign the IPA before installing it on a standard iPhone.

### Signed IPA

Use a valid Apple signing team and a provisioning profile for your export method.

```sh
APPLE_TEAM_ID=YOUR_TEAM_ID \
EXPORT_OPTIONS_PLIST=/path/to/ExportOptions.plist \
bash scripts/build-ipa.sh
```

Set `ENTRANCE_BUNDLE_ID` if the provisioning profile uses a different bundle identifier. The script archives the iPhone app and exports the IPA to `build/export/`.

To prepare a build for opening in Xcode directly:

```sh
bash scripts/build-node-runtime.sh
node scripts/stage-entrance.js ../Entrance build/runtime Web
open Entrance-iOS.xcodeproj
```

Install the IPA on a device allowed by its provisioning profile. Check SSH authentication and terminal input, SFTP uploads and downloads through Files, VNC display and input, private-key import, system appearance changes, and session reconnection after backgrounding.
