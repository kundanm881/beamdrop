import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_webrtc/flutter_webrtc.dart' show RTCVideoRenderer, WebRTC;
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

import '../models/models.dart';
import '../screens/call_screen.dart';
import '../screens/chat_screen.dart';
import '../services/call_service.dart';
import '../services/internet_p2p_service.dart';
import '../services/native_bridge.dart';
import '../utils/formatters.dart';
import '../widgets/incoming_transfer_dialog.dart';

class AppController extends GetxController with WidgetsBindingObserver {
  AppController({NativeBridge? bridge}) : _bridge = bridge ?? NativeBridge.instance;

  final NativeBridge _bridge;
  StreamSubscription<NativeEvent>? _eventSub;

  final isReady = false.obs;
  final deviceInfo = Rxn<DeviceInfo>();
  final permissions = PermissionState.initial().obs;
  final wifiDirect = WifiDirectState.initial().obs;

  final lanDiscovering = false.obs;
  final p2pDiscovering = false.obs;
  final serverRunning = true.obs;
  final backgroundEnabled = true.obs;
  final backgroundServiceRunning = false.obs;
  final themeMode = ThemeMode.system.obs;

  final currentTabIndex = 1.obs; // Default to Chats tab

  final peers = <PeerDevice>[].obs;
  final internetPeers = <PeerDevice>[].obs;
  final internetCode = ''.obs;
  final internetPeeringStatus = ''.obs;
  final networkState = NetworkState.initial().obs;
  final pairedPeers = <String, PairedPeer>{}.obs;
  final peerStatusByKey = <String, String>{}.obs;
  final Map<String, List<ChatMessage>> _queuedLocalChatsByKey = {};
  Timer? _routeMonitorTimer;
  bool _evaluatingRoutes = false;
  bool _pendingRouteReeval = false;
  bool _lastHadInternet = true;
  String _lastNetworkSig = '';
  late final InternetP2PService _internetService;
  late final CallService _callService;
  final Map<String, ({String transport, String ip, int port})> _callRoutes = {};
  bool _callScreenOpen = false;
  final installedApps = <InstalledApp>[].obs;
  final loadingApps = false.obs;
  final includeSystemApps = false.obs;
  bool _appsLoadedOnce = false;

  // Per-package reactive icon slots so resolving an icon ONLY rebuilds that 42×42 tile.
  final Map<String, Rxn<Uint8List>> _iconObservables = {};
  final Set<String> _fetchingIcons = {};

  // Per-file reactive preview thumbnail slots for WhatsApp-style chat previews.
  final Map<String, Rxn<Uint8List>> _thumbObservables = {};
  final Set<String> _fetchingThumbs = {};

  final stagedItems = <ShareItem>[].obs;
  final activeTransfers = <String, TransferProgress>{}.obs;
  final Map<String, ({PeerDevice peer, List<ShareItem> items})>
      _sentItemsByBatch = {};
  final history = <TransferRecord>[].obs;
  final incomingQueue = <IncomingRequest>[].obs;

  final chatMessagesByPeer = <String, List<ChatMessage>>{}.obs;
  final chatUnreadByPeer = <String, int>{}.obs;
  final typingByPeer = <String, bool>{}.obs;
  final activeChatPeerIp = Rxn<String>();
  final chatPeersByIp = <String, PeerDevice>{}.obs;
  final groupsById = <String, GroupChat>{}.obs;
  final customChatLists = <CustomChatList>[].obs;
  final selectedChatFilter = 'all'.obs;
  final _hiddenPeerIps = <String>{}.obs;
  final Map<String, Timer> _typingResetTimers = {};
  final Set<String> _sentReadIds = {};
  int _chatCounter = 0;

  String? _shownIncomingBatchId;

