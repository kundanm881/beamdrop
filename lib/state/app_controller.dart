import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_webrtc/flutter_webrtc.dart' show RTCVideoRenderer;
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

import '../models/models.dart';
import '../screens/call_screen.dart';
import '../screens/chat_screen.dart';
import '../services/call_service.dart';
import '../services/native_bridge.dart';
import '../widgets/incoming_transfer_dialog.dart';

/// Thin GetX UI state controller.
/// All data persistence (SQLite), networking (local TCP / NSD / Wi-Fi Direct),
/// unique fixed Device ID generation, notifications, and file transfers run in Kotlin.
class AppController extends GetxController with WidgetsBindingObserver {
  AppController({NativeBridge? bridge}) : _bridge = bridge ?? NativeBridge.instance;

  final NativeBridge _bridge;
  StreamSubscription<NativeEvent>? _eventSub;
  late final CallService _callService;

  final isReady = false.obs;
  final deviceInfo = Rxn<DeviceInfo>();
  final permissions = PermissionState.initial().obs;
  final wifiDirect = WifiDirectState.initial().obs;

  final lanDiscovering = false.obs;
  final p2pDiscovering = false.obs;
  final serverRunning = true.obs;
  final backgroundEnabled = true.obs;
  final backgroundServiceRunning = false.obs;
  final creatingWifiDirectGroup = false.obs;
  final themeMode = ThemeMode.system.obs;
  final currentTabIndex = 1.obs; // Default to Chats tab

  // Discovered & persisted local peers (keyed by permanent fixed device ID).
  final peers = <PeerDevice>[].obs;
  final knownPeersById = <String, PeerDevice>{}.obs;
  final stagedItems = <ShareItem>[].obs;
  final installedApps = <InstalledApp>[].obs;
  final loadingApps = false.obs;
  final includeSystemApps = false.obs;
  bool _appsLoadedOnce = false;

  final activeTransfers = <String, TransferProgress>{}.obs;
  final history = <TransferRecord>[].obs;
  final incomingQueue = <IncomingRequest>[].obs;
  final Map<String, ({PeerDevice peer, List<ShareItem> items})>
      _sentItemsByBatch = {};

  final chatMessagesByPeer = <String, List<ChatMessage>>{}.obs;
  final chatUnreadByPeer = <String, int>{}.obs;
  final typingByPeer = <String, bool>{}.obs;
  final activeChatPeerId = Rxn<String>();
  final Map<String, Timer> _typingResetTimers = {};
  final Set<String> _sentReadIds = {};
  int _chatCounter = 0;

  final Map<String, Rxn<Uint8List>> _iconObservables = {};
  final Set<String> _fetchingIcons = {};
  final Map<String, Rxn<Uint8List>> _thumbObservables = {};
  final Set<String> _fetchingThumbs = {};

  bool _callScreenOpen = false;
  String? _shownIncomingBatchId;

  bool get hasActiveTransfers =>
      activeTransfers.values.any((t) => !t.isFinished);

  bool get appsLoadedOnce => _appsLoadedOnce;

  int get totalUnreadChats =>
      chatUnreadByPeer.values.fold<int>(0, (sum, c) => sum + c);

