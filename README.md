# Entrance-iOS

An iPhone client for SSH, SFTP, and VNC based on [Entrance](https://github.com/fcanlnony/Entrance). SwiftUI provides the connection form, navigation, file browser, and system file pickers. On iOS 26, standard controls use Liquid Glass. Terminal and desktop content use the system WKWebView. The embedded Node.js service listens on a dynamically assigned loopback port.

SSH and SFTP support passwords and OpenSSH or PEM keys, including importing an extensionless `id_rsa` from Files. Verify the reported SSH host fingerprint with the server's administrator when connecting for the first time. Credentials stay in memory during the connection. The UI follows the system's light or dark appearance.

## Build and export

Use macOS with Xcode 26 or newer and the iOS device SDK, plus Node.js and npm for staging. Put a device-compatible `NodeMobile.xcframework` in `Runtime/`. The archive includes it and links its `node_start` entry point. [Node.js Mobile for iOS](https://nodejs-mobile.github.io/docs/guide/guide-ios/getting-started/) · [Node.js Mobile releases](https://github.com/nodejs-mobile/nodejs-mobile/releases)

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
node scripts/stage-entrance.js ../Entrance build/runtime Web
open Entrance-iOS.xcodeproj
```

Install the IPA on a device allowed by its provisioning profile. Check SSH authentication and terminal input, SFTP uploads and downloads through Files, VNC display and input, private-key import, system appearance changes, and session reconnection after backgrounding.