  bool get hasActiveTransfers =>
      activeTransfers.values.any((t) => !t.isFinished);

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    _internetService = InternetP2PService(
      bridge: _bridge,
      isInternetAvailable: () => networkState.value.hasInternet,
      getLocalEndpoint: () {
        final info = deviceInfo.value;
        final netIp = networkState.value.localIp;
        final rawIp = (netIp.isNotEmpty && netIp != '0.0.0.0')
            ? netIp
            : (info?.primaryIp ?? '0.0.0.0');
        final isCgnat = rawIp.startsWith('100.') || rawIp.startsWith('192.0.0.');
        final ip = isCgnat ? '0.0.0.0' : rawIp;
        return (
          deviceId: info?.id,
          localIp: ip,
          localPort: info?.port ?? 45454,
          internetCode: currentPersistentInternetCode,
        );
      },
      probeLocalReachable: (ip, port) =>
          _bridge.probeTcpPeer(ip: ip, port: port, timeoutMs: 950),
      onPeerEndpointInfo: ({
        required code,
        required name,
        deviceId,
        localIp,
        localPort,
        internetCode,
        required isHost,
      }) {
        _upsertPairedPeer(
          preferredKey: InternetP2PService.peerIpForCode(code),
          name: name,
          deviceId: deviceId,
          localIp: localIp,
          localPort: localPort,
          internetCode: (internetCode != null && internetCode.length >= 7)
              ? internetCode
              : code,
          isHost: isHost,
        );
        // If both devices have local Wi-Fi IPs, check immediately if we can
        // switch directly to Local TCP.
        if (localIp != null && localIp.isNotEmpty && localIp != '0.0.0.0') {
          unawaited(_reevaluateAllRoutes());
        }
      },
      onLocalPeerDetected: ({
        required code,
        required name,
        deviceId,
        required localIp,
        required localPort,
        internetCode,
      }) {
        final key = _upsertPairedPeer(
          preferredKey: InternetP2PService.peerIpForCode(code),
          name: name,
          deviceId: deviceId,
          localIp: localIp,
          localPort: localPort,
          internetCode: internetCode ?? code,
          activeRoute: 'local',
          isHost: false,
        );
        peerStatusByKey[key] = 'connected';
        peerStatusByKey.refresh();
        _hiddenPeerIps.remove(key);
        _rememberChatPeer(key, name, localPort);
        unawaited(_bridge.sendPeerInfo(targetIp: localIp, targetPort: localPort));
        unawaited(_flushQueuedLocalChats(key));
        currentTabIndex.value = 1;
      },
      onPeerConnected: (peer) {
        final existingIdx = internetPeers.indexWhere((p) => p.ip == peer.ip);
        final wasConnected = existingIdx >= 0 &&
            internetPeers[existingIdx].status == 'connected';
        if (existingIdx >= 0) {
          internetPeers[existingIdx] = peer;
          internetPeers.refresh();
        } else {
          internetPeers.add(peer);
        }
        final code = peer.ip.startsWith('webrtc:') ? peer.ip.substring(7) : null;
        final key = _upsertPairedPeer(
          preferredKey: peer.ip,
          name: peer.name,
          internetCode: code,
          activeRoute: peer.status == 'connected' ? 'internet' : null,
        );
        peerStatusByKey[key] = peer.status;
        peerStatusByKey.refresh();
        _hiddenPeerIps.remove(key);
        _hiddenPeerIps.remove(peer.ip);
        _rememberChatPeer(key, peer.name, 0);
        if (peer.status == 'connected') {
          unawaited(_flushQueuedLocalChats(key));
          if (!wasConnected) {
            currentTabIndex.value = 1; // Show Chats tab when connected
          }
        }
        _syncBackgroundNotification();
      },
      onPeerDisconnected: (peerCode) {
        final key = InternetP2PService.peerIpForCode(peerCode);
        internetPeers.removeWhere((p) => p.ip == key);
        final paired = _findPairedPeer(ip: key, internetCode: peerCode);
        if (paired != null && paired.activeRoute == 'internet') {
          peerStatusByKey[paired.key] = networkState.value.hasInternet
              ? 'reconnecting'
              : 'waiting_network';
          peerStatusByKey.refresh();
        }
        _syncBackgroundNotification();
      },
      onChatMessage: _ingestIncomingChatMessage,
      onChatAck: (peerIp, messageId, status) {
        final key = canonicalPeerKeyFor(peerIp);
        final current = (chatMessagesByPeer[key] ?? const [])
            .firstWhereOrNull((m) => m.id == messageId);
        if (current != null &&
            current.status != 'read' &&
            !(current.status == 'received' && status == 'sent')) {
          _updateChatMessage(key, current.copyWith(status: status));
        }
      },
      onChatRead: (peerIp, messageIds) {
        final key = canonicalPeerKeyFor(peerIp);
        _markMessagesRead(key, messageIds.toSet());
      },
      onChatTyping: (peerIp, peerName, isTyping) {
        final key = canonicalPeerKeyFor(peerIp);
        _rememberChatPeer(key, peerName, 0);
        _setPeerTyping(key, isTyping);
      },
      onSendBatchStarted: (batchId, peer, item) {
        _sentItemsByBatch[batchId] = (peer: peer, items: [item]);
      },
      onTransferProgress: (progress) {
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
        final mappedKey = canonicalPeerKeyFor(progress.peerIp);
        final mapped = mappedKey == progress.peerIp
            ? progress
            : TransferProgress(
                batchId: progress.batchId,
                direction: progress.direction,
                peerName: progress.peerName,
                peerIp: mappedKey,
                status: progress.status,
                itemName: progress.itemName,
                itemIndex: progress.itemIndex,
                itemCount: progress.itemCount,
                bytesTransferred: progress.bytesTransferred,
                totalBytes: progress.totalBytes,
                progress: progress.progress,
                speedBps: progress.speedBps,
                etaSeconds: progress.etaSeconds,
                verified: progress.verified,
                error: progress.error,
              );
        activeTransfers[mapped.batchId] = mapped;
      },
      onCallSignal: (peerIp, peerName, signal) {
        final canonical = canonicalPeerKeyFor(peerIp);
        _handleIncomingCallSignal(
          canonical,
          peerName,
          0,
          signal,
          transport: 'internet',
          rawIp: peerIp,
        );
      },
    );
    _callService = CallService(
      sendSignal: _sendCallSignal,
      requestCallPermissions: (isVideo) =>
          _bridge.requestCallPermissions(video: isVideo),
      onCallEvent: _recordCallEvent,
      onShowIncomingNotification: (peerIp, peerName, peerPort, isVideo) {
        unawaited(
          _bridge.showCallNotification(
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

  void _syncRouteMonitorTimer() {
    if (pairedPeers.isEmpty) {
      _routeMonitorTimer?.cancel();
      _routeMonitorTimer = null;
      return;
    }
    _routeMonitorTimer ??= Timer.periodic(
      const Duration(seconds: 25),
      (_) {
        if (pairedPeers.isNotEmpty) {
          unawaited(_reevaluateAllRoutes());
        } else {
          _syncRouteMonitorTimer();
        }
      },
    );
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
        _bridge.getNetworkState(),
        _bridge.getPairedPeersJson(),
        _bridge.getStoredChats(),
        _bridge.getCustomChatListsJson(),
      ]);

      final info = results[0] as DeviceInfo;
      deviceInfo.value = info;
      _internetService.setSelfName(info.name);
      backgroundEnabled.value = info.backgroundEnabled;
      backgroundServiceRunning.value = info.backgroundServiceRunning;
      themeMode.value = _parseThemeMode(info.themeMode);
      includeSystemApps.value = info.includeSystemApps;
      internetCode.value = info.internetCode;
      permissions.value = results[1] as PermissionState;
      peers.assignAll(results[2] as List<PeerDevice>);
      history.assignAll(results[3] as List<TransferRecord>);
      wifiDirect.value = results[4] as WifiDirectState;
      final net = results[6] as NetworkState;
      networkState.value = net;
      _lastHadInternet = net.hasInternet;
      _lastNetworkSig = net.signature;
      _loadPairedPeers(results[7] as String);
      _hydrateStoredChats(results[8] as Map<dynamic, dynamic>?);
      _loadCustomChatLists(results[9] as String);

      final shared = results[5] as List<ShareItem>;
      if (shared.isNotEmpty) {
        addStagedItems(shared);
        currentTabIndex.value = 0;
      }

      if (!permissions.value.allCoreGranted) {
        permissions.value = await _bridge.requestPermissions();
      }
      // Radar discovery stays off by default until the user taps Scan.

      final pendingMessages = await _bridge.consumePendingChatMessages();
      for (final raw in pendingMessages) {
        _ingestIncomingChatMessage(raw);
      }
      final openChatPayload = await _bridge.consumePendingOpenChat();
      if (openChatPayload != null) {
        _openChatFromPayload(openChatPayload);
      }
      if (pairedPeers.isNotEmpty) {
        unawaited(_reevaluateAllRoutes());
      }
      // Patch libwebrtc's PeerConnectionFactory with disableNetworkMonitor=true
      // before any PeerConnection or MediaStream is created so SoftAP/hotspot
      // calls and internet sessions always share a single patched factory.
      try {
        await WebRTC.initialize();
        await _bridge.enableWebRtcHotspotMode();
      } catch (_) {
        // Ignore on unsupported/test platforms.
      }
      // Keep WebRTC peering ON by default so this device is immediately
      // reachable on its persistent 8-digit code without tapping Start.
      if (info.internetCode.isNotEmpty) {
        unawaited(ensureDefaultInternetPeering());
      }
      _syncBackgroundNotification();
    } catch (_) {
      // Ignore startup errors; subsequent refresh calls will retry.
    }
  }

  void _handleNativeEvent(NativeEvent event) {
    switch (event.type) {
      case 'peers':
        final rawPeers = (event.data['peers'] as List<dynamic>?) ?? const [];
        peers.assignAll(
          rawPeers
              .whereType<Map<dynamic, dynamic>>()
              .map(PeerDevice.fromMap),
        );
        if (pairedPeers.isNotEmpty) {
          unawaited(_reevaluateAllRoutes());
        }
        break;

      case 'networkState':
        final nextNet = NetworkState.fromMap(event.data);
        final prevInternet = _lastHadInternet;
        final prevSig = _lastNetworkSig;
        networkState.value = nextNet;
        _lastHadInternet = nextNet.hasInternet;
        _lastNetworkSig = nextNet.signature;
        if (!prevInternet && nextNet.hasInternet) {
          _internetService.onNetworkRestored();
          if ((deviceInfo.value?.internetCode ?? '').isNotEmpty) {
            unawaited(ensureDefaultInternetPeering());
          }
        }
        if (prevSig != nextNet.signature) {
          unawaited(_reevaluateAllRoutes());
        }
        break;

      case 'peerInfo':
        final remoteDeviceId = (event.data['deviceId'] as String?)?.trim();
        final remoteName = (event.data['name'] as String?)?.trim() ?? 'Device';
        final remoteLocalIp = (event.data['localIp'] as String?)?.trim();
        final remoteLocalPort =
            ((event.data['localPort'] as num?)?.toInt()) ?? 45454;
        final remoteInternetCode =
            (event.data['internetCode'] as String?)?.trim();
        if (remoteLocalIp != null &&
            remoteLocalIp.isNotEmpty &&
            remoteLocalIp != '0.0.0.0') {
          final key = _upsertPairedPeer(
            preferredKey: (remoteInternetCode != null &&
                    remoteInternetCode.length >= 7)
                ? InternetP2PService.peerIpForCode(remoteInternetCode)
                : remoteLocalIp,
            name: remoteName,
            deviceId: remoteDeviceId,
            localIp: remoteLocalIp,
            localPort: remoteLocalPort,
            internetCode: remoteInternetCode,
            activeRoute: 'local',
          );
          peerStatusByKey[key] = 'connected';
          peerStatusByKey.refresh();
          _hiddenPeerIps.remove(key);
          _rememberChatPeer(key, remoteName, remoteLocalPort);
          if (remoteInternetCode != null && remoteInternetCode.length >= 7) {
            unawaited(
              _internetService.pausePeerSession(
                InternetP2PService.peerIpForCode(remoteInternetCode),
              ),
            );
          }
          unawaited(_flushQueuedLocalChats(key));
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
          break;
        }
        if (progress.status == 'completed') {
          _sentItemsByBatch.remove(progress.batchId);
        }
        final mappedKey = canonicalPeerKeyFor(progress.peerIp);
        final mapped = mappedKey == progress.peerIp
            ? progress
            : TransferProgress(
                batchId: progress.batchId,
                direction: progress.direction,
                peerName: progress.peerName,
                peerIp: mappedKey,
                status: progress.status,
                itemName: progress.itemName,
                itemIndex: progress.itemIndex,
                itemCount: progress.itemCount,
                bytesTransferred: progress.bytesTransferred,
                totalBytes: progress.totalBytes,
                progress: progress.progress,
                speedBps: progress.speedBps,
                etaSeconds: progress.etaSeconds,
                verified: progress.verified,
                error: progress.error,
              );
        activeTransfers[mapped.batchId] = mapped;
        break;

      case 'historyUpdated':
        final raw = (event.data['history'] as List<dynamic>?) ?? const [];
        history.assignAll(
          raw
              .whereType<Map<dynamic, dynamic>>()
              .map(TransferRecord.fromMap),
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

      case 'chatRead':
        final peerIp = (event.data['peerIp'] as String?)?.trim() ?? '';
        final rawIds = (event.data['messageIds'] as List<dynamic>?) ?? const [];
        final ids = rawIds.whereType<String>().toSet();
        if (peerIp.isNotEmpty && ids.isNotEmpty) {
          _markMessagesRead(canonicalPeerKeyFor(peerIp), ids);
        }
        break;

      case 'chatTyping':
        final peerIp = (event.data['peerIp'] as String?)?.trim() ?? '';
        final peerName = (event.data['peerName'] as String?) ?? peerIp;
        final peerPort = ((event.data['peerPort'] as num?)?.toInt()) ?? 45454;
        final isTyping = (event.data['isTyping'] as bool?) ?? false;
        if (peerIp.isNotEmpty) {
          final key = canonicalPeerKeyFor(peerIp);
          _rememberChatPeer(key, peerName, peerPort);
          _setPeerTyping(key, isTyping);
        }
        break;

      case 'callSignal':
        final peerIp = (event.data['peerIp'] as String?)?.trim() ?? '';
        final peerName = (event.data['peerName'] as String?) ?? peerIp;
        final peerPort = ((event.data['peerPort'] as num?)?.toInt()) ?? 45454;
        final peerStunPort =
            ((event.data['peerStunPort'] as num?)?.toInt()) ?? 0;
        final rawJson = event.data['signalJson'] as String?;
        if (peerIp.isNotEmpty && rawJson != null && rawJson.isNotEmpty) {
          try {
            final sig = Map<String, dynamic>.from(jsonDecode(rawJson) as Map);
            _handleIncomingCallSignal(
              canonicalPeerKeyFor(peerIp),
              peerName,
              peerPort,
              sig,
              transport: 'local',
              rawIp: peerIp,
              peerStunPort: peerStunPort,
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
    if (currentTabIndex.value == index) return;
    currentTabIndex.value = index;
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
    if (themeMode.value == mode) return;
    themeMode.value = mode;
    unawaited(_bridge.setThemeMode(_themeModeToString(mode)));
  }

  Future<void> refreshDeviceInfo() async {
    try {
      final info = await _bridge.getDeviceInfo();
      deviceInfo.value = info;
      _internetService.setSelfName(info.name);
      permissions.value = await _bridge.getPermissions();
    } catch (_) {
      // Ignore transient lookup errors
    }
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
      final info = await _bridge.updateProfile(
        name: trimmedName,
        bio: bio.trim(),
        avatar: avatar,
        color: color,
      );
      deviceInfo.value = info;
      _internetService.setSelfName(info.name);
    } catch (_) {
      // Ignore profile update failure.
    }
  }

  Future<void> setBackgroundService(bool enabled) async {
    try {
      final res = await _bridge.setBackgroundService(enabled);
      backgroundEnabled.value = res.enabled;
      backgroundServiceRunning.value = res.running;
    } catch (_) {
      // Ignore background toggle failure.
    }
  }

  Future<void> requestPermissions() async {
    try {
      permissions.value = await _bridge.requestPermissions();
    } catch (_) {
      // Ignore permission request failure.
    }
  }

  Future<void> openInstallSettings() => _bridge.openInstallPermissionSettings();
  Future<void> openAppSettings() => _bridge.openAppSettings();

  Future<void> startDiscovery({String mode = 'all'}) async {
    try {
      await _bridge.startDiscovery(mode: mode);
      peers.assignAll(await _bridge.getPeers());
      deviceInfo.value = await _bridge.getDeviceInfo();
    } catch (_) {
      // Ignore discovery errors.
    }
  }

  Future<void> stopDiscovery() async {
    try {
      await _bridge.stopDiscovery();
      lanDiscovering.value = false;
      p2pDiscovering.value = false;
    } catch (_) {
      // Ignore
    }
  }

  Future<void> connectWifiDirect(PeerDevice peer) async {
    final addr = peer.deviceAddress;
    if (addr == null || addr.isEmpty) return;
    await _bridge.connectWifiDirect(addr);
  }

  final creatingWifiDirectGroup = false.obs;

  Future<void> createWifiDirectGroup() async {
    if (creatingWifiDirectGroup.value) return;
    creatingWifiDirectGroup.value = true;
    try {
      final res = await _bridge.createWifiDirectGroup();
      if (res.ok) {
        await refreshDeviceInfo();
      }
    } catch (_) {
      // Ignore Wi-Fi Direct errors.
    } finally {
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
  }) async {
    try {
      final peer = await _bridge.addManualPeer(name: name, ip: ip, port: port);
      peers.assignAll(await _bridge.getPeers());
      _upsertPairedPeer(
        preferredKey: peer.ip,
        name: peer.name,
        localIp: peer.ip,
        localPort: peer.port,
        activeRoute: 'local',
      );
      unawaited(
        _bridge.sendPeerInfo(targetIp: peer.ip, targetPort: peer.port).then((res) {
          final info = res.peer;
          if (res.ok && info != null) {
            _upsertPairedPeer(
              preferredKey: peer.ip,
              name: (info['name'] as String?)?.trim().isNotEmpty == true
                  ? (info['name'] as String).trim()
                  : peer.name,
              deviceId: info['deviceId'] as String?,
              localIp: (info['localIp'] as String?) ?? peer.ip,
              localPort: (info['localPort'] as num?)?.toInt() ?? peer.port,
              internetCode: info['internetCode'] as String?,
              activeRoute: 'local',
            );
          }
        }),
      );
      return peer;
    } catch (_) {
      return null;
    }
  }

  Future<void> removeManualPeer(String id) async {
    await _bridge.removeManualPeer(id);
    peers.assignAll(await _bridge.getPeers());
  }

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
      final apps = await _bridge.getInstalledApps(
        includeSystem: includeSystemApps.value,
        forceRefresh: forceRefresh,
      );
      installedApps.assignAll(apps);
      _appsLoadedOnce = true;
    } catch (_) {
      // Ignore app listing errors.
    } finally {
      loadingApps.value = false;
    }
  }

  /// Returns a per-package [Rxn<Uint8List>] so loading an icon ONLY rebuilds
  /// that single 42×42 tile via `Obx` with zero list or screen rebuilds.
  Rxn<Uint8List> iconObservableFor(String packageName) {
    final rx = _iconObservables.putIfAbsent(packageName, () => Rxn<Uint8List>());
    if (rx.value == null && _fetchingIcons.add(packageName)) {
      _bridge.getAppIconBytes(packageName).then((bytes) {
        if (bytes != null && bytes.isNotEmpty) {
          rx.value = bytes;
        }
      }).catchError((_) {
        // Leave default placeholder icon
      });
    }
    return rx;
  }

  Rxn<Uint8List> thumbnailObservableFor(TransferRecord record) {
    final path = record.savedPath ?? '';
    final key = path;
    final rx = _thumbObservables.putIfAbsent(key, () => Rxn<Uint8List>());
    if (path.isNotEmpty && rx.value == null && _fetchingThumbs.add(key)) {
      _bridge
          .getMediaThumbnail(
            path: path,
            mimeType: record.mimeType,
            name: record.itemName,
          )
          .then((bytes) {
        if (bytes != null && bytes.isNotEmpty) {
          rx.value = bytes;
        }
      }).catchError((_) {
        // Leave clean fallback card
      });
    }
    return rx;
  }

  Future<Uint8List?> loadFullImageBytes(TransferRecord record) async {
    final path = record.savedPath;
    if (path == null || path.isEmpty) return null;
    return _bridge.getMediaThumbnail(
      path: path,
      mimeType: record.mimeType,
      name: record.itemName,
      maxSize: 1440,
    );
  }

  void addStagedItems(List<ShareItem> items) {
    for (final item in items) {
      if (!stagedItems
          .any((e) => e.uriOrPath == item.uriOrPath && e.name == item.name)) {
        stagedItems.add(item);
      }
    }
  }

  Future<void> sendQueueToPeer(PeerDevice peer) async {
    if (stagedItems.isEmpty) {
      return;
    }
    if (!peer.canSendDirectly) {
      return;
    }
    try {
      final itemsToSend = List<ShareItem>.from(stagedItems);
      await _bridge.sendItems(
        targetIp: peer.ip,
        targetPort: peer.port,
        targetName: peer.name,
        items: itemsToSend,
      );
      stagedItems.clear();
    } catch (_) {
      // Errors surface via transfer progress status.
    }
  }

  Future<void> ensureDefaultInternetPeering() async {
    final code = currentPersistentInternetCode;
    final rtcIp = InternetP2PService.peerIpForCode(code);
    if (!networkState.value.hasInternet) {
      internetPeeringStatus.value = 'Waiting for internet connection...';
      return;
    }
    if (_internetService.isPeerSessionActiveOrConnecting(rtcIp)) {
      return;
    }
    // If this code is already managed as a paired host route, let
    // _reevaluateAllRoutes handle it instead of publishing a duplicate offer.
    if (pairedPeers.values.any((p) => p.internetCode == code && p.isHost)) {
      return;
    }
    try {
      await startInternetNumericInvite(
        onStatus: (s) => internetPeeringStatus.value = s,
        onConnected: (_) => internetPeeringStatus.value = 'Connected',
        onError: (err) => internetPeeringStatus.value = err,
      );
    } catch (e) {
      internetPeeringStatus.value =
          e.toString().replaceFirst('Exception: ', '');
    }
  }

  Future<String> regenerateInternetCode() async {
    final fresh = await _bridge.regenerateInternetCode();
    final next = (fresh != null && fresh.isNotEmpty)
        ? fresh
        : InternetP2PService.generateNumericCode();
    internetCode.value = next;
    if ((deviceInfo.value?.internetCode ?? '').isNotEmpty) {
      unawaited(ensureDefaultInternetPeering());
    }
    return next;
  }

  String get currentPersistentInternetCode {
    final existing = internetCode.value.replaceAll(RegExp(r'\D'), '');
    if (existing.length >= 7 && existing.length <= 10) return existing;
    final generated = InternetP2PService.generateNumericCode();
    internetCode.value = generated;
    return generated;
  }

  Future<String> startInternetNumericInvite({
    required void Function(String status) onStatus,
    required void Function(String peerName) onConnected,
    required void Function(String error) onError,
  }) async {
    final info = deviceInfo.value;
    return _internetService.startNumericInvite(
      fixedCode: currentPersistentInternetCode,
      selfName: info?.name ?? 'BeamDrop',
      onStatus: onStatus,
      onConnected: onConnected,
      onError: onError,
    );
  }

  Future<void> joinInternetNumericCode({
    required String rawCode,
    required void Function(String status) onStatus,
  }) async {
    final info = deviceInfo.value;
    await _internetService.joinByNumericCode(
      rawCode: rawCode,
      selfCode: internetCode.value.isNotEmpty
          ? internetCode.value
          : (info?.internetCode ?? '12345678'),
      selfName: info?.name ?? 'BeamDrop',
      onStatus: onStatus,
    );
  }

  Future<void> cancelInternetNumericInvite() =>
      _internetService.cancelPendingInvite();

  void _hydrateStoredChats(Map<dynamic, dynamic>? snapshot) {
    if (snapshot == null) return;
    final rawGroups = (snapshot['groups'] as List<dynamic>?) ?? const [];
    for (final raw in rawGroups) {
      if (raw is! Map) continue;
      final group = GroupChat.fromMap(raw);
      if (group.id.isNotEmpty) {
        groupsById[group.id] = group;
      }
    }
    if (rawGroups.isNotEmpty) groupsById.refresh();

    final rawMessages = (snapshot['messages'] as List<dynamic>?) ?? const [];
    for (final raw in rawMessages) {
      if (raw is! Map) continue;
      final msg = ChatMessage.fromMap(raw);
      if (msg.id.isEmpty || msg.text.isEmpty) continue;
      final rawThreadKey = (raw['threadKey'] as String?)?.trim() ?? '';
      final threadKey = rawThreadKey.isNotEmpty
          ? (rawThreadKey.startsWith('group:')
              ? rawThreadKey
              : canonicalPeerKeyFor(rawThreadKey))
          : (msg.isGroup
              ? 'group:${msg.groupId}'
              : canonicalPeerKeyFor(msg.peerIp));
      if (threadKey.isEmpty) continue;
      final list = chatMessagesByPeer.putIfAbsent(threadKey, () => []);
      if (list.any((m) => m.id == msg.id)) continue;
      // Restore messages that were left in 'sending' when the app closed as
      // 'failed' so the user can retry them cleanly (unless queued live).
      final normalized =
          (msg.isSent && msg.status == 'sending') ? msg.copyWith(status: 'failed') : msg;
      list.add(normalized);
      if (!threadKey.startsWith('group:') && !msg.isSent) {
        _rememberChatPeer(threadKey, msg.peerName, msg.peerPort);
      }
    }
    if (rawMessages.isNotEmpty) chatMessagesByPeer.refresh();

    final rawUnread = snapshot['unread'];
    if (rawUnread is Map) {
      for (final entry in rawUnread.entries) {
        final key = (entry.key as String?)?.trim() ?? '';
        final count = (entry.value as num?)?.toInt() ?? 0;
        if (key.isNotEmpty && count > 0) {
          chatUnreadByPeer[key.startsWith('group:')
              ? key
              : canonicalPeerKeyFor(key)] = count;
        }
      }
      if (rawUnread.isNotEmpty) chatUnreadByPeer.refresh();
    }
  }

  void _loadPairedPeers(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is List) {
        final map = <String, PairedPeer>{};
        for (final item in decoded) {
          if (item is Map) {
            final p = PairedPeer.fromMap(item);
            if (p.key.isNotEmpty) {
              map[p.key] = p;
              peerStatusByKey[p.key] = 'reconnecting';
            }
          }
        }
        pairedPeers.assignAll(map);
        _syncRouteMonitorTimer();
      }
    } catch (_) {
      // Ignore corrupt saved state
    }
  }

  void _persistPairedPeers() {
    _syncRouteMonitorTimer();
    final json = jsonEncode(pairedPeers.values.map((p) => p.toMap()).toList());
    unawaited(_bridge.savePairedPeersJson(json));
  }

  PairedPeer? _findPairedPeer({
    String? ip,
    String? deviceId,
    String? internetCode,
  }) {
    final cleanIp = ip?.trim() ?? '';
    final cleanId = deviceId?.trim() ?? '';
    final cleanCode = (internetCode ?? '').replaceAll(RegExp(r'\D'), '');
    if (cleanIp.isNotEmpty && pairedPeers.containsKey(cleanIp)) {
      return pairedPeers[cleanIp];
    }
    for (final p in pairedPeers.values) {
      if (cleanId.isNotEmpty && p.deviceId == cleanId) return p;
      if (cleanCode.length >= 7 && p.internetCode == cleanCode) return p;
      if (cleanIp.isNotEmpty) {
        if (p.localIp == cleanIp) return p;
        if (p.hasInternetEndpoint &&
            InternetP2PService.peerIpForCode(p.internetCode!) == cleanIp) {
          return p;
        }
      }
    }
    return null;
  }

  String canonicalPeerKeyFor(
    String incomingIp, {
    String? deviceId,
    String? internetCode,
  }) {
    final cleanIp = incomingIp.trim();
    if (cleanIp.startsWith('group:')) return cleanIp;
    final code = internetCode ??
        (cleanIp.startsWith('webrtc:') ? cleanIp.substring(7) : null);
    final match = _findPairedPeer(
      ip: cleanIp,
      deviceId: deviceId,
      internetCode: code,
    );
    return match?.key ?? cleanIp;
  }

  bool _isPlaceholderPeerName(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return true;
    final lower = trimmed.toLowerCase();
    if (lower == 'beamdrop' ||
        lower == 'internet peer' ||
        lower == 'device' ||
        lower == 'android device' ||
        lower == 'unknown device') {
      return true;
    }
    if (lower.startsWith('webrtc:')) return true;
    final digitsOnly = trimmed.replaceAll(RegExp(r'[\s-]'), '');
    if (RegExp(r'^\d{7,10}$').hasMatch(digitsOnly)) return true;
    return isValidIpv4(trimmed);
  }

  String _pickBetterPeerName(String existingName, String incomingName) {
    final incoming = incomingName.trim();
    final existing = existingName.trim();
    if (existing.isEmpty) return incoming;
    if (incoming.isEmpty) return existing;
    if (!_isPlaceholderPeerName(existing) && _isPlaceholderPeerName(incoming)) {
      return existing;
    }
    return incoming;
  }

  String _upsertPairedPeer({
    required String preferredKey,
    required String name,
    String? deviceId,
    String? localIp,
    int? localPort,
    String? internetCode,
    String? activeRoute,
    bool? isHost,
  }) {
    final existing = _findPairedPeer(
      ip: preferredKey,
      deviceId: deviceId,
      internetCode: internetCode,
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    final cleanCode = (internetCode ?? '').replaceAll(RegExp(r'\D'), '');
    if (existing != null) {
      final updated = existing.copyWith(
        name: _pickBetterPeerName(existing.name, name),
        deviceId: deviceId,
        localIp: localIp,
        localPort: localPort,
        internetCode: cleanCode.length >= 7 ? cleanCode : null,
        activeRoute: activeRoute,
        isHost: isHost,
        lastSeenMs: now,
      );
      pairedPeers[existing.key] = updated;
      pairedPeers.refresh();
      _persistPairedPeers();
      return existing.key;
    }

    final key = preferredKey.trim();
    if (key.isEmpty || key == '0.0.0.0') return key;
    final created = PairedPeer(
      key: key,
      name: name.trim().isNotEmpty ? name.trim() : key,
      deviceId: (deviceId != null && deviceId.isNotEmpty) ? deviceId : null,
      localIp: (localIp != null && localIp.isNotEmpty && localIp != '0.0.0.0')
          ? localIp
          : (!key.startsWith('webrtc:') ? key : null),
      localPort: (localPort != null && localPort > 0) ? localPort : 45454,
      internetCode: cleanCode.length >= 7
          ? cleanCode
          : (key.startsWith('webrtc:') ? key.substring(7) : null),
      activeRoute: activeRoute ?? (key.startsWith('webrtc:') ? 'internet' : 'local'),
      isHost: isHost ?? false,
      lastSeenMs: now,
    );
    pairedPeers[key] = created;
    pairedPeers.refresh();
    _persistPairedPeers();
    return key;
  }

  /// Evaluates every paired peer and automatically chooses Local TCP when
  /// reachable on the same network, or WebRTC Internet when away, or waits
  /// cleanly when offline.
  Future<void> _reevaluateAllRoutes() async {
    if (_evaluatingRoutes) {
      _pendingRouteReeval = true;
      return;
    }
    _evaluatingRoutes = true;
    try {
      final net = networkState.value;
      for (final entry in pairedPeers.values.toList()) {
        if (_hiddenPeerIps.contains(entry.key)) continue;

        // Refresh local IP if NSD discovered this peer under a new IP.
        String? candidateLocalIp = entry.localIp;
        int candidateLocalPort = entry.localPort;
        for (final p in peers) {
          if (!p.canSendDirectly) continue;
          final sameIp = candidateLocalIp != null && p.ip == candidateLocalIp;
          final sameName =
              entry.name.isNotEmpty && p.name.toLowerCase() == entry.name.toLowerCase();
          if (sameIp || sameName) {
            candidateLocalIp = p.ip;
            candidateLocalPort = p.port;
            break;
          }
        }

        // 1. Prefer Local TCP whenever on the same Wi-Fi/hotspot and reachable.
        var localOk = false;
        final isCgnatLocal = candidateLocalIp != null &&
            (candidateLocalIp.startsWith('100.') ||
                candidateLocalIp.startsWith('192.0.0.'));
        if ((net.hasWifi || net.localIp != '0.0.0.0') &&
            candidateLocalIp != null &&
            !isCgnatLocal &&
            candidateLocalIp.isNotEmpty &&
            candidateLocalIp != '0.0.0.0') {
          localOk = await _bridge.probeTcpPeer(
            ip: candidateLocalIp,
            port: candidateLocalPort,
            timeoutMs: 900,
          );
        }

        if (localOk && candidateLocalIp != null) {
          final updated = entry.copyWith(
            localIp: candidateLocalIp,
            localPort: candidateLocalPort,
            activeRoute: 'local',
            lastSeenMs: DateTime.now().millisecondsSinceEpoch,
          );
          pairedPeers[entry.key] = updated;
          pairedPeers.refresh();
          peerStatusByKey[entry.key] = 'connected';
          peerStatusByKey.refresh();
          _persistPairedPeers();
          if (updated.hasInternetEndpoint) {
            await _internetService.pausePeerSession(
              InternetP2PService.peerIpForCode(updated.internetCode!),
            );
          }
          unawaited(
            _bridge.sendPeerInfo(
              targetIp: candidateLocalIp,
              targetPort: candidateLocalPort,
            ),
          );
          unawaited(_flushQueuedLocalChats(entry.key));
          continue;
        }

        // 2. Otherwise fall back to Internet WebRTC if we have a paired code.
        if (entry.hasInternetEndpoint) {
          final rtcIp = InternetP2PService.peerIpForCode(entry.internetCode!);
          if (!net.hasInternet) {
            peerStatusByKey[entry.key] = 'waiting_network';
            peerStatusByKey.refresh();
            if (entry.activeRoute != 'internet') {
              pairedPeers[entry.key] = entry.copyWith(activeRoute: 'internet');
              pairedPeers.refresh();
              _persistPairedPeers();
            }
            continue;
          }

          final switchedFromLocal = entry.activeRoute != 'internet';
          if (switchedFromLocal) {
            pairedPeers[entry.key] = entry.copyWith(activeRoute: 'internet');
            pairedPeers.refresh();
            _persistPairedPeers();
          }

          if (_internetService.isPeerSessionOpen(rtcIp)) {
            peerStatusByKey[entry.key] = 'connected';
            peerStatusByKey.refresh();
            unawaited(_flushQueuedLocalChats(entry.key));
          } else {
            peerStatusByKey[entry.key] =
                _internetService.isPeerSessionActiveOrConnecting(rtcIp)
                    ? 'connecting'
                    : 'reconnecting';
            peerStatusByKey.refresh();
            _internetService.ensurePeerReconnect(
              code: entry.internetCode!,
              name: entry.name,
              isHost: entry.isHost,
            );
          }
          continue;
        }

        // 3. No local reachability and no internet code yet.
        peerStatusByKey[entry.key] =
            net.isOffline ? 'waiting_network' : 'offline';
        peerStatusByKey.refresh();
      }
    } finally {
      _evaluatingRoutes = false;
      _syncBackgroundNotification();
      if (_pendingRouteReeval) {
        _pendingRouteReeval = false;
        unawaited(_reevaluateAllRoutes());
      }
    }
  }

  void _syncBackgroundNotification() {
    if (!backgroundEnabled.value) return;
    final port = deviceInfo.value?.port ?? 45454;
    final net = networkState.value;

    var localConnected = 0;
    var internetConnected = 0;
    var reconnecting = 0;
    for (final entry in pairedPeers.values) {
      if (_hiddenPeerIps.contains(entry.key)) continue;
      final st = peerStatusByKey[entry.key];
      if (st == 'connected') {
        if (entry.activeRoute == 'local') {
          localConnected++;
        } else {
          internetConnected++;
        }
      } else if (st == 'connecting' ||
          st == 'reconnecting' ||
          st == 'waiting_network') {
        reconnecting++;
      }
    }

    final totalConnected = localConnected + internetConnected;
    final String text;
    if (totalConnected > 0) {
      final routes = <String>[
        if (localConnected > 0) 'Local',
        if (internetConnected > 0) 'Internet',
      ].join(' + ');
      text = 'Connected: $totalConnected peer(s) ($routes)';
    } else if (net.isOffline) {
      text = 'Waiting for network · Local :$port';
    } else if (reconnecting > 0) {
      text = 'Reconnecting in background · Local :$port';
    } else if (net.hasInternet && internetPeeringStatus.value.isNotEmpty) {
      text = 'Ready · Local :$port · Internet on';
    } else {
      text = 'Listening · Local :$port';
    }

    final keepAlive = totalConnected > 0 ||
        reconnecting > 0 ||
        internetPeeringStatus.value.isNotEmpty;
    unawaited(_bridge.updateBackgroundStatus(text, keepAlive: keepAlive));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(() async {
        final net = await _bridge.getNetworkState();
        networkState.value = net;
        _lastHadInternet = net.hasInternet;
        _lastNetworkSig = net.signature;
        if (net.hasInternet) {
          _internetService.onNetworkRestored();
          if ((deviceInfo.value?.internetCode ?? '').isNotEmpty) {
            unawaited(ensureDefaultInternetPeering());
          }
        }
        if (pairedPeers.isNotEmpty) {
          unawaited(_reevaluateAllRoutes());
        }
        _syncBackgroundNotification();
      }());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      // Never tear down Local TCP or WebRTC when backgrounded; refresh the
      // foreground notification and keep the Wi-Fi lock active while paired.
      _syncBackgroundNotification();
    }
  }

  /// Returns the live, route-aware [PeerDevice] for a chat thread key or IP.
  PeerDevice livePeerFor(PeerDevice fallback) {
    final canonical = canonicalPeerKeyFor(fallback.ip);
    final paired = pairedPeers[canonical] ?? _findPairedPeer(ip: fallback.ip);
    if (paired != null) {
      final liveStatus = peerStatusByKey[paired.key] ?? fallback.status;
      if (paired.activeRoute == 'local' && paired.hasLocalEndpoint) {
        return PeerDevice(
          id: paired.key,
          name: paired.name,
          ip: paired.localIp!,
          port: paired.localPort,
          transport: 'lan',
          status: liveStatus,
          lastSeenMs: paired.lastSeenMs,
        );
      }
      if (paired.hasInternetEndpoint) {
        return PeerDevice(
          id: paired.key,
          name: paired.name,
          ip: InternetP2PService.peerIpForCode(paired.internetCode!),
          port: 0,
          transport: 'internet',
          status: liveStatus,
          lastSeenMs: paired.lastSeenMs,
        );
      }
    }
    final rtc = internetPeers.firstWhereOrNull((p) => p.ip == fallback.ip);
    if (rtc != null) return rtc;
    final live = peers.firstWhereOrNull((p) => p.ip == fallback.ip);
    if (live != null) return live;
    return fallback;
  }

  String peerDisplayStatus(PeerDevice peer) {
    final active = livePeerFor(peer);
    final typeLabel = connectionTypeLabel(active.transport);
    switch (active.status) {
      case 'connected':
        return '$typeLabel · Connected';
      case 'connecting':
        return '$typeLabel · Connecting...';
      case 'reconnecting':
        return networkState.value.hasInternet || active.transport != 'internet'
            ? '$typeLabel · Reconnecting...'
            : 'Waiting for internet...';
      case 'waiting_network':
        return networkState.value.isOffline
            ? 'No network · Waiting...'
            : 'Waiting for internet...';
      case 'offline':
        return '$typeLabel · Offline';
      default:
        return typeLabel;
    }
  }

  Future<void> _flushQueuedLocalChats(String canonicalKey) async {
    final pending = _queuedLocalChatsByKey.remove(canonicalKey);
    if (pending == null || pending.isEmpty) return;
    final peer = livePeerFor(
      PeerDevice(
        id: canonicalKey,
        name: pairedPeers[canonicalKey]?.name ?? canonicalKey,
        ip: canonicalKey,
        port: pairedPeers[canonicalKey]?.localPort ?? 45454,
        transport: canonicalKey.startsWith('webrtc:') ? 'internet' : 'lan',
      ),
    );
    for (final msg in pending) {
      await _deliverChatMessage(peer, msg, threadKey: canonicalKey, requeueOnFail: true);
    }
  }

  Future<void> sendFilesDirectlyToPeer(
    PeerDevice peer,
    List<ShareItem> items,
  ) async {
    if (items.isEmpty) return;
    final active = livePeerFor(peer);
    if (active.transport == 'internet' || active.ip.startsWith('webrtc:')) {
      await _internetService.sendItems(active, items);
      return;
    }
    if (!active.canSendDirectly) return;
    try {
      final batchId = await _bridge.sendItems(
        targetIp: active.ip,
        targetPort: active.port,
        targetName: active.name,
        items: items,
      );
      if (batchId.isNotEmpty) {
        _sentItemsByBatch[batchId] = (peer: active, items: List.from(items));
      }
    } catch (_) {
      // Errors surface via transfer progress status.
    }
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
    } catch (_) {
      // Ignore picker errors.
    }
  }