  String get selfDeviceId => deviceInfo.value?.id ?? '';

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    _callService = CallService(
      sendSignal: (peerId, ip, port, transport, signal) => _bridge.sendCallSignal(
        peerId: peerId,
        targetIp: ip,
        targetPort: port,
        transport: transport,
        signalJson: jsonEncode(signal),
      ),
      requestCallPermissions: (isVideo) =>
          _bridge.requestCallPermissions(video: isVideo),
      onCallEvent: _recordCallEvent,
      onShowIncomingNotification: (peerId, peerIp, peerName, peerPort, isVideo) {
        unawaited(
          _bridge.showCallNotification(
            peerId: peerId,
            peerIp: peerIp,
            peerName: peerName,
            peerPort: peerPort,
            isVideo: isVideo,
          ),
        );
      },
      onCancelIncomingNotification: () {
        unawaited(_bridge.cancelCallNotification());
      },
      isUiInForeground: () =>
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
      ensureHotspotMode: () => _bridge.enableWebRtcHotspotMode(),
    );
    unawaited(init());
  }

  Future<void> init() async {
    if (isReady.value) return;
    isReady.value = true;
    _eventSub = _bridge.events.listen(_handleNativeEvent);

    try {
      final results = await Future.wait<dynamic>([
        _bridge.getDeviceInfo(),
        _bridge.getPermissions(),
        _bridge.getPeers(),
        _bridge.getHistory(),
        _bridge.getWifiDirectState(),
        _bridge.consumePendingSharedItems(),
        _bridge.getStoredChats(),
      ]);

      final info = results[0] as DeviceInfo;
      deviceInfo.value = info;
      backgroundEnabled.value = info.backgroundEnabled;
      backgroundServiceRunning.value = info.backgroundServiceRunning;
      themeMode.value = _parseThemeMode(info.themeMode);
      includeSystemApps.value = info.includeSystemApps;

      permissions.value = results[1] as PermissionState;
      peers.assignAll(results[2] as List<PeerDevice>);
      history.assignAll(results[3] as List<TransferRecord>);
      wifiDirect.value = results[4] as WifiDirectState;
      _hydrateStoredChats(results[6] as Map<dynamic, dynamic>?);

      for (final p in peers) {
        _upsertKnownPeer(p);
      }

      final shared = results[5] as List<ShareItem>;
      if (shared.isNotEmpty) {
        addStagedItems(shared);
        currentTabIndex.value = 0;
      }

      if (!permissions.value.allCoreGranted) {
        permissions.value = await _bridge.requestPermissions();
      }

      final pendingMessages = await _bridge.consumePendingChatMessages();
      for (final raw in pendingMessages) {
        _ingestIncomingChatMessage(raw);
      }

      final openChatPayload = await _bridge.consumePendingOpenChat();
      if (openChatPayload != null) {
        _openChatFromPayload(openChatPayload);
      }
    } catch (_) {
      // Ignore startup errors; subsequent refreshes retry automatically.
    }
  }

  void _hydrateStoredChats(Map<dynamic, dynamic>? snapshot) {
    if (snapshot == null) return;
    final rawPeers = (snapshot['peers'] as List<dynamic>?) ?? const [];
    for (final raw in rawPeers) {
      if (raw is! Map) continue;
      final peer = PeerDevice.fromMap(raw);
      if (peer.id.isNotEmpty) {
        knownPeersById[peer.id] = peer;
      }
    }
    if (rawPeers.isNotEmpty) knownPeersById.refresh();

    final rawMessages = (snapshot['messages'] as List<dynamic>?) ?? const [];
    for (final raw in rawMessages) {
      if (raw is! Map) continue;
      final msg = ChatMessage.fromMap(raw);
      if (msg.id.isEmpty || msg.peerId.isEmpty) continue;
      final list = chatMessagesByPeer.putIfAbsent(msg.peerId, () => []);
      if (!list.any((e) => e.id == msg.id)) {
        list.add(msg);
      }
    }
    chatMessagesByPeer.refresh();

    final rawUnread = snapshot['unread'] as Map<dynamic, dynamic>?;
    if (rawUnread != null) {
      rawUnread.forEach((k, v) {
        final key = k.toString();
        final count = (v as num?)?.toInt() ?? 0;
        if (key.isNotEmpty && count > 0) {
          chatUnreadByPeer[key] = count;
        }
      });
      chatUnreadByPeer.refresh();
    }
  }

  void _handleNativeEvent(NativeEvent event) {
    switch (event.type) {
      case 'peers':
        final raw = (event.data['peers'] as List<dynamic>?) ?? const [];
        final list = raw
            .whereType<Map<dynamic, dynamic>>()
            .map(PeerDevice.fromMap)
            .toList();
        peers.assignAll(list);
        for (final p in list) {
          if (knownPeersById.containsKey(p.id) ||
              p.status == 'connected' ||
              p.transport == 'manual') {
            _upsertKnownPeer(p);
          }
        }
        break;

      case 'peerInfo':
        final id = (event.data['deviceId'] as String?)?.trim() ?? '';
        final ip = (event.data['localIp'] as String?)?.trim() ?? '0.0.0.0';
        final name = (event.data['name'] as String?)?.trim() ?? (ip != '0.0.0.0' ? ip : id);
        final port = ((event.data['localPort'] as num?)?.toInt()) ?? 45454;
        final transport = (event.data['transport'] as String?)?.trim() ?? 'lan';
        if (id.isNotEmpty) {
          _upsertKnownPeer(
            PeerDevice(
              id: id,
              name: name,
              ip: ip,
              port: port,
              transport: transport.isEmpty ? 'lan' : transport,
              status: 'connected',
              lastSeenMs: DateTime.now().millisecondsSinceEpoch,
            ),
          );
        }
        break;

      case 'discoveryState':
        if (event.data.containsKey('lanDiscovering')) {
          lanDiscovering.value =
              (event.data['lanDiscovering'] as bool?) ?? lanDiscovering.value;
        }
        if (event.data.containsKey('p2pDiscovering')) {
          p2pDiscovering.value =
              (event.data['p2pDiscovering'] as bool?) ?? p2pDiscovering.value;
        }
        break;

      case 'wifiDirectState':
        wifiDirect.value = WifiDirectState.fromMap(event.data);
        break;

      case 'serverState':
        serverRunning.value =
            (event.data['running'] as bool?) ?? serverRunning.value;
        break;

      case 'backgroundServiceState':
        backgroundServiceRunning.value =
            (event.data['running'] as bool?) ?? backgroundServiceRunning.value;
        if (event.data.containsKey('enabled')) {
          backgroundEnabled.value =
              (event.data['enabled'] as bool?) ?? backgroundEnabled.value;
        }
        break;

      case 'transferProgress':
        final progress = TransferProgress.fromMap(event.data);
        final prev = activeTransfers[progress.batchId];
        if (prev != null &&
            ((prev.status == 'cancelled' && progress.status != 'cancelled') ||
                (prev.status == 'paused' &&
                    progress.status == 'transferring'))) {
          return;
        }
        if (progress.status == 'completed') {
          _sentItemsByBatch.remove(progress.batchId);
        }
        activeTransfers[progress.batchId] = progress;
        break;

      case 'historyUpdated':
        final raw = (event.data['history'] as List<dynamic>?) ?? const [];
        history.assignAll(
          raw.whereType<Map<dynamic, dynamic>>().map(TransferRecord.fromMap),
        );
        break;

      case 'incomingRequest':
        final req = IncomingRequest.fromMap(event.data);
        if (!incomingQueue.any((r) => r.batchId == req.batchId)) {
          incomingQueue.add(req);
          _presentNextIncomingDialog();
        }
        break;

      case 'externalShare':
        final raw = (event.data['items'] as List<dynamic>?) ?? const [];
        final items = raw
            .whereType<Map<dynamic, dynamic>>()
            .map(ShareItem.fromMap)
            .toList();
        if (items.isNotEmpty) {
          addStagedItems(items);
          setTab(0);
        }
        break;

      case 'chatMessage':
        _ingestIncomingChatMessage(event.data);
        break;

      case 'chatAck':
        final ackPeerId = (event.data['peerId'] as String?)?.trim() ?? '';
        final ackMsgId = (event.data['messageId'] as String?)?.trim() ?? '';
        final ackStatus = (event.data['status'] as String?)?.trim() ?? 'received';
        if (ackPeerId.isNotEmpty && ackMsgId.isNotEmpty) {
          final list = List<ChatMessage>.from(chatMessagesByPeer[ackPeerId] ?? const []);
          final idx = list.indexWhere((m) => m.id == ackMsgId);
          if (idx >= 0 && list[idx].status != 'read') {
            list[idx] = list[idx].copyWith(status: ackStatus, error: null);
            chatMessagesByPeer[ackPeerId] = list;
            chatMessagesByPeer.refresh();
          }
        }
        break;

      case 'chatRead':
        final peerId = (event.data['peerId'] as String?)?.trim() ??
            (event.data['peerIp'] as String?)?.trim() ??
            '';
        final rawIds = (event.data['messageIds'] as List<dynamic>?) ?? const [];
        final ids = rawIds.whereType<String>().toSet();
        if (peerId.isNotEmpty && ids.isNotEmpty) {
          _markMessagesRead(peerId, ids);
        }
        break;

      case 'chatTyping':
        final peerId = (event.data['peerId'] as String?)?.trim() ??
            (event.data['peerIp'] as String?)?.trim() ??
            '';
        final peerIp = (event.data['peerIp'] as String?)?.trim() ?? '';
        final peerName = (event.data['peerName'] as String?) ?? peerIp;
        final peerPort = ((event.data['peerPort'] as num?)?.toInt()) ?? 45454;
        final isTyping = (event.data['isTyping'] as bool?) ?? false;
        if (peerId.isNotEmpty) {
          if (peerIp.isNotEmpty) {
            _upsertKnownPeer(
              PeerDevice(
                id: peerId,
                name: peerName,
                ip: peerIp,
                port: peerPort,
                transport: 'lan',
                status: 'connected',
              ),
            );
          }
          _setPeerTyping(peerId, isTyping);
        }
        break;

      case 'callSignal':
        final peerId = (event.data['peerId'] as String?)?.trim() ??
            (event.data['peerIp'] as String?)?.trim() ??
            '';
        final peerIp = (event.data['peerIp'] as String?)?.trim() ?? '0.0.0.0';
        final peerName = (event.data['peerName'] as String?) ?? peerIp;
        final peerPort = ((event.data['peerPort'] as num?)?.toInt()) ?? 45454;
        final peerStunPort = ((event.data['peerStunPort'] as num?)?.toInt()) ?? 0;
        final transport = (event.data['transport'] as String?)?.trim() ?? 'lan';
        final rawJson = event.data['signalJson'] as String?;
        if (peerId.isNotEmpty &&
            rawJson != null &&
            rawJson.isNotEmpty) {
          try {
            final sig = Map<String, dynamic>.from(jsonDecode(rawJson) as Map);
            _upsertKnownPeer(
              PeerDevice(
                id: peerId,
                name: peerName,
                ip: peerIp,
                port: peerPort,
                transport: transport.isEmpty ? 'lan' : transport,
                status: 'connected',
              ),
            );
            _handleIncomingCallSignal(
              peerId: peerId,
              peerIp: peerIp,
              peerName: peerName,
              peerPort: peerPort,
              peerStunPort: peerStunPort,
              transport: transport.isEmpty ? 'lan' : transport,
              signal: sig,
            );
          } catch (_) {}
        }
        break;

      case 'openChat':
        _openChatFromPayload(event.data);
        break;
    }
  }

  void _presentNextIncomingDialog() {
    if (_shownIncomingBatchId != null || incomingQueue.isEmpty) return;
    if (Get.overlayContext == null) return;
    final req = incomingQueue.first;
    _shownIncomingBatchId = req.batchId;

    Get.dialog<void>(
      IncomingTransferDialog(
        request: req,
        onAccept: () {
          Get.back<void>();
          respondToIncoming(req.batchId, true);
        },
        onDecline: () {
          Get.back<void>();
          respondToIncoming(req.batchId, false);
        },
      ),
      barrierDismissible: false,
    ).whenComplete(() {
      _shownIncomingBatchId = null;
      if (incomingQueue.isNotEmpty) {
        _presentNextIncomingDialog();
      }
    });
  }

  void setTab(int index) {
    if (currentTabIndex.value != index) {
      currentTabIndex.value = index;
    }
  }

  ThemeMode _parseThemeMode(String raw) => switch (raw.toLowerCase()) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };

  String _themeModeToString(ThemeMode mode) => switch (mode) {
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
      };

  void setThemeMode(ThemeMode mode) {
    themeMode.value = mode;
    unawaited(_bridge.setThemeMode(_themeModeToString(mode)));
  }

  Future<void> refreshDeviceInfo() async {
    try {
      deviceInfo.value = await _bridge.getDeviceInfo();
      permissions.value = await _bridge.getPermissions();
    } catch (_) {}
  }

  Future<void> updateProfile({
    required String name,
    required String bio,
    required String avatar,
    required int color,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) return;
    try {
      deviceInfo.value = await _bridge.updateProfile(
        name: trimmedName,
        bio: bio.trim(),
        avatar: avatar,
        color: color,
      );
    } catch (_) {}
  }

  Future<void> setBackgroundService(bool enabled) async {
    try {
      final res = await _bridge.setBackgroundService(enabled);
      backgroundEnabled.value = res.enabled;
      backgroundServiceRunning.value = res.running;
    } catch (_) {}
  }

  Future<void> requestPermissions() async {
    try {
      permissions.value = await _bridge.requestPermissions();
    } catch (_) {}
  }

  Future<void> openInstallSettings() => _bridge.openInstallPermissionSettings();
  Future<void> openAppSettings() => _bridge.openAppSettings();

  Future<void> startDiscovery({String mode = 'all'}) async {
    try {
      await _bridge.startDiscovery(mode: mode);
      peers.assignAll(await _bridge.getPeers());
      deviceInfo.value = await _bridge.getDeviceInfo();
    } catch (_) {}
  }

  Future<void> stopDiscovery() async {
    try {
      await _bridge.stopDiscovery();
      lanDiscovering.value = false;
      p2pDiscovering.value = false;
    } catch (_) {}
  }

  Future<void> connectWifiDirect(PeerDevice peer) async {
    final addr = peer.deviceAddress;
    if (addr == null || addr.isEmpty) return;
    await _bridge.connectWifiDirect(addr);
  }

  Future<void> createWifiDirectGroup() async {
    if (creatingWifiDirectGroup.value) return;
    creatingWifiDirectGroup.value = true;
    try {
      final res = await _bridge.createWifiDirectGroup();
      if (res.ok) await refreshDeviceInfo();
    } catch (_) {} finally {
      creatingWifiDirectGroup.value = false;
    }
  }

  Future<void> disconnectWifiDirect() async {
    await _bridge.disconnectWifiDirect();
  }

  Future<PeerDevice?> addManualPeer({
    required String name,
    required String ip,
    required int port,
    String? knownId,
  }) async {
    try {
      final peer = await _bridge.addManualPeer(name: name, ip: ip, port: port);
      peers.assignAll(await _bridge.getPeers());
      final initial = (knownId != null && knownId.isNotEmpty)
          ? peer.copyWith(id: knownId, status: 'connected')
          : peer.copyWith(status: 'connected');
      _upsertKnownPeer(initial);
      unawaited(
        _bridge.sendPeerInfo(targetIp: peer.ip, targetPort: peer.port).then((info) {
          if (info != null) {
            final resolvedId = (info['deviceId'] as String?)?.trim() ?? initial.id;
            final resolvedName = (info['name'] as String?)?.trim() ?? initial.name;
            final resolvedIp = (info['localIp'] as String?)?.trim() ?? initial.ip;
            final resolvedPort =
                (info['localPort'] as num?)?.toInt() ?? initial.port;
            if (resolvedId != initial.id) {
              knownPeersById.remove(initial.id);
            }
            _upsertKnownPeer(
              PeerDevice(
                id: resolvedId,
                name: resolvedName,
                ip: resolvedIp,
                port: resolvedPort,
                transport: 'manual',
                status: 'connected',
                lastSeenMs: DateTime.now().millisecondsSinceEpoch,
              ),
            );
          }
        }),
      );
      return initial;
    } catch (_) {
      return null;
    }
  }

  Future<void> removeManualPeer(String id) async {
    await _bridge.removeManualPeer(id);
    peers.assignAll(await _bridge.getPeers());
  }

  void _upsertKnownPeer(PeerDevice peer) {
    if (peer.id.isEmpty) return;
    final prev = knownPeersById[peer.id];
    final nextName = (peer.name.trim().isNotEmpty && peer.name != peer.ip)
        ? peer.name.trim()
        : (prev?.name ?? peer.name);
    knownPeersById[peer.id] = peer.copyWith(
      name: nextName,
      lastSeenMs: peer.lastSeenMs > 0
          ? peer.lastSeenMs
          : DateTime.now().millisecondsSinceEpoch,
    );
    knownPeersById.refresh();
  }

  PeerDevice livePeerFor(PeerDevice fallback) {
    final liveFromScan = peers.firstWhereOrNull(
      (p) => p.id == fallback.id || (p.ip.isNotEmpty && p.ip == fallback.ip),
    );
    final known = knownPeersById[fallback.id];
    if (liveFromScan != null) {
      return liveFromScan.copyWith(
        id: known?.id ?? liveFromScan.id,
        name: (known != null && known.name != known.ip)
            ? known.name
            : liveFromScan.name,
      );
    }
    return known ?? fallback;
  }

  String peerDisplayStatus(PeerDevice peer) {
    final live = livePeerFor(peer);
    if (live.isInternet) {
      return live.status == 'connected'
          ? 'Internet · Connected'
          : 'Internet · Ready';
    }
    final prefix = live.transport == 'wifi_direct' ? 'Wi-Fi Direct' : 'Local';
    return live.status == 'connected'
        ? '$prefix · Connected'
        : '$prefix · ${live.ip}';
  }

  Future<({bool ok, PeerDevice? peer, String? transport, bool pending, String? error})>
      connectByDeviceId(String deviceId, {String? name}) async {
    final res = await _bridge.connectByDeviceId(deviceId: deviceId, name: name);
    final peer = res.peer;
    if (res.ok && peer != null) {
      _upsertKnownPeer(peer);
    }
    return res;
  }

  // ─── Installed Apps & Thumbnails (handled in Kotlin) ─────────────────────

  Future<void> loadInstalledApps({
    bool? includeSystem,
    bool forceRefresh = false,
  }) async {
    if (includeSystem != null) {
      includeSystemApps.value = includeSystem;
      unawaited(_bridge.setIncludeSystemApps(includeSystem));
    }
    loadingApps.value = true;
    try {
      installedApps.assignAll(
        await _bridge.getInstalledApps(
          includeSystem: includeSystemApps.value,
          forceRefresh: forceRefresh,
        ),
      );
      _appsLoadedOnce = true;
    } catch (_) {} finally {
      loadingApps.value = false;
    }
  }

  Rxn<Uint8List> iconObservableFor(String packageName) {
    final rx = _iconObservables.putIfAbsent(packageName, () => Rxn<Uint8List>());
    if (rx.value == null && !_fetchingIcons.contains(packageName)) {
      _fetchingIcons.add(packageName);
      unawaited(
        _bridge.getAppIcon(packageName).then((bytes) {
          if (bytes != null && bytes.isNotEmpty) rx.value = bytes;
        }).whenComplete(() => _fetchingIcons.remove(packageName)),
      );
    }
    return rx;
  }

  Rxn<Uint8List> thumbnailObservableFor(TransferRecord record) {
    final path = record.savedPath ?? '';
    final key = '${record.id}|$path';
    final rx = _thumbObservables.putIfAbsent(key, () => Rxn<Uint8List>());
    if (rx.value == null &&
        path.isNotEmpty &&
        !_fetchingThumbs.contains(key)) {
      _fetchingThumbs.add(key);
      unawaited(
        _bridge
            .getFileThumbnail(
              path: path,
              mimeType: record.mimeType,
              name: record.itemName,
              maxSize: 520,
            )
            .then((bytes) {
          if (bytes != null && bytes.isNotEmpty) rx.value = bytes;
        }).whenComplete(() => _fetchingThumbs.remove(key)),
      );
    }
    return rx;
  }

  Future<Uint8List?> loadFullImagePreview(TransferRecord record) async {
    final path = record.savedPath;
    if (path == null || path.isEmpty) return null;
    return _bridge.getFileThumbnail(
      path: path,
      mimeType: record.mimeType,
      name: record.itemName,
      maxSize: 1440,
    );
  }

  // ─── File Transfer Queue & Controls ──────────────────────────────────────

  void addStagedItems(List<ShareItem> items) {
    for (final item in items) {
      if (!stagedItems
          .any((e) => e.uriOrPath == item.uriOrPath && e.name == item.name)) {
        stagedItems.add(item);
      }
    }
  }

  Future<void> sendQueueToPeer(PeerDevice peer) async {
    final live = livePeerFor(peer);
    if (stagedItems.isEmpty || !live.canSendDirectly) return;
    try {
      final items = List<ShareItem>.from(stagedItems);
      await _bridge.sendItems(
        targetIp: live.ip,
        targetPort: live.port,
        targetName: live.name,
        items: items,
      );
      stagedItems.clear();
    } catch (_) {}
  }

  Future<void> sendFilesDirectlyToPeer(
    PeerDevice peer,
    List<ShareItem> items,
  ) async {
    final live = livePeerFor(peer);
    if (items.isEmpty || !live.canSendDirectly) return;
    try {
      final batchId = await _bridge.sendItems(
        targetIp: live.ip,
        targetPort: live.port,
        targetName: live.name,
        items: items,
      );
      if (batchId.isNotEmpty) {
        _sentItemsByBatch[batchId] = (peer: live, items: List.from(items));
      }
    } catch (_) {}
  }

  Future<void> pickAndSendFiles(
    PeerDevice peer, {
    String mimeType = '*/*',
    List<String>? extraMimeTypes,
  }) async {
    try {
      final picked = await _bridge.pickFiles(
        mimeType: mimeType,
        multiple: true,
        extraMimeTypes: extraMimeTypes,
      );
      if (picked.isNotEmpty) {
        await sendFilesDirectlyToPeer(peer, picked);
      }
    } catch (_) {}
  }

  Future<void> respondToIncoming(String batchId, bool accept) async {
    incomingQueue.removeWhere((r) => r.batchId == batchId);
    await _bridge.respondIncomingTransfer(batchId: batchId, accept: accept);
  }

  Future<void> cancelTransfer(String batchId) async {
    final prev = activeTransfers[batchId];
    if (prev != null && !prev.isFinished) {
      activeTransfers[batchId] = TransferProgress(
        batchId: prev.batchId,
        direction: prev.direction,
        peerName: prev.peerName,
        peerIp: prev.peerIp,
        status: 'cancelled',
        itemName: prev.itemName,
        itemIndex: prev.itemIndex,
        itemCount: prev.itemCount,
        bytesTransferred: prev.bytesTransferred,
        totalBytes: prev.totalBytes,
        progress: prev.progress,
        speedBps: 0,
        etaSeconds: 0,
        verified: false,
        error: 'Cancelled',
      );
    }
    await _bridge.cancelTransfer(batchId);
  }

  Future<void> pauseTransfer(String batchId) async {
    final prev = activeTransfers[batchId];
    if (prev != null && !prev.isFinished && prev.status != 'paused') {
      activeTransfers[batchId] = TransferProgress(
        batchId: prev.batchId,
        direction: prev.direction,
        peerName: prev.peerName,
        peerIp: prev.peerIp,
        status: 'paused',
        itemName: prev.itemName,
        itemIndex: prev.itemIndex,
        itemCount: prev.itemCount,
        bytesTransferred: prev.bytesTransferred,
        totalBytes: prev.totalBytes,
        progress: prev.progress,
        speedBps: 0,
        etaSeconds: 0,
        verified: false,
      );
    }
    await _bridge.pauseTransfer(batchId);
  }

  Future<void> resumeTransfer(String batchId) async {
    final prev = activeTransfers[batchId];
    if (prev != null && prev.status == 'paused') {
      activeTransfers[batchId] = TransferProgress(
        batchId: prev.batchId,
        direction: prev.direction,
        peerName: prev.peerName,
        peerIp: prev.peerIp,
        status: 'transferring',
        itemName: prev.itemName,
        itemIndex: prev.itemIndex,
        itemCount: prev.itemCount,
        bytesTransferred: prev.bytesTransferred,
        totalBytes: prev.totalBytes,
        progress: prev.progress,
        speedBps: 0,
        etaSeconds: 0,
        verified: false,
      );
    }
    await _bridge.resumeTransfer(batchId);
  }

  Future<void> retryTransfer(String batchId) async {
    final snapshot = _sentItemsByBatch[batchId];
    if (snapshot == null) return;
    activeTransfers.remove(batchId);
    _sentItemsByBatch.remove(batchId);
    await sendFilesDirectlyToPeer(snapshot.peer, snapshot.items);
  }

  void dismissTransferBubble(String batchId) {
    activeTransfers.remove(batchId);
    _sentItemsByBatch.remove(batchId);
  }

  bool canRetryTransfer(String batchId) =>
      _sentItemsByBatch.containsKey(batchId);

  Future<void> openHistoryRecord(TransferRecord record) async {
    final path = record.savedPath;
    if (path == null || path.isEmpty) return;
    await _bridge.openFile(path: path, mimeType: record.mimeType);
  }

  Future<void> deleteTransferRecord(String recordId) async {
    history.removeWhere((r) => r.id == recordId);
    await _bridge.deleteHistoryRecord(recordId);
  }

  void dismissFinishedTransfer(String batchId) => dismissTransferBubble(batchId);

  Future<Uint8List?> loadFullImageBytes(TransferRecord record) =>
      loadFullImagePreview(record);

  PeerDevice resolveChatPeer(String ip, String name, int port) {
    for (final p in knownPeersById.values) {
      if (p.ip == ip) return livePeerFor(p);
    }
    for (final p in peers) {
      if (p.ip == ip) return livePeerFor(p);
    }
    return PeerDevice(
      id: ip,
      name: name,
      ip: ip,
      port: port,
      transport: 'lan',
      status: 'connected',
    );
  }

  Future<void> deleteTransfersForPeer(String peerIp) async {
    history.removeWhere((r) => r.peerIp == peerIp);
    await _bridge.deleteHistoryForPeer(peerIp);
  }

  // ─── Chats (persisted in Kotlin SQLite) ──────────────────────────────────

  List<PeerDevice> get chatThreadPeers {
    final map = <String, PeerDevice>{};
    for (final p in knownPeersById.values) {
      map[p.id] = livePeerFor(p);
    }
    for (final p in peers) {
      if (p.status == 'connected' || chatMessagesByPeer.containsKey(p.id)) {
        map.putIfAbsent(p.id, () => p);
      }
    }
    for (final peerId in chatMessagesByPeer.keys) {
      final msgs = chatMessagesByPeer[peerId] ?? const [];
      if (msgs.isNotEmpty && !map.containsKey(peerId)) {
        final last = msgs.last;
        map[peerId] = PeerDevice(
          id: peerId,
          name: last.peerName,
          ip: last.peerIp,
          port: last.peerPort,
          transport: 'lan',
          status: 'connected',
          lastSeenMs: last.timestampMs,
        );
      }
    }
    // Deduplicate legacy IP-keyed entries when a permanent BD- Device ID peer
    // exists for the same local IP address.
    final permanentIps = <String>{
      for (final p in map.values)
        if (p.id.startsWith('BD-') && p.hasLocalIp) p.ip,
    };
    final list = map.values
        .where((p) => p.id.startsWith('BD-') || !permanentIps.contains(p.ip))
        .toList();
    list.sort((a, b) {
      final ta = lastActivityForPeer(a).timestampMs;
      final tb = lastActivityForPeer(b).timestampMs;
      if (ta != tb) return tb.compareTo(ta);
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return list;
  }

  List<ChatMessage> messagesForPeer(String peerId) =>
      chatMessagesByPeer[peerId] ?? const [];

  List<TransferRecord> recordsForPeer(PeerDevice peer) {
    final live = livePeerFor(peer);
    final list = history
        .where((r) => r.peerIp == peer.ip || r.peerIp == live.ip)
        .toList();
    list.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    return list;
  }

  List<ChatTimelineItem> timelineForPeer(PeerDevice peer) {
    final live = livePeerFor(peer);
    final items = <ChatTimelineItem>[];
    for (final msg in messagesForPeer(peer.id)) {
      items.add(ChatTimelineItem.message(msg));
    }
    for (final rec in recordsForPeer(peer)) {
      items.add(ChatTimelineItem.transfer(rec));
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final prog in activeTransfers.values) {
      final matches = prog.peerIp == peer.ip || prog.peerIp == live.ip;
      final show = !prog.isFinished ||
          prog.status == 'cancelled' ||
          prog.status == 'failed';
      if (matches && show) {
        items.add(ChatTimelineItem.active(prog, now));
      }
    }
    items.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    return items;
  }

  ({String preview, int timestampMs, bool isTransfer, ChatMessage? lastMessage})
      lastActivityForPeer(PeerDevice peer) {
    final msgs = messagesForPeer(peer.id);
    final recs = recordsForPeer(peer);
    final lastMsg = msgs.isNotEmpty ? msgs.last : null;
    final lastRec = recs.isNotEmpty ? recs.last : null;
    if (lastMsg == null && lastRec == null) {
      return (preview: '', timestampMs: 0, isTransfer: false, lastMessage: null);
    }
    if (lastRec != null &&
        (lastMsg == null || lastRec.timestampMs > lastMsg.timestampMs)) {
      final prefix = lastRec.direction == 'sent' ? 'Sent: ' : 'Received: ';
      return (
        preview: '$prefix${lastRec.itemName}',
        timestampMs: lastRec.timestampMs,
        isTransfer: true,
        lastMessage: lastMsg,
      );
    }
    return (
      preview: lastMsg!.text,
      timestampMs: lastMsg.timestampMs,
      isTransfer: false,
      lastMessage: lastMsg,
    );
  }

  int unreadChatCountFor(String peerId) => chatUnreadByPeer[peerId] ?? 0;

  bool isPeerTyping(String peerId) => typingByPeer[peerId] == true;

  void openChat(PeerDevice peer) {
    final live = livePeerFor(peer);
    activeChatPeerId.value = live.id;
    chatUnreadByPeer.remove(live.id);
    _upsertKnownPeer(live);
    unawaited(_bridge.setActiveChatPeer(live.id));
    unawaited(_bridge.setChatUnread(live.id, 0));
    unawaited(_sendReadReceiptsForPeer(live));
  }

  void closeChat(String peerId) {
    if (activeChatPeerId.value == peerId) {
      activeChatPeerId.value = null;
      unawaited(_bridge.setActiveChatPeer(null));
    }
  }

  Future<void> sendChatMessage(PeerDevice peer, String rawText) async {
    final text = rawText.trim();
    if (text.isEmpty) return;
    final live = livePeerFor(peer);
    if (!live.canSendDirectly) return;
    _upsertKnownPeer(live);

    final id = 'msg_${DateTime.now().microsecondsSinceEpoch}_${++_chatCounter}';
    final outgoing = ChatMessage(
      id: id,
      peerId: live.id,
      peerIp: live.ip,
      peerName: live.name,
      peerPort: live.port,
      text: text,
      direction: 'sent',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      status: 'sending',
    );
    _appendChatMessage(outgoing);
    await _deliverChatMessage(live, outgoing);
  }

  Future<void> retryChatMessage(PeerDevice peer, ChatMessage msg) async {
    final live = livePeerFor(peer);
    final updated = msg.copyWith(status: 'sending', error: null);
    _updateChatMessage(live.id, updated);
    await _deliverChatMessage(live, updated);
  }

  Future<void> _deliverChatMessage(PeerDevice peer, ChatMessage msg) async {
    try {
      final res = await _bridge.sendChatMessage(
        peerId: peer.id,
        targetIp: peer.ip,
        targetPort: peer.port,
        peerName: peer.name,
        messageId: msg.id,
        text: msg.text,
        transport: peer.transport,
      );
      if (res.ok) {
        final route = res.transport;
        if (route != null && route.isNotEmpty && route != peer.transport) {
          _upsertKnownPeer(peer.copyWith(transport: route, status: 'connected'));
        }
        _updateChatMessage(
          peer.id,
          msg.copyWith(status: res.status ?? 'received', error: null),
        );
      } else {
        _updateChatMessage(
          peer.id,
          msg.copyWith(status: 'failed', error: res.error ?? 'Delivery failed'),
        );
      }
    } catch (e) {
      _updateChatMessage(peer.id, msg.copyWith(status: 'failed', error: '$e'));
    }
  }

  Future<void> setChatTyping(PeerDevice peer, bool isTyping) async {
    final live = livePeerFor(peer);
    if (!live.canSendDirectly) return;
    await _bridge.sendChatTyping(
      peerId: live.id,
      targetIp: live.ip,
      targetPort: live.port,
      isTyping: isTyping,
    );
  }

  void deleteMessage(String peerId, String messageId) {
    final list = List<ChatMessage>.from(chatMessagesByPeer[peerId] ?? const []);
    list.removeWhere((m) => m.id == messageId);
    chatMessagesByPeer[peerId] = list;
    chatMessagesByPeer.refresh();
    unawaited(_bridge.deleteChatMessage(messageId));
  }

  void clearChat(String peerId) {
    chatMessagesByPeer.remove(peerId);
    chatUnreadByPeer.remove(peerId);
    chatMessagesByPeer.refresh();
    chatUnreadByPeer.refresh();
    unawaited(_bridge.clearChatThread(peerId));
  }

  void removeConnection(PeerDevice peer) {
    final live = livePeerFor(peer);
    clearChat(peer.id);
    unawaited(deleteTransfersForPeer(live.ip));
    knownPeersById.remove(peer.id);
    typingByPeer.remove(peer.id);
    unawaited(_bridge.deleteKnownPeer(peer.id));
    if (peer.transport == 'manual') {
      unawaited(removeManualPeer(peer.id));
    }
  }

  void _ingestIncomingChatMessage(Map<dynamic, dynamic> data) {
    final msg = ChatMessage.fromMap(data);
    if (msg.id.isEmpty || msg.peerId.isEmpty) return;
    final list = chatMessagesByPeer[msg.peerId] ?? const [];
    if (list.any((e) => e.id == msg.id)) return;
    final transport = (data['transport'] as String?)?.trim() ?? 'lan';

    _upsertKnownPeer(
      PeerDevice(
        id: msg.peerId,
        name: msg.peerName,
        ip: msg.peerIp,
        port: msg.peerPort,
        transport: transport.isEmpty ? 'lan' : transport,
        status: 'connected',
        lastSeenMs: msg.timestampMs,
      ),
    );
    _setPeerTyping(msg.peerId, false);
    _appendChatMessage(msg, persist: false);

    if (activeChatPeerId.value == msg.peerId) {
      unawaited(_sendReadReceiptsForPeer(livePeerFor(
        PeerDevice(
          id: msg.peerId,
          name: msg.peerName,
          ip: msg.peerIp,
          port: msg.peerPort,
          transport: transport.isEmpty ? 'lan' : transport,
        ),
      )));
    } else {
      chatUnreadByPeer[msg.peerId] = (chatUnreadByPeer[msg.peerId] ?? 0) + 1;
      chatUnreadByPeer.refresh();
    }
  }

  Future<void> _sendReadReceiptsForPeer(PeerDevice peer) async {
    final unreadIds = messagesForPeer(peer.id)
        .where((m) => !m.isSent && !_sentReadIds.contains(m.id))
        .map((m) => m.id)
        .toList();
    if (unreadIds.isEmpty || !peer.canSendDirectly) return;
    _sentReadIds.addAll(unreadIds);
    await _bridge.sendChatRead(
      peerId: peer.id,
      targetIp: peer.ip,
      targetPort: peer.port,
      messageIds: unreadIds,
    );
  }

  void _markMessagesRead(String peerId, Set<String> ids) {
    final list = List<ChatMessage>.from(chatMessagesByPeer[peerId] ?? const []);
    var changed = false;
    for (var i = 0; i < list.length; i++) {
      final m = list[i];
      if (m.isSent && ids.contains(m.id) && m.status != 'read') {
        list[i] = m.copyWith(status: 'read', error: null);
        changed = true;
      }
    }
    if (changed) {
      chatMessagesByPeer[peerId] = list;
      chatMessagesByPeer.refresh();
    }
  }

  void _setPeerTyping(String peerId, bool isTyping) {
    _typingResetTimers.remove(peerId)?.cancel();
    if (isTyping) {
      typingByPeer[peerId] = true;
      _typingResetTimers[peerId] = Timer(
        const Duration(seconds: 4),
        () {
          typingByPeer[peerId] = false;
          typingByPeer.refresh();
        },
      );
    } else {
      typingByPeer[peerId] = false;
    }
    typingByPeer.refresh();
  }

  void _openChatFromPayload(Map<dynamic, dynamic> payload) {
    final ip = (payload['peerIp'] as String?)?.trim() ?? '';
    final id = (payload['peerId'] as String?)?.trim() ?? ip;
    if (id.isEmpty && ip.isEmpty) return;
    final name = (payload['peerName'] as String?) ?? ip;
    final port = ((payload['peerPort'] as num?)?.toInt()) ?? 45454;
    final peer = livePeerFor(
      PeerDevice(
        id: id,
        name: name,
        ip: ip,
        port: port,
        transport: 'lan',
        status: 'connected',
      ),
    );
    currentTabIndex.value = 1;
    unawaited(Get.to<void>(() => ChatScreen(peer: peer)));
  }

  void _appendChatMessage(ChatMessage msg, {bool persist = true}) {
    final list =
        List<ChatMessage>.from(chatMessagesByPeer[msg.peerId] ?? const []);
    list.add(msg);
    chatMessagesByPeer[msg.peerId] = list;
    chatMessagesByPeer.refresh();
    if (persist) {
      unawaited(_bridge.saveChatMessage(msg));
    }
  }

  void _updateChatMessage(String peerId, ChatMessage updated) {
    final list = List<ChatMessage>.from(chatMessagesByPeer[peerId] ?? const []);
    final idx = list.indexWhere((m) => m.id == updated.id);
    if (idx < 0) return;
    list[idx] = updated;
    chatMessagesByPeer[peerId] = list;
    chatMessagesByPeer.refresh();
    unawaited(
      _bridge.updateChatStatus(
        updated.id,
        updated.status,
        error: updated.error,
      ),
    );
  }

  // ─── Local Voice & Video Calling ─────────────────────────────────────────

  Rxn<ActiveCallSnapshot> get activeCall => _callService.activeCall;
  RxBool get hasLocalVideoStream => _callService.hasLocalStream;
  RxBool get hasRemoteVideoStream => _callService.hasRemoteStream;
  RTCVideoRenderer get callLocalRenderer => _callService.localRenderer;
  RTCVideoRenderer get callRemoteRenderer => _callService.remoteRenderer;

  void markCallScreenClosed() {
    _callScreenOpen = false;
  }

  void _openCallScreenIfNeeded() {
    if (_callScreenOpen || Get.overlayContext == null) return;
    _callScreenOpen = true;
    unawaited(
      Get.to<void>(() => const CallScreen())?.whenComplete(() {
        _callScreenOpen = false;
      }),
    );
  }

  Future<void> startVoiceOrVideoCall(
    PeerDevice peer, {
    required bool isVideo,
  }) async {
    final live = livePeerFor(peer);
    if (!live.canSendDirectly) return;
    _upsertKnownPeer(live);
    final started = await _callService.startCall(live, isVideo: isVideo);
    if (started) _openCallScreenIfNeeded();
  }

  Future<void> acceptCall() => _callService.acceptCall();
  Future<void> declineCall() => _callService.declineCall();
  Future<void> endCall() => _callService.endCall();
  Future<void> toggleCallMute() => _callService.toggleMute();
  Future<void> toggleCallCamera() => _callService.toggleCamera();
  Future<void> switchCallCamera() => _callService.switchCamera();
  Future<void> toggleCallSpeaker() => _callService.toggleSpeaker();

  void _handleIncomingCallSignal({
    required String peerId,
    required String peerIp,
    required String peerName,
    required int peerPort,
    required int peerStunPort,
    required String transport,
    required Map<String, dynamic> signal,
  }) {
    final kind = (signal['kind'] as String?) ?? '';
    unawaited(
      _callService
          .handleRemoteSignal(
            peerId: peerId,
            peerIp: peerIp,
            peerName: peerName,
            peerPort: peerPort,
            transport: transport,
            peerStunPort: peerStunPort,
            signal: signal,
          )
          .then((_) {
        if (kind == 'invite' &&
            _callService.activeCall.value?.phase == CallPhase.incomingRinging) {
          _openCallScreenIfNeeded();
        }
      }),
    );
  }

  void _recordCallEvent(
    String peerId,
    String peerIp,
    String peerName,
    int peerPort,
    CallEventMeta event,
  ) {
    final msg = ChatMessage(
      id: 'call_${event.callId}_${event.direction}',
      peerId: peerId,
      peerIp: peerIp,
      peerName: peerName,
      peerPort: peerPort > 0 ? peerPort : 45454,
      text: event.summaryLabel,
      direction: event.direction == 'outgoing' ? 'sent' : 'received',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      status: event.outcome == 'failed' ? 'failed' : 'received',
      messageType: 'call',
      callMeta: event,
    );
    _appendChatMessage(msg);
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final timer in _typingResetTimers.values) {
      timer.cancel();
    }
    _typingResetTimers.clear();
    unawaited(_callService.dispose());
    _eventSub?.cancel();
    super.onClose();
  }
}
