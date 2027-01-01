# webOS IPK Manager

Native iOS 26+ SwiftUI app for discovering LG webOS TVs on your local Wi-Fi, importing `.ipk` packages, and installing them directly via the official **LG webOS Developer Mode** SSH/SFTP & Luna service workflow — no desktop CLI, no WebView shell, no backend server.

## How It Works (Official LG webOS Developer Mode Protocol)
Desktop tools like `ares-install` cannot run on iOS. Instead, **webOS IPK Manager** implements the exact underlying local-network protocols directly on-device:

1. **Discovery (Optional):** Sends standard UDP SSDP multicast `M-SEARCH` queries (`239.255.255.250:1900`) and reads UPnP device metadata (`friendlyName`, `modelName`).
2. **Key Acquisition:** Fetches `http://<TV-IP>:9991/webos_rsa` when **Key Server** is turned ON in the TV's Developer Mode app (or accepts an imported/pasted PEM key). Keys and the 6-character passphrase are stored strictly in the **iOS Keychain**.
3. **Direct SSH Connection (`libssh2` + OpenSSL):** Connects directly to `prisoner@<TV-IP>:9922` (or custom/root SSH) using in-memory encrypted PEM auth (`libssh2_userauth_publickey_frommemory`).
4. **IPK Inspection (Pure Swift):** Parses `.ipk` Unix `ar` archives → inflates `control.tar.gz` (and `data.tar.gz` capped at 20 MB) via system `zlib` → extracts real `id`, `title`, `version`, `architecture`, and `vendor`.
5. **Upload & Install:**
   - Checks Developer Mode & `/media/developer/temp` writability.
   - Uploads via **SFTP** (`libssh2_sftp_write`) with byte-level progress and cancellation, automatically falling back to **SSH exec `cat >`** if SFTP fails.
   - Streams `luna-send-pub -i 'luna://com.webos.appInstallService/dev/install' '{"id":"<id>","ipkUrl":"/media/developer/temp/<file>.ipk","subscribe":true}'` for real-time JSON status & percentage updates.
   - Verifies installation with `luna-send-pub -n 1 'luna://com.webos.applicationManager/dev/listApps' '{}'`.
   - Removes the temporary `.ipk` from `/media/developer/temp/`.
6. **App Management:** Inspect Developer Mode status, free space, installed developer apps, **Launch**, and **Uninstall** apps directly from the TV detail screen.

## Requirements
- **TV:** LG webOS TV with **Developer Mode** app installed & **Dev Mode Status = ON** (enable **Key Server** once to fetch `webos_rsa`).
- **iPhone/iPad:** iOS 26.0+ (`arm64`) on the same local Wi-Fi network as the TV (Local Network permission required).

## Build Instructions (macOS / Xcode 26+)

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project webOSIPKManager.xcodeproj -scheme webOSIPKManager -configuration Release -sdk iphoneos -arch arm64 CODE_SIGNING_ALLOWED=NO build
```

Dependencies:
- [Lakr233/libssh2-spm](https://github.com/Lakr233/libssh2-spm) (`2.0.3`, product `CSSH2`) — provides `libssh2` + OpenSSL for encrypted `webos_rsa` PEM keys, legacy & modern webOS SSH algorithms, SFTP, and exec streaming.
- System frameworks: `SwiftUI`, `Network`, `Security`, `UniformTypeIdentifiers`, `zlib`.

> **Signing note:** The CI workflow outputs an **unsigned IPA** (`CODE_SIGNING_ALLOWED=NO`). Sign it using Xcode, AltStore, SideStore, Sideloadly, or TrollStore before installing onto an iPhone.

## Known Limitations
- Built and verified via Xcode 26 (`macos-26-intel`) CI. **End-to-end physical LG webOS TV testing (key fetch, SSH auth, `.ipk` upload, `dev/install`, and `listApps` verification) has not yet been performed** because no physical LG TV is present in the build environment.
- `control.tar.xz` archives are detected and flagged cleanly (gzip `.tar.gz` and uncompressed `.tar` are supported natively via system `zlib`).
- Host-key pinning prompt / known-hosts TOFU UI is not yet included in v1.0.0.