  bool get appsLoadedOnce => _appsLoadedOnce;

  Future<void> respondToIncoming(String batchId, bool accepted) async {
    incomingQueue.removeWhere((r) => r.batchId == batchId);
    await _bridge.respondToIncoming(batchId, accepted);
  }

  Future<void> pauseTransfer(String batchId) async {
    final existing = activeTransfers[batchId];
    if (existing != null && !existing.isFinished) {
      activeTransfers[batchId] = TransferProgress(
        batchId: existing.batchId,
        direction: existing.direction,
        peerName: existing.peerName,
        peerIp: existing.peerIp,
        status: 'paused',
        itemName: existing.itemName,
        itemIndex: existing.itemIndex,
        itemCount: existing.itemCount,
        bytesTransferred: existing.bytesTransferred,
        totalBytes: existing.totalBytes,
        progress: existing.progress,
        speedBps: 0,
        etaSeconds: 0,
        verified: false,
      );
    }
    if (batchId.startsWith('rtc_')) {
      await _internetService.pauseTransfer(batchId);
      return;
    }
    await _bridge.pauseTransfer(batchId);
  }

  Future<void> resumeTransfer(String batchId) async {
    final existing = activeTransfers[batchId];
    if (existing != null && existing.status == 'paused') {
      activeTransfers[batchId] = TransferProgress(
        batchId: existing.batchId,
        direction: existing.direction,
        peerName: existing.peerName,
        peerIp: existing.peerIp,
        status: 'transferring',
        itemName: existing.itemName,
        itemIndex: existing.itemIndex,
        itemCount: existing.itemCount,
        bytesTransferred: existing.bytesTransferred,
        totalBytes: existing.totalBytes,
        progress: existing.progress,
        speedBps: 0,
        etaSeconds: 0,
        verified: false,
      );
    }
    if (batchId.startsWith('rtc_')) {
      await _internetService.resumeTransfer(batchId);
      return;
    }
    await _bridge.resumeTransfer(batchId);
  }

