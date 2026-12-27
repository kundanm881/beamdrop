<div align="center">

# BeamDrop

**Fast, private, serverless peer-to-peer file sharing, app sharing, and messaging for Android.**

Built with **Flutter (Material 3)** and a **native Kotlin engine** for Local Wi-Fi, Wi-Fi Direct, and Internet (WebRTC) transfers — with automatic route switching, packet-level pause/resume/cancel, inline chat previews, and background connectivity.

[![Flutter](https://img.shields.io/badge/Flutter-3.x%20(Material%203)-02569B?logo=flutter&logoColor=white)](https://flutter.dev)
[![Kotlin](https://img.shields.io/badge/Android-Native%20Kotlin-7F52FF?logo=kotlin&logoColor=white)](https://kotlinlang.org)
[![WebRTC](https://img.shields.io/badge/P2P-WebRTC%20DataChannel-333333?logo=webrtc&logoColor=white)](https://webrtc.org)
[![Package ID](https://img.shields.io/badge/Application%20ID-com.kundanm881.beamdrop-0E7490)](https://github.com/kundanm881/beamdrop/releases)
[![Release](https://img.shields.io/github/v/release/kundanm881/beamdrop?label=Release&color=16A34A)](https://github.com/kundanm881/beamdrop/releases)

[Download APK](https://github.com/kundanm881/beamdrop/releases) · [Features](#-features) · [How It Works](#-how-it-works) · [Architecture](#-architecture) · [Build From Source](#-build-from-source)

</div>

---

## Highlights

- **Zero Custom Server** — Devices connect directly over Local Wi-Fi/LAN, Wi-Fi Direct, or Internet via WebRTC DataChannels using a persistent **8-digit connect code** (7–10 digits supported) and compact rendezvous signaling.
- **Smart Auto-Switching** — Automatically uses high-speed **Local TCP (64 KB packets)** when both devices are on the same network, and seamlessly switches to **Internet WebRTC (16 KB packets)** when apart.
- **WhatsApp-Style Chat & Sharing** — Share messages, photos, videos, files, and installed apps (`.apk` / split `.apks`) inside unified 1:1 and group chat threads with inline previews, read receipts, typing indicators, and native push notifications.
- **Packet-Level Transfer Control** — Pause, resume, or cancel active transfers in real time on either route; cancelled or failed bubbles stay visible with one-tap **Retry**.
- **Local-First & Persistent** — Chats, groups, unread counts, paired peers, transfer history, profile, and settings are stored on-device in SQLite and `SharedPreferences`.
- **Stays Alive in Background** — A cached `FlutterEngine` hosted by a foreground `BeamDropService` keeps both Local TCP and WebRTC sessions active even after closing or swiping away the app.

---

## Features

### Connecting Devices
- **Persistent 8-Digit Internet Code** — Pair devices anywhere over the internet without changing codes until you tap **New Code**.
- **QR Code Connect & Scanner** — Display your connection QR or scan a peer's QR code directly from the app bar.
- **Nearby Radar Discovery** — On-demand radar scan (off by default to save battery) combining **mDNS / NSD** (`_beamdrop._tcp.`) and **Wi-Fi Direct** (`WifiP2pManager`), plus manual IP:port entry.
- **Offline Awareness & Auto-Reconnect** — Detects offline vs local-only states, displays a clear network status banner, queues outbound messages, and reconnects automatically as soon as connectivity returns.

### Messaging & Media
- **Unified Chat Threads** — Local and Internet endpoints for the same peer automatically merge into one conversation thread labeled **Local** or **Internet**.
- **Delivery Indicators** — `sending` → `sent` → `received` → `read` ticks plus live typing indicators.
- **Smart Notifications** — Native Android notifications fire only when the chat or app is closed (never while you are actively viewing a chat).
- **Rich Previews** — Inline image thumbnails, full-screen zoomable image viewer, app icons, and file type badges.
- **Shared Files Drawer** — Open the folder button inside any chat to browse **All / Sent / Received** files exchanged with that peer across both Local and Internet routes.
- **Group Chats** — Create multi-peer group chats from your connected devices and send messages or files to the group.

### File & App Transfers
- **High-Speed Direct Streaming** — Framed TCP server on port `45454` with `tcpNoDelay`, on-the-fly **SHA-256 checksum verification**, and `MediaStore` saving to `Download/BeamDrop`.
- **Pause, Resume, Cancel & Retry** — Supported across both Local TCP and WebRTC DataChannel transfers; cancelled/failed transfers remain in the chat timeline with sender-side **Retry** and **Remove**.
- **Share Any App** — Browse installed apps (optional system-app toggle) with lazy-loaded LRU-cached icons. Single APKs transfer as `.apk` with one-tap install; split-APK App Bundles are automatically packed into `.apks` archives.
- **Trusted Peer Auto-Accept** — Previously connected/paired peers skip the confirmation prompt, while unknown peers always require approval.
- **External Share Target** — Share files directly into BeamDrop from any Android app via `ACTION_SEND` / `ACTION_SEND_MULTIPLE`.

### Personalization & Settings
- **Editable Profile** — Custom display name, bio, avatar icon, and accent color persisted across restarts and synced to peers.
- **Theme Mode** — System, Light, or Dark Material 3 theme saved locally.
- **Background Service Toggle** — Enable or disable persistent background listening.
- **Permissions Checklist** — Clear status and quick actions for Nearby Devices, Storage/Media, Notifications, Camera (QR), and Unknown-Source APK installation.

---

## How It Works

```mermaid
flowchart LR
    A["Device A (BeamDrop)"] --> B{"Same Local Network?"}
    B -- "Yes (TCP probe OK)" --> C["Local TCP Engine<br/>Port 45454 · 64 KB packets"]
    B -- "No / Switched network" --> D["WebRTC DataChannel<br/>STUN + 8-digit code · 16 KB packets"]
    C --> E["Unified Chat & File Thread<br/>(SQLite + Download/BeamDrop)"]
    D --> E
    F["NetworkMonitor<br/>(ConnectivityManager)"] -. "Auto-switches route<br/>& queues offline msgs" .-> B
```

1. **Pairing**: Exchange an 8-digit code, scan a QR code, or tap a peer found on the Nearby Radar.
2. **Route Selection**: `NetworkMonitor` checks Wi-Fi/cellular state and probes the peer's local TCP endpoint. If reachable, BeamDrop uses the local socket; otherwise it establishes a WebRTC DataChannel over the internet using Google & Cloudflare public STUN servers.
3. **Persistence**: Incoming messages and file records are saved immediately to `beamdrop_chat.db` (SQLite) and `Download/BeamDrop`, even when the UI is closed.
4. **Background Continuity**: `BeamDropEngineHost` owns a cached `FlutterEngine` managed by `BeamDropService` (`foregroundServiceType="dataSync"`, `stopWithTask="false"`), keeping WebRTC and TCP alive across app closures.

> **Why is there a persistent notification when Background Mode is enabled?**  
> Android requires foreground services (Android 14–16 / `targetSdk 36`) to display an ongoing notification while keeping peer-to-peer sockets alive without a cloud push relay like FCM.

---

## Architecture

```text
beamdrop/
├── lib/
│   ├── main.dart                         # App entry point, Material 3 theme, 3-tab navigation
│   ├── models/
│   │   ├── models.dart                   # Barrel export for domain models
│   │   ├── device_models.dart            # DeviceInfo, PermissionState, PeerDevice, InstalledApp
│   │   ├── network_models.dart           # NetworkAddressInfo, WifiDirectState, NetworkState, PairedPeer
│   │   ├── transfer_models.dart          # ShareItem, TransferProgress, TransferRecord, IncomingRequest
│   │   └── chat_models.dart              # GroupMember, GroupChat, ChatMessage, ChatTimelineItem
│   ├── screens/
│   │   ├── chats_screen.dart             # Default tab: unified chats, groups, offline banner
│   │   ├── chat_screen.dart              # 1:1 chat, previews, pause/resume/cancel/retry, shared files
│   │   ├── group_chat_screen.dart        # Group messaging & file fan-out
│   │   ├── nearby_screen.dart            # On-demand radar scanner & manual connect
│   │   └── settings_screen.dart          # Profile editor, theme, background toggle, permissions
│   ├── services/
│   │   ├── internet_p2p_service.dart     # WebRTC DataChannel, rendezvous streaming, reconnect queue
│   │   ├── webrtc_signal_packet.dart     # Compact BD2 & exact gzipped BD1 SDP packet codec
│   │   └── native_bridge.dart            # MethodChannel / EventChannel bridge to Kotlin engine
│   ├── state/
│   │   └── app_controller.dart           # GetX controller coordinating routing, chat, and transfers
│   ├── utils/
│   │   └── formatters.dart               # Sizes, speeds, ETA, icons, QR & numeric code parsers
│   └── widgets/
│       ├── connect_sheet.dart            # QR display, 8-digit Internet code, connect actions
│       ├── image_preview_screen.dart     # Full-screen image previewer
│       ├── incoming_transfer_dialog.dart # Approval dialog for unknown peers
│       ├── qr_scanner_screen.dart        # Camera QR scanner (mobile_scanner)
│       └── radar_widget.dart             # Animated concentric radar view
└── android/app/src/main/kotlin/com/beamdrop/beamdrop/
    ├── MainActivity.kt                   # Attaches to cached FlutterEngine
    ├── BeamDropEngineHost.kt             # Shared engine host, MethodChannel/EventChannel, SAF picker
    ├── BeamDropRuntime.kt                # Persistent prefs, locks, background lifecycle
    ├── BeamDropService.kt                # Foreground service keeping TCP & WebRTC alive
    ├── DeviceDiscoveryManager.kt         # NSD (mDNS) & Wi-Fi Direct discovery
    ├── TransferEngine.kt                 # TCP server/client, pause/resume/cancel, SHA-256, MediaStore
    ├── ChatDatabase.kt                   # Local SQLite database (beamdrop_chat.db)
    ├── ChatNotificationHelper.kt         # Native Android chat notifications
    ├── NetworkMonitor.kt                 # ConnectivityManager callbacks & TCP peer probing
    ├── AppBrowserManager.kt              # Installed apps enumeration, icons, split-APK .apks bundler
    ├── MediaThumbnailHelper.kt           # Image/video thumbnail generator
    ├── PermissionManager.kt              # Runtime permissions across Android 7–16
    └── Protocol.kt                       # Protocol constants, IPv4 detection, JSON serialization
```

---

## Requirements

- **Android**: API 24+ (Android 7.0 or newer; tested up to Android 16)
- **Application ID**: `com.kundanm881.beamdrop`
- **Build Toolchain**: Flutter `^3.14.0`, Java 17, Android SDK

---

## Download & Install

1. Open the [**Releases**](https://github.com/kundanm881/beamdrop/releases) page.
2. Download the APK matching your device:
   - **`BeamDrop-v1.0.0-arm64-v8a.apk`** *(36.5 MB — recommended for most modern Android phones)*
   - **`BeamDrop-v1.0.0-armeabi-v7a.apk`** *(27.5 MB — older 32-bit Android phones)*
   - **`BeamDrop-v1.0.0-x86_64.apk`** *(42.4 MB — emulators / x86_64 devices)*
3. Install it on your Android device (allow **Install unknown apps** if prompted).
4. Grant Nearby Devices, Storage/Media, and Notification permissions on first launch.

> **Note:** Prebuilt release APKs in this repository are currently signed with the Android debug keystore so you can install them directly for testing and personal use.

---

## Build From Source

```bash
# 1. Clone the repository
git clone https://github.com/kundanm881/beamdrop.git
cd beamdrop

# 2. Fetch dependencies
flutter pub get

# 3. Verify static analysis and unit/widget tests
flutter analyze
flutter test

# 4. Build the release APK
flutter build apk --release
```

The generated APK will be located at:

```text
build/app/outputs/flutter-apk/app-release.apk
```

To run directly on a connected device:

```bash
flutter run
```

---

## Tech Stack

| Layer | Technology |
| --- | --- |
| UI & State | Flutter (`material_ui`), GetX |
| Internet P2P | `flutter_webrtc` (DataChannel + STUN), compact SDP codec |
| QR Codes | `qr_flutter`, `mobile_scanner` |
| Native Engine | Android Kotlin (`ServerSocket`, `NsdManager`, `WifiP2pManager`, `ConnectivityManager`) |
| Persistence | SQLite (`beamdrop_chat.db`), `SharedPreferences`, `MediaStore.Downloads` |
| Verification | On-the-fly SHA-256 (`crypto` / `MessageDigest`) |

---

## App Sharing Notes

- **Single APKs** are transferred directly as `.apk` and can be installed with one tap once *Install unknown apps* is enabled.
- **Split APKs (App Bundles)** are bundled automatically into a `.apks` ZIP containing `base.apk` and all split files so the complete package is preserved.
- Received files are saved to **`Internal Storage / Download / BeamDrop`**.

---

<div align="center">

Made with Flutter & Kotlin by **[kundanm881](https://github.com/kundanm881)**

</div>
