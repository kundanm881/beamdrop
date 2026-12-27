# BeamDrop

An Android **file and app sharing** application built with **Flutter** for the Material 3 UI and **native Kotlin** for device discovery, Wi-Fi Direct / LAN connection, APK packaging, and high-speed data transfer.

## Architecture

- **Flutter UI (`lib/`)**:
  - `Nearby` radar view with animated concentric scan rings, LAN/Wi-Fi Direct mode filter, peer cards, manual IP connect dialog, and device receive info sheet.
  - `Send` picker with installed Apps browser (lazy Kotlin-fetched icons, search, system-app toggle, split-APK `.apks` detection), Storage Access Framework file/media pickers, staging queue, and sticky recipient send bar.
  - `Transfers` screen with live progress bars, speed (`MB/s`), ETA, cancellation, SHA-256 verification badges, persisted history, and one-tap **Open** / **Install APK** actions.
  - `Settings` screen for device renaming, auto-accept toggle, theme mode, runtime permissions checklist, and Kotlin engine diagnostics.
- **Native Kotlin Engine (`android/app/src/main/kotlin/com/beamdrop/beamdrop/`)**:
  - `MainActivity.kt` — Hosts `MethodChannel("com.beamdrop.share/native")` and `EventChannel("com.beamdrop.share/events")`, SAF multi-file picker, incoming `ACTION_SEND`/`ACTION_SEND_MULTIPLE` share intents, and WakeLock/WifiLock during active transfers.
  - `DeviceDiscoveryManager.kt` — Dual-transport discovery via `NsdManager` (mDNS `_beamdrop._tcp.` on Wi-Fi/hotspot) and `WifiP2pManager` (Wi-Fi Direct peer discovery & group connection).
  - `TransferEngine.kt` — Framed TCP streaming protocol (`ServerSocket` on port `45454`, 64 KB buffered chunks, `tcpNoDelay`), interactive Accept/Decline handshake, on-the-fly SHA-256 checksum verification, `MediaStore.Downloads` saving to `Download/BeamDrop`, `FileProvider` open/install, and `SharedPreferences` history persistence.
  - `AppBrowserManager.kt` — Installed app enumeration via `PackageManager`, LRU-cached PNG icon encoding, zero-copy single APK sending, and automatic `.apks` ZIP bundling for split APK apps.
  - `PermissionManager.kt` — Dynamic Android 7–16 permission checks & requests (`NEARBY_WIFI_DEVICES`, `ACCESS_FINE_LOCATION`, `READ_MEDIA_*`, `POST_NOTIFICATIONS`, and unknown-source APK install settings).
  - `Protocol.kt` — Shared constants, data models, network IPv4 detection, filename sanitization, and JSON serialization.

## Build & Run

```bash
flutter analyze
flutter test
flutter build apk --debug
```

To install on a connected Android device:

```bash
flutter run
```

## Notes on App Sharing

- Single-APK apps are sent directly as `.apk` and can be installed from the **Transfers** tab after granting "Install unknown apps".
- Split-APK apps (App Bundles) are automatically packed into a `.apks` archive containing `base.apk` and all split APKs so they can be shared completely.