  Future<void> cancelTransfer(String batchId) async {
    final existing = activeTransfers[batchId];
    if (existing != null) {
      activeTransfers[batchId] = TransferProgress(
        batchId: existing.batchId,
        direction: existing.direction,
        peerName: existing.peerName,
        peerIp: existing.peerIp,
        status: 'cancelled',
        itemName: existing.itemName,
        itemIndex: existing.itemIndex,
        itemCount: existing.itemCount,
        bytesTransferred: existing.bytesTransferred,
        totalBytes: existing.totalBytes,
        progress: existing.progress,
        speedBps: 0,
        etaSeconds: 0,
        verified: false,
      );
    }
    if (batchId.startsWith('rtc_')) {
      await _internetService.cancelTransfer(batchId);
      return;
    }
    await _bridge.cancelTransfer(batchId);
  }

  bool canRetryTransfer(String batchId) =>
      _sentItemsByBatch.containsKey(batchId);

  Future<void> retryTransfer(String batchId) async {
    final entry = _sentItemsByBatch.remove(batchId);
    if (entry == null) return;
    activeTransfers.remove(batchId);
    await sendFilesDirectlyToPeer(entry.peer, entry.items);
  }

  void dismissFinishedTransfer(String batchId) {
    _sentItemsByBatch.remove(batchId);
    activeTransfers.remove(batchId);
  }

