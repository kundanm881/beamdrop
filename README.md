<div align="center">

# BeamDrop

**Fast, private, serverless peer-to-peer messaging, voice & video calls, and file/app sharing for Android.**

Built with a **thin Flutter (Material 3 + GetX) UI** and a **native Kotlin engine** that handles permanent Device IDs, SQLite persistence, local discovery, TCP file transfers, Device ID rendezvous over the internet, and hotspot-ready WebRTC calling.

[![Flutter](https://img.shields.io/badge/Flutter-3.x%20(Material%203)-02569B?logo=flutter&logoColor=white)](https://flutter.dev)
[![GetX](https://img.shields.io/badge/State-GetX-8A2BE2)](https://pub.dev/packages/get)
[![Kotlin](https://img.shields.io/badge/Android-Native%20Kotlin-7F52FF?logo=kotlin&logoColor=white)](https://kotlinlang.org)
[![WebRTC](https://img.shields.io/badge/Calls-WebRTC%20Voice%20%26%20Video-333333?logo=webrtc&logoColor=white)](https://webrtc.org)
[![Package ID](https://img.shields.io/badge/Application%20ID-com.kundanm881.beamdrop-0E7490)](https://github.com/kundanm881/beamdrop/releases)
[![Release](https://img.shields.io/github/v/release/kundanm881/beamdrop?label=Release&color=16A34A)](https://github.com/kundanm881/beamdrop/releases)

[Download APK](https://github.com/kundanm881/beamdrop/releases) · [Screenshots](#-screenshots) · [Features](#-features) · [How It Works](#-how-it-works) · [Architecture](#-architecture) · [Build From Source](#-build-from-source)

</div>

---

## Screenshots

<p align="center">
  <img src="docs/screenshots/01_chats.png" width="210" alt="Chats list with Local and Internet badges" />
  <img src="docs/screenshots/02_chat.png" width="210" alt="1:1 chat with read receipts" />
  <img src="docs/screenshots/03_qr_connect.png" width="210" alt="Connect by permanent Device ID or QR" />
  <img src="docs/screenshots/05_nearby.png" width="210" alt="Nearby radar discovery" />
</p>
<p align="center">
  <img src="docs/screenshots/04_voice_call.png" width="210" alt="Local voice call screen" />
  <img src="docs/screenshots/07_video_call.png" width="210" alt="Live two-way video call with PiP" />
  <img src="docs/screenshots/06_settings.png" width="210" alt="Settings with permanent Device ID" />
</p>

---

## Highlights

- **Permanent Unique Device ID (`BD-XXXX-XXXX-XXXX`)** — Derived deterministically from `ANDROID_ID` via SHA-256. Never changes across restarts, clear-data, or reinstalls.
- **Connect Local or Over the Internet** — Enter a peer's Device ID (or scan their QR). BeamDrop probes local Wi-Fi/hotspot first for direct **Local TCP**; if the devices are on different networks, it automatically falls back to **Internet** via zero-server HTTPS SSE signaling (`ntfy.sh` using a hashed rendezvous topic).
- **Local & Internet Voice/Video Calls** — Full-screen dark calling UI with live timer, mute, speaker, camera toggle, camera switch, PiP preview, ring timeout, busy detection, and call history bubbles persisted in SQLite. Works even on Android Wi-Fi Hotspots (`ap0`) with zero internet thanks to `WebRtcHotspotFix` + `LocalStunServer`.
- **High-Speed File & App Sharing** — Framed TCP transfers on port `45454` with **64 KB chunks**, pause/resume/cancel/retry, SHA-256 checksum verification, and `MediaStore` saving to `Download/BeamDrop`.
- **Kotlin-First Architecture** — Kotlin owns SQLite (`beamdrop_chat.db`), discovery, local TCP server/client, Device ID signaling, notifications, thumbnails, app icons, and background foreground-service continuity. Flutter + GetX stays strictly a thin, responsive UI layer.

---

## Features

### Connecting Devices
- **Permanent Device ID (`BD-XXXX-XXXX-XXXX`)** — Copy from **Settings** or **Connect by ID or QR**.
- **QR Code Connect & Scanner** — Always works (even without local Wi-Fi/hotspot) by encoding your Device ID alongside your local IP/port when available.
- **Auto Local ↔ Internet Routing** — Probes reachable local IPs first (`700 ms` TCP check) and uses **`Local`** whenever on the same LAN/hotspot, otherwise switches cleanly to **`Internet`**.
- **Nearby Radar Discovery** — On-demand radar combining **mDNS / NSD** (`_beamdrop._tcp.`) and **Wi-Fi Direct** (`WifiP2pManager`), plus manual IP:port entry for offline LAN setups.

### Messaging & Calling
- **Unified 1:1 Chat Threads** — Keyed by permanent `device_id`, deduplicating legacy IP entries automatically, with clear **`Local`** / **`Internet`** badges.
- **Delivery & Presence Indicators** — `sending` → `sent` → `received` → `read` ticks, live typing indicators, and native Android notifications only when the chat or app is closed.
- **Voice & Video Calls** —
  - Local calls use `LocalStunServer` (minimal RFC 5389 UDP responder) + `WebRtcHotspotFix` (`disableNetworkMonitor = true` initialized once before `WebRTC.initialize()`) so Android SoftAP hotspots (`ap0` / `swlan0` / `p2p-*`) gather host candidates immediately.
  - Internet calls automatically switch to public STUN (`stun.l.google.com:19302` / `stun1.l.google.com:19302`).
  - Strict FIFO signaling queue (`Executors.newSingleThreadExecutor()`), safe non-blocking teardown, and persisted call event bubbles (`Voice call · 00:06`, `Video call · 00:50`, `No answer`, `Busy`, `Failed`).
- **Rich Previews & Shared Files Drawer** — Inline image thumbnails, full-screen zoomable viewer, APK badges, and per-peer shared files sheet.

### File & App Transfers
- **Framed Local TCP Engine** — Port `45454`, `tcpNoDelay`, `64 KB` packets, on-the-fly SHA-256 verification.
- **Pause, Resume, Cancel & Retry** — Real-time packet-level controls inside the chat timeline.
- **Installed App Sharing** — Share single `.apk` files (with one-tap install) or split App Bundles packed as `.apks`, with lazy-loaded icons and optional system-app filter.
- **External Share Target** — Receive files directly from any Android app via `ACTION_SEND` / `ACTION_SEND_MULTIPLE`.

### Personalization & Background Mode
- **Editable Profile** — Custom name, bio, avatar icon, and color accent persisted locally.
- **Theme Mode** — System, Light, or Dark Material 3 theme saved in `SharedPreferences`.
- **Background Service** — Optional foreground `BeamDropService` keeps the cached `FlutterEngine`, TCP listener, and Device ID signaling alive when the app is closed.

> **Note:** File and APK transfers currently run over direct local TCP (fast Wi-Fi / hotspot / Wi-Fi Direct). Internet fallback covers Device ID discovery, 1:1 chats, read/typing receipts, notifications, and voice/video calls.

---

## How It Works

```mermaid
flowchart LR
    A["Device A<br/>BD-XXXX-XXXX-XXXX"] --> B{"Local TCP Probe<br/>Port 45454"}
    B -- "Reachable" --> C["Local Mode<br/>TCP 64 KB + LocalStunServer"]
    B -- "Not reachable" --> D["Internet Mode<br/>Hashed ntfy.sh SSE + Public STUN"]
    C --> E["Unified 1:1 Thread & Calls<br/>Kotlin SQLite (beamdrop_chat.db)"]
    D --> E
```

1. **Identity**: Every device resolves a permanent `BD-XXXX-XXXX-XXXX` ID on launch.
2. **Discovery & Rendezvous**: Looking up a peer by Device ID checks known/discovered local IPs first; otherwise it posts a `hello` packet to the peer's SHA-256 hashed topic (`bd2_<20-hex>`) on `https://ntfy.sh`. Peers exchange `localIps` + `localPort` and automatically pick **`Local`** if reachable, else **`Internet`**.
3. **Media Calls**: Local calls initialize `PeerConnectionFactory` once with `disableNetworkMonitor = true` (`WebRtcHotspotFix`) so SoftAP interfaces like `ap0` are enumerated, and connect via `LocalStunServer`. Internet calls automatically switch to public Google STUN servers.
4. **Persistence**: All chat messages, call events, unread counters, and known peers persist in `beamdrop_chat.db` owned by Kotlin.

---

## Architecture

```text
beamdrop/
├── lib/                                   # Thin Flutter UI + GetX state management
│   ├── main.dart                          # Material 3 theme & 3-tab shell (Nearby, Chats, Settings)
│   ├── models/                            # Device, call, chat, and transfer models
│   ├── screens/                           # Chats, Chat, Call, Nearby, Settings
│   ├── services/
│   │   ├── call_service.dart              # WebRTC voice/video calls (local + internet STUN)
│   │   └── native_bridge.dart             # MethodChannel / EventChannel bridge to Kotlin
│   ├── state/app_controller.dart          # GetX controller bridging UI ↔ Kotlin
│   ├── utils/formatters.dart              # Device ID / IP / QR parsers & formatters
│   └── widgets/                           # Connect ID/QR sheet, QR scanner, radar, image preview
├── android/app/src/main/kotlin/com/beamdrop/beamdrop/
│   ├── MainActivity.kt                    # Cached FlutterEngine host activity
│   ├── BeamDropEngineHost.kt              # MethodChannel/EventChannel handlers & SAF picker
│   ├── BeamDropRuntime.kt                 # Device ID, auto local/internet routing, lifecycle
│   ├── BeamDropService.kt                 # Optional background foreground service
│   ├── InternetSignalingClient.kt         # Zero-server HTTPS SSE + POST Device ID signaling
│   ├── ChatDatabase.kt                    # SQLite (chat_messages, chat_unread, known_peers)
│   ├── TransferEngine.kt                  # Local TCP server/client, chunking, SHA-256, call relay
│   ├── DeviceDiscoveryManager.kt          # NSD mDNS + Wi-Fi Direct discovery
│   ├── LocalStunServer.kt                 # Minimal RFC 5389 UDP STUN responder for local hotspots
│   ├── WebRtcHotspotFix.kt                # Single-factory disableNetworkMonitor init for ap0/SoftAP
│   ├── ChatNotificationHelper.kt          # Native chat & incoming call notifications
│   ├── AppBrowserManager.kt               # Installed apps & split-APK exporter
│   ├── MediaThumbnailHelper.kt            # Lazy thumbnails & icons
│   ├── PermissionManager.kt               # Runtime Wi-Fi/storage/camera/mic/notification perms
│   └── Protocol.kt                        # Permanent Device ID, hashing, IP & MIME helpers
└── docs/screenshots/                      # Captured live device screenshots
```

---

## Downloads

Prebuilt split-ABI release APKs are published on the [Releases page](https://github.com/kundanm881/beamdrop/releases):

| APK | Target Devices |
| --- | --- |
| `app-arm64-v8a-release.apk` | Most modern Android phones (recommended) |
| `app-armeabi-v7a-release.apk` | Older 32-bit ARM devices |
| `app-x86_64-release.apk` | Emulators / x86_64 tablets |

---

## Build From Source

```bash
# 1. Install dependencies
flutter pub get

# 2. Analyze & run tests
flutter analyze
flutter test

# 3. Build split-ABI release APKs
flutter build apk --release --split-per-abi --no-pub
```

Output APKs are written to `build/app/outputs/flutter-apk/`.

### Requirements
- Flutter 3.x (`sdk: ^3.14.0`)
- Android SDK (`minSdk 24`, Android 7.0+)
- Application ID: `com.kundanm881.beamdrop`
