import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

import '../models/models.dart';
import '../screens/chat_screen.dart';
import '../services/internet_p2p_service.dart';
import '../services/native_bridge.dart';
import '../utils/formatters.dart';
import '../widgets/incoming_transfer_dialog.dart';

class AppController extends GetxController {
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
  final autoAccept = false.obs;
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
  final selectedAppPackages = <String>{}.obs;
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
  final _hiddenPeerIps = <String>{}.obs;
  final Map<String, Timer> _typingResetTimers = {};
  final Set<String> _sentReadIds = {};
  int _chatCounter = 0;

  String? _shownIncomingBatchId;

  int get totalStagedBytes =>
      stagedItems.fold<int>(0, (sum, item) => sum + item.size);

  bool get hasActiveTransfers =>
      activeTransfers.values.any((t) => !t.isFinished);

  int get activeTransferCount =>
      activeTransfers.values.where((t) => !t.isFinished).length;

  @override
  void onInit() {
    super.onInit();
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
        _showNotice('Same network detected — connected locally to $name');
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
            _showNotice('Connected to ${peer.name} over Internet');
          }
        }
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
        if (mapped.status == 'failed') {
          _showNotice(mapped.error ?? 'Transfer failed', isError: true);
        }
      },
      onNotice: (msg, {isError = false}) => _showNotice(msg, isError: isError),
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
      ]);

      final info = results[0] as DeviceInfo;
      deviceInfo.value = info;
      _internetService.setSelfName(info.name);
      autoAccept.value = info.autoAccept;
      backgroundEnabled.value = info.backgroundEnabled;
      backgroundServiceRunning.value = info.backgroundServiceRunning;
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

      final shared = results[5] as List<ShareItem>;
      if (shared.isNotEmpty) {
        addStagedItems(shared);
        currentTabIndex.value = 0;
        _showNotice('${shared.length} shared item(s) ready — tap a device to send');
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
      // Keep WebRTC peering ON by default so this device is immediately
      // reachable on its persistent 8-digit code without tapping Start.
      if (info.internetCode.isNotEmpty) {
        unawaited(ensureDefaultInternetPeering());
      }
    } catch (e) {
      _showNotice('Initialization notice: $e', isError: true);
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
        final err = event.data['error'] as String?;
        if (err != null) _showNotice(err, isError: true);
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
        if (mapped.status == 'failed') {
          _showNotice(mapped.error ?? 'Transfer failed', isError: true);
        } else if (mapped.status == 'declined') {
          _showNotice('${mapped.peerName} declined the transfer', isError: true);
        }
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
          _showNotice('${items.length} file(s) ready — tap a device to send');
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

      case 'openChat':
        _openChatFromPayload(event.data);
        break;

      case 'error':
        final msg = event.data['message'] as String?;
        if (msg != null && msg.isNotEmpty) {
          _showNotice(msg, isError: true);
        }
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

  void setThemeMode(ThemeMode mode) {
    if (themeMode.value == mode) return;
    themeMode.value = mode;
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

  Future<void> updateDeviceName(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    try {
      final info = await _bridge.setDeviceName(trimmed);
      deviceInfo.value = info;
      _internetService.setSelfName(info.name);
      _showNotice('Device renamed to $trimmed');
    } catch (e) {
      _showNotice('Could not rename device: $e', isError: true);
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
      _showNotice('Profile updated');
    } catch (e) {
      _showNotice('Could not update profile: $e', isError: true);
    }
  }

  Future<void> setAutoAccept(bool value) async {
    try {
      autoAccept.value = await _bridge.setAutoAccept(value);
    } catch (e) {
      _showNotice('Could not update auto-accept: $e', isError: true);
    }
  }

  Future<void> setBackgroundService(bool enabled) async {
    try {
      final res = await _bridge.setBackgroundService(enabled);
      backgroundEnabled.value = res.enabled;
      backgroundServiceRunning.value = res.running;
      _showNotice(
        res.enabled
            ? 'Background service enabled'
            : 'Background service stopped',
      );
    } catch (e) {
      _showNotice('Could not update background service: $e', isError: true);
    }
  }

  Future<void> requestPermissions() async {
    try {
      permissions.value = await _bridge.requestPermissions();
      if (permissions.value.allCoreGranted) {
        _showNotice('Permissions granted');
      }
    } catch (e) {
      _showNotice('Permission request failed: $e', isError: true);
    }
  }

  Future<void> openInstallSettings() => _bridge.openInstallPermissionSettings();
  Future<void> openAppSettings() => _bridge.openAppSettings();

  Future<void> startDiscovery({String mode = 'all'}) async {
    try {
      await _bridge.startDiscovery(mode: mode);
      peers.assignAll(await _bridge.getPeers());
      deviceInfo.value = await _bridge.getDeviceInfo();
    } catch (e) {
      _showNotice('Discovery error: $e', isError: true);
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
    if (addr == null || addr.isEmpty) {
      _showNotice('No Wi-Fi Direct address available', isError: true);
      return;
    }
    final res = await _bridge.connectWifiDirect(addr);
    if (res.ok) {
      _showNotice('Wi-Fi Direct invitation sent to ${peer.name}');
    } else {
      _showNotice(res.error ?? 'Failed to connect', isError: true);
    }
  }

  final creatingWifiDirectGroup = false.obs;

  Future<void> createWifiDirectGroup() async {
    if (creatingWifiDirectGroup.value) return;
    creatingWifiDirectGroup.value = true;
    try {
      final res = await _bridge.createWifiDirectGroup();
      if (res.ok) {
        _showNotice('Wi-Fi Direct group created!');
        await refreshDeviceInfo();
      } else {
        _showNotice(
          res.error ?? 'Could not create Wi-Fi Direct group',
          isError: true,
        );
      }
    } catch (e) {
      _showNotice('Wi-Fi Direct error: $e', isError: true);
    } finally {
      creatingWifiDirectGroup.value = false;
    }
  }

  Future<void> disconnectWifiDirect() async {
    final ok = await _bridge.disconnectWifiDirect();
    if (ok) {
      _showNotice('Disconnected from Wi-Fi Direct group');
    }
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
      _showNotice('Added ${peer.name} (${peer.ip})');
      return peer;
    } catch (e) {
      _showNotice('Could not add device: $e', isError: true);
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
    }
    loadingApps.value = true;
    try {
      final apps = await _bridge.getInstalledApps(
        includeSystem: includeSystemApps.value,
        forceRefresh: forceRefresh,
      );
      installedApps.assignAll(apps);
      _appsLoadedOnce = true;
    } catch (e) {
      _showNotice('Could not list apps: $e', isError: true);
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

  bool isAppSelected(String packageName) =>
      selectedAppPackages.contains(packageName);

  void toggleAppSelection(InstalledApp app) {
    if (selectedAppPackages.contains(app.packageName)) {
      selectedAppPackages.remove(app.packageName);
      stagedItems.removeWhere(
        (item) => item.kind == 'app' && item.packageName == app.packageName,
      );
    } else {
      selectedAppPackages.add(app.packageName);
      stagedItems.add(app.toShareItem());
    }
  }

  Future<void> pickFiles({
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
        addStagedItems(picked);
        _showNotice('Added ${picked.length} file(s) to queue');
      }
    } catch (e) {
      _showNotice('File picker failed: $e', isError: true);
    }
  }

  void addStagedItems(List<ShareItem> items) {
    for (final item in items) {
      if (!stagedItems
          .any((e) => e.uriOrPath == item.uriOrPath && e.name == item.name)) {
        stagedItems.add(item);
        if (item.kind == 'app' && item.packageName != null) {
          selectedAppPackages.add(item.packageName!);
        }
      }
    }
  }

  void removeStagedItem(String id) {
    final idx = stagedItems.indexWhere((item) => item.id == id);
    if (idx >= 0) {
      final removed = stagedItems.removeAt(idx);
      if (removed.kind == 'app' && removed.packageName != null) {
        selectedAppPackages.remove(removed.packageName);
      }
    }
  }

  void clearStagedItems() {
    stagedItems.clear();
    selectedAppPackages.clear();
  }

  Future<void> sendQueueToPeer(PeerDevice peer) async {
    if (stagedItems.isEmpty) {
      _showNotice('Select at least one file or app first', isError: true);
      return;
    }
    if (!peer.canSendDirectly) {
      _showNotice('Connect to ${peer.name} first so its IP is known', isError: true);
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
      selectedAppPackages.clear();
    } catch (e) {
      _showNotice('Failed to start transfer: $e', isError: true);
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

  Future<String> createInternetInvite() async {
    final info = deviceInfo.value;
    final code = internetCode.value.isNotEmpty
        ? internetCode.value
        : (info?.internetCode ?? 'BEAM01');
    return _internetService.createOfferInvite(
      selfCode: code,
      selfName: info?.name ?? 'BeamDrop',
    );
  }

  Future<String> acceptInternetInvite(String inviteCode) async {
    final info = deviceInfo.value;
    final code = internetCode.value.isNotEmpty
        ? internetCode.value
        : (info?.internetCode ?? 'BEAM02');
    return _internetService.acceptOfferInvite(
      inviteCode: inviteCode,
      selfCode: code,
      selfName: info?.name ?? 'BeamDrop',
    );
  }

  Future<void> completeInternetAnswer(String answerCode) async {
    await _internetService.completeOfferWithAnswer(answerCode);
  }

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
          final switchedFromInternet = entry.activeRoute != 'local';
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
          if (switchedFromInternet) {
            _showNotice('Switched ${updated.name} to Local Wi-Fi');
          }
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
            _showNotice('Switched ${entry.name} to Internet');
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
      if (_pendingRouteReeval) {
        _pendingRouteReeval = false;
        unawaited(_reevaluateAllRoutes());
      }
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
    if (!active.canSendDirectly) {
      _showNotice('Connect to ${active.name} first so its IP is known', isError: true);
      return;
    }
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
    } catch (e) {
      _showNotice('Failed to start transfer: $e', isError: true);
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
    } catch (e) {
      _showNotice('File picker failed: $e', isError: true);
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
    if (path == null || path.isEmpty) {
      _showNotice('File path is no longer available', isError: true);
      return;
    }
    final res = await _bridge.openFile(path: path, mimeType: record.mimeType);
    if (!res.ok) {
      _showNotice(res.error ?? 'Could not open file', isError: true);
    }
  }

  Future<void> clearHistory() async {
    await _bridge.clearHistory();
    history.clear();
    _showNotice('Transfer history cleared');
  }

  List<ChatMessage> messagesForPeer(String peerIp) =>
      chatMessagesByPeer[peerIp] ?? const [];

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
    _showNotice('File removed from chat');
  }

  Future<void> deleteTransfersForPeer(String peerIp) async {
    history.removeWhere((r) => r.peerIp == peerIp);
    await _bridge.deleteHistoryForPeer(peerIp);
    _showNotice('Shared files deleted');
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
    _showNotice('Removed connection to ${peer.name}');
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
    _showNotice('Group deleted');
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
    if (!anyDelivered) {
      _showNotice(lastError ?? 'No group members reachable', isError: true);
    }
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
    } catch (e) {
      _showNotice('File picker failed: $e', isError: true);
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
    if (!peer.canSendDirectly) {
      _showNotice(
        'Connect to ${peer.name} first so its IP is known',
        isError: true,
      );
      return;
    }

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
        _showNotice(res.error ?? 'Could not deliver message', isError: true);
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
        _showNotice('Chat error: $e', isError: true);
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

  void _showNotice(String message, {bool isError = false}) {
    // Snackbars intentionally disabled.
  }

  @override
  void onClose() {
    _routeMonitorTimer?.cancel();
    _routeMonitorTimer = null;
    for (final timer in _typingResetTimers.values) {
      timer.cancel();
    }
    _typingResetTimers.clear();
    unawaited(_internetService.disconnectAll());
    _eventSub?.cancel();
    super.onClose();
  }
}