  Future<void> openHistoryRecord(TransferRecord record) async {
    final path = record.savedPath;
    if (path == null || path.isEmpty) return;
    await _bridge.openFile(path: path, mimeType: record.mimeType);
  }

  List<ChatMessage> messagesForPeer(String peerIp) =>
      chatMessagesByPeer[peerIp] ?? const [];

  List<TransferRecord> recordsForPeer(String peerIp) {
    final canonical = canonicalPeerKeyFor(peerIp);
    final paired = pairedPeers[canonical];
    bool matchesPeer(String rawIp) {
      if (rawIp == peerIp || rawIp == canonical) return true;
      if (paired != null) {
        if (paired.localIp != null && rawIp == paired.localIp) return true;
        if (paired.hasInternetEndpoint &&
            rawIp == InternetP2PService.peerIpForCode(paired.internetCode!)) {
          return true;
        }
      }
      return canonicalPeerKeyFor(rawIp) == canonical;
    }

    final list = history.where((r) => matchesPeer(r.peerIp)).toList();
    list.sort((a, b) => b.timestampMs.compareTo(a.timestampMs));
    return list;
  }

  List<ChatTimelineItem> timelineForPeer(String peerIp) {
    final canonical = canonicalPeerKeyFor(peerIp);
    final paired = pairedPeers[canonical];
    bool matchesPeer(String rawIp) {
      if (rawIp == peerIp || rawIp == canonical) return true;
      if (paired != null) {
        if (paired.localIp != null && rawIp == paired.localIp) return true;
        if (paired.hasInternetEndpoint &&
            rawIp == InternetP2PService.peerIpForCode(paired.internetCode!)) {
          return true;
        }
      }
      return canonicalPeerKeyFor(rawIp) == canonical;
    }

    final items = <ChatTimelineItem>[];
    for (final msg in chatMessagesByPeer[canonical] ?? const <ChatMessage>[]) {
      items.add(ChatTimelineItem.message(msg));
    }
    for (final record in history) {
      if (matchesPeer(record.peerIp)) {
        items.add(ChatTimelineItem.transfer(record));
      }
    }
    items.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final active in activeTransfers.values) {
      final show = !active.isFinished ||
          active.status == 'cancelled' ||
          active.status == 'failed';
      if (show && matchesPeer(active.peerIp)) {
        items.add(ChatTimelineItem.active(active, nowMs));
      }
    }
    return items;
  }

  /// Returns the latest activity timestamp and preview text for a peer thread
  /// (combining both text messages and file/app transfers).
  ({int timestampMs, String preview, ChatMessage? lastMessage, bool isTransfer})
      lastActivityForPeer(String peerIp) {
    final canonical = canonicalPeerKeyFor(peerIp);
    final msgs = chatMessagesByPeer[canonical];
    final lastMsg = (msgs != null && msgs.isNotEmpty) ? msgs.last : null;
    TransferRecord? lastRec;
    for (final r in history) {
      if (canonicalPeerKeyFor(r.peerIp) == canonical) {
        if (lastRec == null || r.timestampMs > lastRec.timestampMs) {
          lastRec = r;
        }
      }
    }

    if (lastMsg == null && lastRec == null) {
      return (timestampMs: 0, preview: '', lastMessage: null, isTransfer: false);
    }
    if (lastRec != null &&
        (lastMsg == null || lastRec.timestampMs >= lastMsg.timestampMs)) {
      final prefix = lastRec.direction == 'sent' ? 'Sent ' : 'Received ';
      final isApp = lastRec.kind == 'app' ||
          lastRec.itemName.toLowerCase().endsWith('.apk') ||
          lastRec.itemName.toLowerCase().endsWith('.apks');
      final tag = isApp ? 'App' : 'File';
      return (
        timestampMs: lastRec.timestampMs,
        preview: '$prefix$tag · ${lastRec.itemName}',
        lastMessage: null,
        isTransfer: true,
      );
    }
    return (
      timestampMs: lastMsg!.timestampMs,
      preview: lastMsg.text,
      lastMessage: lastMsg,
      isTransfer: false,
    );
  }

  int unreadChatCountFor(String peerIp) => chatUnreadByPeer[peerIp] ?? 0;

  int get totalUnreadChats =>
      chatUnreadByPeer.values.fold<int>(0, (sum, count) => sum + count);

  List<PeerDevice> get chatThreadPeers {
    final merged = <String, PeerDevice>{};
    for (final entry in pairedPeers.values) {
      if (_hiddenPeerIps.contains(entry.key)) continue;
      final status = peerStatusByKey[entry.key] ?? 'reconnecting';
      merged[entry.key] = PeerDevice(
        id: entry.key,
        name: entry.name,
        ip: entry.key,
        port: entry.activeRoute == 'local' ? entry.localPort : 0,
        transport: entry.activeRoute == 'local' ? 'lan' : 'internet',
        status: status,
        lastSeenMs: entry.lastSeenMs,
      );
    }
    for (final p in internetPeers) {
      final key = canonicalPeerKeyFor(p.ip);
      if (!_hiddenPeerIps.contains(key) && !_hiddenPeerIps.contains(p.ip)) {
        merged.putIfAbsent(key, () => p);
      }
    }
    for (final p in peers) {
      if (!p.canSendDirectly) continue;
      final key = canonicalPeerKeyFor(p.ip);
      if (!_hiddenPeerIps.contains(key) && !_hiddenPeerIps.contains(p.ip)) {
        merged.putIfAbsent(key, () => p);
      }
    }
    for (final entry in chatPeersByIp.entries) {
      final key = canonicalPeerKeyFor(entry.key);
      if (!_hiddenPeerIps.contains(key) && !_hiddenPeerIps.contains(entry.key)) {
        merged.putIfAbsent(key, () => entry.value);
      }
    }
    for (final ip in chatMessagesByPeer.keys) {
      if (ip.startsWith('group:')) continue;
      final key = canonicalPeerKeyFor(ip);
      if (_hiddenPeerIps.contains(key) || _hiddenPeerIps.contains(ip)) continue;
      final msgs = chatMessagesByPeer[ip];
      if (msgs != null && msgs.isNotEmpty) {
        merged.putIfAbsent(
          key,
          () => PeerDevice(
            id: 'chat_$key',
            name: msgs.last.peerName,
            ip: key,
            port: msgs.last.peerPort,
            transport: key.startsWith('webrtc:') ? 'internet' : 'lan',
            status: 'connected',
          ),
        );
      }
    }
    for (final r in history) {
      if (r.peerIp.isEmpty || r.peerIp == '0.0.0.0') continue;
      final key = canonicalPeerKeyFor(r.peerIp);
      if (_hiddenPeerIps.contains(key) || _hiddenPeerIps.contains(r.peerIp)) {
        continue;
      }
      merged.putIfAbsent(
        key,
        () => PeerDevice(
          id: 'chat_$key',
          name: r.peerName,
          ip: key,
          port: 45454,
          transport: key.startsWith('webrtc:') ? 'internet' : 'lan',
          status: 'connected',
        ),
      );
    }
    final list = merged.values.toList();
    list.sort((a, b) {
      final aTs = lastActivityForPeer(a.ip).timestampMs;
      final bTs = lastActivityForPeer(b.ip).timestampMs;
      if (aTs != bTs) return bTs.compareTo(aTs);
      final aUnread = unreadChatCountFor(a.ip);
      final bUnread = unreadChatCountFor(b.ip);
      if (aUnread != bUnread) return bUnread.compareTo(aUnread);
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return list;
  }

  List<GroupChat> get sortedGroups {
    final list = groupsById.values.toList();
    list.sort((a, b) {
      final aMsgs = chatMessagesByPeer[a.threadKey];
      final bMsgs = chatMessagesByPeer[b.threadKey];
      final aTs = (aMsgs != null && aMsgs.isNotEmpty)
          ? aMsgs.last.timestampMs
          : a.createdAtMs;
      final bTs = (bMsgs != null && bMsgs.isNotEmpty)
          ? bMsgs.last.timestampMs
          : b.createdAtMs;
      return bTs.compareTo(aTs);
    });
    return list;
  }

  bool isPeerTyping(String peerIp) => typingByPeer[peerIp] ?? false;

  PeerDevice resolveChatPeer(String ip, String fallbackName, int fallbackPort) {
    final rtc = internetPeers.firstWhereOrNull((p) => p.ip == ip);
    if (rtc != null) return rtc;
    final live = peers.firstWhereOrNull((p) => p.ip == ip);
    if (live != null) return live;
    final cached = chatPeersByIp[ip];
    if (cached != null) return cached;
    return PeerDevice(
      id: 'chat_$ip',
      name: fallbackName.isEmpty ? ip : fallbackName,
      ip: ip,
      port: fallbackPort,
      transport: ip.startsWith('webrtc:') ? 'internet' : 'lan',
      status: 'connected',
    );
  }

  void _rememberChatPeer(String ip, String name, int port) {
    final existing = chatPeersByIp[ip];
    final nextName = _pickBetterPeerName(
      existing?.name ?? '',
      name.isEmpty ? ip : name,
    );
    chatPeersByIp[ip] = PeerDevice(
      id: 'chat_$ip',
      name: nextName.isEmpty ? ip : nextName,
      ip: ip,
      port: port > 0 ? port : (existing?.port ?? 45454),
      transport: ip.startsWith('webrtc:') ? 'internet' : 'lan',
      status: 'connected',
    );
  }

  void _ingestIncomingChatMessage(Map<dynamic, dynamic> raw) {
    final parsed = ChatMessage.fromMap(raw);
    if (parsed.peerIp.isEmpty || parsed.text.trim().isEmpty) return;
    final canonicalKey = canonicalPeerKeyFor(parsed.peerIp);
    final msg = canonicalKey == parsed.peerIp
        ? parsed
        : ChatMessage(
            id: parsed.id,
            peerIp: canonicalKey,
            peerName: parsed.peerName,
            peerPort: parsed.peerPort,
            text: parsed.text,
            direction: parsed.direction,
            timestampMs: parsed.timestampMs,
            status: parsed.status,
            error: parsed.error,
            groupId: parsed.groupId,
            groupName: parsed.groupName,
            groupMembers: parsed.groupMembers,
          );
    _hiddenPeerIps.remove(canonicalKey);
    _hiddenPeerIps.remove(parsed.peerIp);
    _rememberChatPeer(canonicalKey, msg.peerName, msg.peerPort);
    if (!parsed.peerIp.startsWith('webrtc:') && parsed.peerPort > 0) {
      _upsertPairedPeer(
        preferredKey: canonicalKey,
        name: msg.peerName,
        localIp: parsed.peerIp,
        localPort: parsed.peerPort,
        activeRoute: 'local',
      );
      peerStatusByKey[canonicalKey] = 'connected';
      peerStatusByKey.refresh();
    }
    _setPeerTyping(canonicalKey, false);

    if (msg.isGroup) {
      final gid = msg.groupId!;
      final gKey = 'group:$gid';
      final myIp = deviceInfo.value?.primaryIp;
      final memberMap = <String, GroupMember>{};
      final existingGroup = groupsById[gid];
      if (existingGroup != null) {
        for (final m in existingGroup.members) {
          memberMap[m.ip] = m;
        }
      }
      for (final m in msg.groupMembers) {
        if (m.ip != myIp) {
          memberMap[m.ip] = m;
        }
      }
      memberMap[msg.peerIp] = GroupMember(
        ip: msg.peerIp,
        name: msg.peerName,
        port: msg.peerPort,
      );
      final updatedGroup = GroupChat(
        id: gid,
        name: msg.groupName ?? existingGroup?.name ?? 'Group Chat',
        members: memberMap.values.toList(),
        createdAtMs: existingGroup?.createdAtMs ?? msg.timestampMs,
      );
      groupsById[gid] = updatedGroup;
      groupsById.refresh();
      unawaited(_bridge.saveChatGroup(updatedGroup));

      final existing = List<ChatMessage>.from(
        chatMessagesByPeer[gKey] ?? const [],
      );
      if (existing.any((m) => m.id == msg.id)) return;
      existing.add(msg);
      chatMessagesByPeer[gKey] = existing;
      chatMessagesByPeer.refresh();
      unawaited(_bridge.saveChatMessage(gKey, msg));

      if (activeChatPeerIp.value != gKey) {
        final nextUnread = (chatUnreadByPeer[gKey] ?? 0) + 1;
        chatUnreadByPeer[gKey] = nextUnread;
        chatUnreadByPeer.refresh();
        unawaited(_bridge.setChatUnread(gKey, nextUnread));
      }
      if (parsed.peerIp.startsWith('webrtc:')) {
        unawaited(
          _bridge.showChatNotification(
            peerIp: gKey,
            peerName: msg.groupName ?? msg.peerName,
            peerPort: 0,
            text: '${msg.peerName}: ${msg.text}',
            timestampMs: msg.timestampMs,
          ),
        );
      }
      return;
    }

    final existing = List<ChatMessage>.from(
      chatMessagesByPeer[msg.peerIp] ?? const [],
    );
    if (existing.any((m) => m.id == msg.id)) return;
    existing.add(msg);
    chatMessagesByPeer[msg.peerIp] = existing;
    chatMessagesByPeer.refresh();
    unawaited(_bridge.saveChatMessage(msg.peerIp, msg));

    if (activeChatPeerIp.value == msg.peerIp) {
      unawaited(
        _sendReadReceiptsFor(
          resolveChatPeer(msg.peerIp, msg.peerName, msg.peerPort),
          [msg.id],
        ),
      );
    } else {
      final nextUnread = (chatUnreadByPeer[msg.peerIp] ?? 0) + 1;
      chatUnreadByPeer[msg.peerIp] = nextUnread;
      chatUnreadByPeer.refresh();
      unawaited(_bridge.setChatUnread(msg.peerIp, nextUnread));
    }
    if (parsed.peerIp.startsWith('webrtc:')) {
      unawaited(
        _bridge.showChatNotification(
          peerIp: msg.peerIp,
          peerName: msg.peerName,
          peerPort: 0,
          text: msg.text,
          timestampMs: msg.timestampMs,
        ),
      );
    }
  }

  void _setPeerTyping(String peerIp, bool isTyping) {
    _typingResetTimers.remove(peerIp)?.cancel();
    if (isTyping) {
      typingByPeer[peerIp] = true;
      typingByPeer.refresh();
      _typingResetTimers[peerIp] = Timer(const Duration(seconds: 5), () {
        typingByPeer[peerIp] = false;
        typingByPeer.refresh();
        _typingResetTimers.remove(peerIp);
      });
    } else if (typingByPeer[peerIp] == true) {
      typingByPeer[peerIp] = false;
      typingByPeer.refresh();
    }
  }

  void _markMessagesRead(String peerIp, Set<String> messageIds) {
    final existing = chatMessagesByPeer[peerIp];
    if (existing == null || existing.isEmpty) return;
    final markedIds = <String>[];
    final updated = existing.map((m) {
      if (m.isSent && m.status != 'read' && messageIds.contains(m.id)) {
        markedIds.add(m.id);
        return m.copyWith(status: 'read', error: null);
      }
      return m;
    }).toList();
    if (markedIds.isNotEmpty) {
      chatMessagesByPeer[peerIp] = updated;
      chatMessagesByPeer.refresh();
      unawaited(_bridge.markChatMessagesRead(markedIds));
    }
  }

  Future<void> _sendReadReceiptsFor(
    PeerDevice peer,
    List<String> messageIds,
  ) async {
    final fresh = messageIds.where((id) => _sentReadIds.add(id)).toList();
    if (fresh.isEmpty) return;
    final active = livePeerFor(peer);
    if (!active.canSendDirectly) return;
    if (active.transport == 'internet' || active.ip.startsWith('webrtc:')) {
      await _internetService.sendChatRead(active.ip, fresh);
      return;
    }
    final ok = await _bridge.sendChatRead(
      targetIp: active.ip,
      targetPort: active.port,
      messageIds: fresh,
    );
    if (!ok) {
      _sentReadIds.removeAll(fresh);
    }
  }

  void _openChatFromPayload(Map<dynamic, dynamic> data) {
    final ip = (data['peerIp'] as String?)?.trim() ?? '';
    if (ip.isEmpty) return;
    final name = (data['peerName'] as String?) ?? ip;
    final port = ((data['peerPort'] as num?)?.toInt()) ?? 45454;
    final peer = resolveChatPeer(ip, name, port);
    if (activeChatPeerIp.value == peer.ip) return;
    if (Get.key.currentState == null) return;
    Get.to<void>(() => ChatScreen(peer: peer));
  }

  void openChat(PeerDevice peer) {
    final canonical = canonicalPeerKeyFor(peer.ip);
    final paired = pairedPeers[canonical];
    _rememberChatPeer(canonical, peer.name, peer.port);
    activeChatPeerIp.value = canonical;
    unawaited(
      _bridge.setActiveChatPeer(
        canonical,
        altPeerIp: paired?.localIp,
      ),
    );
    if (chatUnreadByPeer.containsKey(canonical)) {
      chatUnreadByPeer.remove(canonical);
      chatUnreadByPeer.refresh();
      unawaited(_bridge.setChatUnread(canonical, 0));
    }
    final unreadIncomingIds = (chatMessagesByPeer[canonical] ?? const [])
        .where((m) => !m.isSent && !_sentReadIds.contains(m.id))
        .map((m) => m.id)
        .toList();
    if (unreadIncomingIds.isNotEmpty) {
      unawaited(_sendReadReceiptsFor(peer, unreadIncomingIds));
    }
  }

  void closeChat(String peerIp) {
    final canonical = canonicalPeerKeyFor(peerIp);
    if (activeChatPeerIp.value == canonical || activeChatPeerIp.value == peerIp) {
      activeChatPeerIp.value = null;
      unawaited(_bridge.setActiveChatPeer(null));
    }
  }

  Future<void> setChatTyping(PeerDevice peer, bool isTyping) async {
    final active = livePeerFor(peer);
    if (!active.canSendDirectly) return;
    if (active.transport == 'internet' || active.ip.startsWith('webrtc:')) {
      await _internetService.sendChatTyping(active.ip, isTyping);
      return;
    }
    await _bridge.sendChatTyping(
      targetIp: active.ip,
      targetPort: active.port,
      isTyping: isTyping,
    );
  }

  void clearChat(String peerIp) {
    final removedIds = (chatMessagesByPeer[peerIp] ?? const [])
        .map((m) => m.id);
    _sentReadIds.removeAll(removedIds);
    chatMessagesByPeer.remove(peerIp);
    chatUnreadByPeer.remove(peerIp);
    chatMessagesByPeer.refresh();
    chatUnreadByPeer.refresh();
    unawaited(_bridge.clearChatThread(peerIp));
  }

  void deleteMessage(String threadKey, String messageId) {
    final existing = chatMessagesByPeer[threadKey];
    if (existing == null) return;
    final updated = existing.where((m) => m.id != messageId).toList();
    if (updated.isEmpty) {
      chatMessagesByPeer.remove(threadKey);
    } else {
      chatMessagesByPeer[threadKey] = updated;
    }
    chatMessagesByPeer.refresh();
    _sentReadIds.remove(messageId);
    unawaited(_bridge.deleteChatMessage(messageId));
  }

  Future<void> deleteTransferRecord(String recordId) async {
    history.removeWhere((r) => r.id == recordId);
    await _bridge.deleteHistoryRecord(recordId);
  }

  Future<void> deleteTransfersForPeer(String peerIp) async {
    history.removeWhere((r) => r.peerIp == peerIp);
    await _bridge.deleteHistoryForPeer(peerIp);
  }

  Future<void> removeConnection(PeerDevice peer) async {
    final canonical = canonicalPeerKeyFor(peer.ip);
    final paired = pairedPeers.remove(canonical);
    if (paired != null) {
      pairedPeers.refresh();
      _persistPairedPeers();
    }
    peerStatusByKey.remove(canonical);
    peerStatusByKey.refresh();
    _queuedLocalChatsByKey.remove(canonical);
    _hiddenPeerIps.add(peer.ip);
    _hiddenPeerIps.add(canonical);
    chatPeersByIp.remove(peer.ip);
    chatPeersByIp.remove(canonical);
    chatUnreadByPeer.remove(peer.ip);
    chatUnreadByPeer.remove(canonical);
    typingByPeer.remove(peer.ip);
    typingByPeer.remove(canonical);
    chatPeersByIp.refresh();
    chatUnreadByPeer.refresh();
    typingByPeer.refresh();
    if (paired != null && paired.hasInternetEndpoint) {
      await _internetService.disconnectPeer(
        InternetP2PService.peerIpForCode(paired.internetCode!),
      );
      internetPeers.removeWhere(
        (p) => p.ip == InternetP2PService.peerIpForCode(paired.internetCode!),
      );
    }
    if (peer.transport == 'manual') {
      await removeManualPeer(peer.id);
    } else if (peer.transport == 'internet') {
      await _internetService.disconnectPeer(peer.ip);
      internetPeers.removeWhere((p) => p.ip == peer.ip);
    } else if (peer.transport == 'wifi_direct' && peer.status == 'connected') {
      await disconnectWifiDirect();
    }
  }

  GroupChat createGroupChat({
    required String name,
    required List<PeerDevice> selectedPeers,
  }) {
    final cleanName = name.trim().isEmpty ? 'Group Chat' : name.trim();
    final id = 'grp_${DateTime.now().microsecondsSinceEpoch}_${++_chatCounter}';
    final members = selectedPeers
        .where((p) => p.canSendDirectly)
        .map((p) => GroupMember(ip: p.ip, name: p.name, port: p.port))
        .toList();
    final group = GroupChat(
      id: id,
      name: cleanName,
      members: members,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    groupsById[id] = group;
    groupsById.refresh();
    unawaited(_bridge.saveChatGroup(group));
    return group;
  }

  void openGroupChat(GroupChat group) {
    final key = group.threadKey;
    activeChatPeerIp.value = key;
    unawaited(_bridge.setActiveChatPeer(key));
    if (chatUnreadByPeer.containsKey(key)) {
      chatUnreadByPeer.remove(key);
      chatUnreadByPeer.refresh();
      unawaited(_bridge.setChatUnread(key, 0));
    }
  }

  void closeGroupChat(String groupId) {
    final key = 'group:$groupId';
    if (activeChatPeerIp.value == key) {
      activeChatPeerIp.value = null;
      unawaited(_bridge.setActiveChatPeer(null));
    }
  }

  void deleteGroup(String groupId) {
    final key = 'group:$groupId';
    groupsById.remove(groupId);
    groupsById.refresh();
    clearChat(key);
    unawaited(_bridge.deleteChatGroup(groupId));
  }

  Future<void> sendGroupMessage(GroupChat group, String rawText) async {
    final text = rawText.trim();
    if (text.isEmpty || group.members.isEmpty) return;

    final id = 'msg_${DateTime.now().microsecondsSinceEpoch}_${++_chatCounter}';
    final myInfo = deviceInfo.value;
    final roster = <GroupMember>[
      ...group.members,
      if (myInfo != null &&
          myInfo.primaryIp.isNotEmpty &&
          myInfo.primaryIp != '0.0.0.0')
        GroupMember(
          ip: myInfo.primaryIp,
          name: myInfo.name,
          port: myInfo.port,
        ),
    ];

    final outgoing = ChatMessage(
      id: id,
      peerIp: group.threadKey,
      peerName: group.name,
      peerPort: 45454,
      text: text,
      direction: 'sent',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      status: 'sending',
      groupId: group.id,
      groupName: group.name,
      groupMembers: roster,
    );
    _appendChatMessage(outgoing);

    var anyDelivered = false;
    String? lastError;
    await Future.wait(
      group.members.map((member) async {
        final isRtc = member.ip.startsWith('webrtc:');
        final res = isRtc
            ? await _internetService.sendChatMessage(
                peerIp: member.ip,
                messageId: id,
                text: text,
                groupId: group.id,
                groupName: group.name,
                groupMembers: roster,
              )
            : await _bridge.sendChatMessage(
                targetIp: member.ip,
                targetPort: member.port,
                messageId: id,
                text: text,
                groupId: group.id,
                groupName: group.name,
                groupMembers: roster,
              );
        if (res.ok) {
          anyDelivered = true;
        } else {
          lastError = res.error;
        }
      }),
    );

    _updateChatMessage(
      group.threadKey,
      outgoing.copyWith(
        status: anyDelivered ? 'received' : 'failed',
        error: anyDelivered ? null : (lastError ?? 'No group members reachable'),
      ),
    );
  }

  Future<void> pickAndSendFilesToGroup(
    GroupChat group, {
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
        await sendFilesToGroup(group, picked);
      }
    } catch (_) {
      // Ignore picker errors.
    }
  }

  Future<void> sendFilesToGroup(GroupChat group, List<ShareItem> items) async {
    if (items.isEmpty || group.members.isEmpty) return;
    await Future.wait(
      group.members.map(
        (member) => sendFilesDirectlyToPeer(member.toPeerDevice(), items),
      ),
    );
  }

  Future<void> sendChatMessage(PeerDevice peer, String rawText) async {
    final text = rawText.trim();
    if (text.isEmpty) return;
    if (!peer.canSendDirectly) return;

    _rememberChatPeer(peer.ip, peer.name, peer.port);
    final id = 'msg_${DateTime.now().microsecondsSinceEpoch}_${++_chatCounter}';
    final outgoing = ChatMessage(
      id: id,
      peerIp: peer.ip,
      peerName: peer.name,
      peerPort: peer.port,
      text: text,
      direction: 'sent',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      status: 'sending',
    );
    _appendChatMessage(outgoing);
    await _deliverChatMessage(peer, outgoing);
  }

  Future<void> retryChatMessage(PeerDevice peer, ChatMessage msg) async {
    _updateChatMessage(peer.ip, msg.copyWith(status: 'sending', error: null));
    await _deliverChatMessage(peer, msg);
  }

  Future<void> _deliverChatMessage(
    PeerDevice peer,
    ChatMessage msg, {
    String? threadKey,
    bool requeueOnFail = false,
  }) async {
    final targetKey = threadKey ?? peer.ip;
    final active = livePeerFor(peer);
    try {
      final res = (active.transport == 'internet' || active.ip.startsWith('webrtc:'))
          ? await _internetService.sendChatMessage(
              peerIp: active.ip,
              messageId: msg.id,
              text: msg.text,
            )
          : await _bridge.sendChatMessage(
              targetIp: active.ip,
              targetPort: active.port,
              messageId: msg.id,
              text: msg.text,
            );
      if (res.ok) {
        final nextStatus = res.status == 'received' ? 'received' : 'sent';
        final current = (chatMessagesByPeer[targetKey] ?? const [])
            .firstWhereOrNull((m) => m.id == msg.id);
        if (current?.status != 'read') {
          _updateChatMessage(
            targetKey,
            msg.copyWith(status: nextStatus, error: null),
          );
        }
      } else if (pairedPeers.containsKey(canonicalPeerKeyFor(targetKey))) {
        final canonical = canonicalPeerKeyFor(targetKey);
        if (requeueOnFail ||
            !( _queuedLocalChatsByKey[canonical]?.any((m) => m.id == msg.id) ?? false)) {
          _queuedLocalChatsByKey.putIfAbsent(canonical, () => []).add(msg);
        }
        _updateChatMessage(
          targetKey,
          msg.copyWith(status: 'sending', error: null),
        );
        unawaited(_reevaluateAllRoutes());
      } else {
        _updateChatMessage(
          targetKey,
          msg.copyWith(
            status: 'failed',
            error: res.error ?? 'Failed to send message',
          ),
        );
      }
    } catch (e) {
      if (pairedPeers.containsKey(canonicalPeerKeyFor(targetKey))) {
        final canonical = canonicalPeerKeyFor(targetKey);
        _queuedLocalChatsByKey.putIfAbsent(canonical, () => []).add(msg);
        _updateChatMessage(
          targetKey,
          msg.copyWith(status: 'sending', error: null),
        );
        unawaited(_reevaluateAllRoutes());
      } else {
        _updateChatMessage(
          targetKey,
          msg.copyWith(status: 'failed', error: '$e'),
        );
      }
    }
  }

  void _appendChatMessage(ChatMessage msg) {
    final list = List<ChatMessage>.from(
      chatMessagesByPeer[msg.peerIp] ?? const [],
    );
    list.add(msg);
    chatMessagesByPeer[msg.peerIp] = list;
    chatMessagesByPeer.refresh();
    unawaited(_bridge.saveChatMessage(msg.peerIp, msg));
  }

  void _updateChatMessage(String peerIp, ChatMessage updated) {
    final list = List<ChatMessage>.from(
      chatMessagesByPeer[peerIp] ?? const [],
    );
    final idx = list.indexWhere((m) => m.id == updated.id);
    if (idx < 0) return;
    list[idx] = updated;
    chatMessagesByPeer[peerIp] = list;
    chatMessagesByPeer.refresh();
    unawaited(
      _bridge.updateChatStatus(
        updated.id,
        updated.status,
        error: updated.error,
      ),
    );
  }

  // ─── Custom Chat Lists ────────────────────────────────────────────────────

  void _loadCustomChatLists(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! List) return;
      final parsed = <CustomChatList>[];
      for (final item in decoded) {
        if (item is Map) {
          final list = CustomChatList.fromMap(item);
          if (list.id.isNotEmpty) parsed.add(list);
        }
      }
      customChatLists.assignAll(parsed);
    } catch (_) {
      // Ignore corrupted prefs
    }
  }

  void _persistCustomChatLists() {
    final json = jsonEncode(customChatLists.map((l) => l.toMap()).toList());
    unawaited(_bridge.saveCustomChatListsJson(json));
  }

  String _chatListKeyFor(String rawKey) {
    if (rawKey.startsWith('group:')) return rawKey;
    return canonicalPeerKeyFor(rawKey);
  }

  bool isChatInList(String listId, String chatKey) {
    final list = customChatLists.firstWhereOrNull((l) => l.id == listId);
    if (list == null) return false;
    final key = _chatListKeyFor(chatKey);
    return list.memberKeys.contains(key) || list.memberKeys.contains(chatKey);
  }

  List<CustomChatList> listsForChat(String chatKey) {
    final key = _chatListKeyFor(chatKey);
    return customChatLists
        .where((l) => l.memberKeys.contains(key) || l.memberKeys.contains(chatKey))
        .toList();
  }

  CustomChatList createCustomChatList({
    required String name,
    List<String> memberKeys = const [],
    int colorValue = 0xFF0E7490,
  }) {
    final trimmed = name.trim();
    final id = 'list_${DateTime.now().microsecondsSinceEpoch}';
    final normalizedMembers =
        memberKeys.map(_chatListKeyFor).where((k) => k.isNotEmpty).toSet().toList();
    final created = CustomChatList(
      id: id,
      name: trimmed.isEmpty ? 'List' : trimmed,
      memberKeys: normalizedMembers,
      colorValue: colorValue,
    );
    customChatLists.add(created);
    _persistCustomChatLists();
    return created;
  }

  void updateCustomChatList(
    String id, {
    String? name,
    List<String>? memberKeys,
    int? colorValue,
  }) {
    final idx = customChatLists.indexWhere((l) => l.id == id);
    if (idx < 0) return;
    final normalizedMembers = memberKeys
        ?.map(_chatListKeyFor)
        .where((k) => k.isNotEmpty)
        .toSet()
        .toList();
    customChatLists[idx] = customChatLists[idx].copyWith(
      name: name?.trim().isNotEmpty == true ? name!.trim() : null,
      memberKeys: normalizedMembers,
      colorValue: colorValue,
    );
    customChatLists.refresh();
    _persistCustomChatLists();
  }

  void deleteCustomChatList(String id) {
    customChatLists.removeWhere((l) => l.id == id);
    if (selectedChatFilter.value == 'list:$id') {
      selectedChatFilter.value = 'all';
    }
    _persistCustomChatLists();
  }

  void toggleChatInList(String listId, String chatKey) {
    final idx = customChatLists.indexWhere((l) => l.id == listId);
    if (idx < 0) return;
    final list = customChatLists[idx];
    final canonical = _chatListKeyFor(chatKey);
    final members = List<String>.from(list.memberKeys);
    if (members.contains(canonical) || members.contains(chatKey)) {
      members.remove(canonical);
      members.remove(chatKey);
    } else {
      members.add(canonical);
    }
    customChatLists[idx] = list.copyWith(memberKeys: members);
    customChatLists.refresh();
    _persistCustomChatLists();
  }

  void setSelectedChatFilter(String filter) {
    selectedChatFilter.value = filter;
  }

  // ─── Voice & Video Calling ────────────────────────────────────────────────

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
    var live = livePeerFor(peer);
    // If paired route is currently internet, do a quick probe on any known
    // local IP so hotspot/LAN calls don't mistakenly route over the internet.
    if (live.transport == 'internet') {
      final canonical = canonicalPeerKeyFor(peer.ip);
      final paired = pairedPeers[canonical] ?? _findPairedPeer(ip: peer.ip);
      final localIp = paired?.localIp;
      final localPort = (paired != null && paired.localPort > 0)
          ? paired.localPort
          : 45454;
      final isCgnat = localIp != null &&
          (localIp.startsWith('100.') || localIp.startsWith('192.0.0.'));
      if (localIp != null &&
          localIp.isNotEmpty &&
          localIp != '0.0.0.0' &&
          !isCgnat) {
        final reachable = await _bridge.probeTcpPeer(
          ip: localIp,
          port: localPort,
          timeoutMs: 700,
        );
        if (reachable) {
          live = PeerDevice(
            id: live.id,
            name: live.name,
            ip: localIp,
            port: localPort,
            transport: 'lan',
            status: 'connected',
            lastSeenMs: DateTime.now().millisecondsSinceEpoch,
          );
        }
      }
    }
    if (!live.canSendDirectly) return;
    final transport = live.transport == 'internet' ? 'internet' : 'local';
    final callId = _callService.newCallId();
    _rememberChatPeer(live.ip, live.name, live.port);
    // Pre-pin the originating route BEFORE sending `invite`.
    _callRoutes[callId] = (
      transport: transport,
      ip: live.ip,
      port: live.port > 0 ? live.port : 45454,
    );
    final started = await _callService.startCall(
      live,
      isVideo: isVideo,
      callId: callId,
    );
    if (started) {
      _openCallScreenIfNeeded();
    } else {
      _callRoutes.remove(callId);
    }
  }

  Future<void> acceptCall() => _callService.acceptCall();
  Future<void> declineCall() => _callService.declineCall();
  Future<void> endCall() => _callService.endCall();
  Future<void> toggleCallMute() => _callService.toggleMute();
  Future<void> toggleCallCamera() => _callService.toggleCamera();
  Future<void> switchCallCamera() => _callService.switchCamera();
  Future<void> toggleCallSpeaker() => _callService.toggleSpeaker();

  Future<bool> _sendCallSignal(
    String peerIp,
    int peerPort,
    Map<String, dynamic> signal,
  ) async {
    final callId = (signal['callId'] as String?) ?? '';
    final pinned = callId.isNotEmpty ? _callRoutes[callId] : null;
    final canonical = canonicalPeerKeyFor(peerIp);
    final paired = pairedPeers[canonical];

    // If this call was initiated or received over LOCAL TCP, ALWAYS send
    // signals back over that exact local IP:port first so ICE never splits
    // across mismatched routes.
    if (pinned != null && pinned.transport == 'local') {
      final localOk = await _bridge.sendCallSignal(
        targetIp: pinned.ip,
        targetPort: pinned.port > 0 ? pinned.port : 45454,
        signalJson: jsonEncode(signal),
      );
      if (localOk) return true;
      // Fallback to WebRTC only if the local socket suddenly dropped.
      if (paired?.hasInternetEndpoint ?? false) {
        return _internetService.sendCallSignal(
          InternetP2PService.peerIpForCode(paired!.internetCode!),
          signal,
        );
      }
      return false;
    }

    if (pinned != null && pinned.transport == 'internet') {
      final rtcOk = await _internetService.sendCallSignal(pinned.ip, signal);
      if (rtcOk) return true;
      final fallbackIp = paired?.localIp;
      final fallbackPort = (paired != null && paired.localPort > 0)
          ? paired.localPort
          : 45454;
      if (fallbackIp != null &&
          fallbackIp.isNotEmpty &&
          fallbackIp != '0.0.0.0') {
        return _bridge.sendCallSignal(
          targetIp: fallbackIp,
          targetPort: fallbackPort,
          signalJson: jsonEncode(signal),
        );
      }
      return false;
    }

    final live = livePeerFor(
      PeerDevice(
        id: 'call_$canonical',
        name: chatPeersByIp[canonical]?.name ?? canonical,
        ip: canonical,
        port: peerPort,
        transport: canonical.startsWith('webrtc:') ? 'internet' : 'lan',
      ),
    );
    if (live.transport == 'internet' ||
        live.ip.startsWith('webrtc:')) {
      final ok = await _internetService.sendCallSignal(live.ip, signal);
      if (ok && callId.isNotEmpty) {
        _callRoutes[callId] = (transport: 'internet', ip: live.ip, port: 0);
      }
      if (ok) return true;
    }
    final localIp = paired?.localIp ??
        (!live.ip.startsWith('webrtc:') ? live.ip : null) ??
        (!peerIp.startsWith('webrtc:') ? peerIp : null);
    final localPort = (paired != null && paired.localPort > 0)
        ? paired.localPort
        : (live.port > 0 ? live.port : (peerPort > 0 ? peerPort : 45454));
    if (localIp != null && localIp.isNotEmpty && localIp != '0.0.0.0') {
      final ok = await _bridge.sendCallSignal(
        targetIp: localIp,
        targetPort: localPort,
        signalJson: jsonEncode(signal),
      );
      if (ok && callId.isNotEmpty) {
        _callRoutes[callId] = (
          transport: 'local',
          ip: localIp,
          port: localPort,
        );
      }
      return ok;
    }
    return false;
  }

  void _handleIncomingCallSignal(
    String canonicalKey,
    String peerName,
    int peerPort,
    Map<String, dynamic> signal, {
    required String transport,
    required String rawIp,
    int peerStunPort = 0,
  }) {
    final callId = (signal['callId'] as String?) ?? '';
    final kind = (signal['kind'] as String?) ?? '';
    if (callId.isNotEmpty && (kind == 'invite' || !_callRoutes.containsKey(callId))) {
      _callRoutes[callId] = (
        transport: transport,
        ip: rawIp,
        port: peerPort > 0 ? peerPort : 45454,
      );
    }
    final betterName = _pickBetterPeerName(
      chatPeersByIp[canonicalKey]?.name ?? '',
      peerName.isEmpty ? canonicalKey : peerName,
    );
    _rememberChatPeer(canonicalKey, betterName, peerPort);
    unawaited(
      _callService
          .handleRemoteSignal(
            peerIp: canonicalKey,
            peerName: betterName,
            peerPort: peerPort,
            transport: transport,
            localIp: transport == 'local' ? rawIp : null,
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
    String peerIp,
    String peerName,
    int peerPort,
    CallEventMeta event,
  ) {
    _callRoutes.remove(event.callId);
    final key = canonicalPeerKeyFor(peerIp);
    _hiddenPeerIps.remove(key);
    _rememberChatPeer(key, peerName, peerPort);
    final msg = ChatMessage(
      id: 'call_${event.callId}_${event.direction}',
      peerIp: key,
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
    _routeMonitorTimer?.cancel();
    _routeMonitorTimer = null;
    for (final timer in _typingResetTimers.values) {
      timer.cancel();
    }
    _typingResetTimers.clear();
    unawaited(_callService.dispose());
    unawaited(_internetService.disconnectAll());
    _eventSub?.cancel();
    super.onClose();
  }
}
