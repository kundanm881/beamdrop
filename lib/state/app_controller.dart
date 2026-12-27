import 'dart:async';
import 'dart:typed_data';

import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart' show Color, Colors, ThemeMode;

import '../models/models.dart';
import '../screens/chat_screen.dart';
import '../services/native_bridge.dart';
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
      ]);

      final info = results[0] as DeviceInfo;
      deviceInfo.value = info;
      autoAccept.value = info.autoAccept;
      backgroundEnabled.value = info.backgroundEnabled;
      backgroundServiceRunning.value = info.backgroundServiceRunning;
      permissions.value = results[1] as PermissionState;
      peers.assignAll(results[2] as List<PeerDevice>);
      history.assignAll(results[3] as List<TransferRecord>);
      wifiDirect.value = results[4] as WifiDirectState;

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
        activeTransfers[progress.batchId] = progress;
        if (progress.status == 'completed') {
          _showNotice(
            progress.direction == 'send'
                ? 'Sent to ${progress.peerName}'
                : 'Received from ${progress.peerName}',
          );
        } else if (progress.status == 'failed') {
          _showNotice(progress.error ?? 'Transfer failed', isError: true);
        } else if (progress.status == 'declined') {
          _showNotice('${progress.peerName} declined the transfer', isError: true);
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
          _markMessagesRead(peerIp, ids);
        }
        break;

      case 'chatTyping':
        final peerIp = (event.data['peerIp'] as String?)?.trim() ?? '';
        final peerName = (event.data['peerName'] as String?) ?? peerIp;
        final peerPort = ((event.data['peerPort'] as num?)?.toInt()) ?? 45454;
        final isTyping = (event.data['isTyping'] as bool?) ?? false;
        if (peerIp.isNotEmpty) {
          _rememberChatPeer(peerIp, peerName, peerPort);
          _setPeerTyping(peerIp, isTyping);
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
      deviceInfo.value = await _bridge.getDeviceInfo();
      permissions.value = await _bridge.getPermissions();
    } catch (_) {
      // Ignore transient lookup errors
    }
  }

  Future<void> updateDeviceName(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    try {
      deviceInfo.value = await _bridge.setDeviceName(trimmed);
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
      deviceInfo.value = await _bridge.updateProfile(
        name: trimmedName,
        bio: bio.trim(),
        avatar: avatar,
        color: color,
      );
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
      _showNotice('Sending ${itemsToSend.length} item(s) to ${peer.name}');
    } catch (e) {
      _showNotice('Failed to start transfer: $e', isError: true);
    }
  }

  Future<void> sendFilesDirectlyToPeer(
    PeerDevice peer,
    List<ShareItem> items,
  ) async {
    if (items.isEmpty) return;
    if (!peer.canSendDirectly) {
      _showNotice('Connect to ${peer.name} first so its IP is known', isError: true);
      return;
    }
    try {
      await _bridge.sendItems(
        targetIp: peer.ip,
        targetPort: peer.port,
        targetName: peer.name,
        items: items,
      );
      _showNotice('Sending ${items.length} item(s) to ${peer.name}');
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

  Future<void> cancelTransfer(String batchId) async {
    await _bridge.cancelTransfer(batchId);
  }

  void dismissFinishedTransfer(String batchId) {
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
    final items = <ChatTimelineItem>[];
    for (final msg in chatMessagesByPeer[peerIp] ?? const <ChatMessage>[]) {
      items.add(ChatTimelineItem.message(msg));
    }
    for (final record in history) {
      if (record.peerIp == peerIp) {
        items.add(ChatTimelineItem.transfer(record));
      }
    }
    items.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final active in activeTransfers.values) {
      if (!active.isFinished && active.peerIp == peerIp) {
        items.add(ChatTimelineItem.active(active, nowMs));
      }
    }
    return items;
  }

  /// Returns the latest activity timestamp and preview text for a peer thread
  /// (combining both text messages and file/app transfers).
  ({int timestampMs, String preview, ChatMessage? lastMessage, bool isTransfer})
      lastActivityForPeer(String peerIp) {
    final msgs = chatMessagesByPeer[peerIp];
    final lastMsg = (msgs != null && msgs.isNotEmpty) ? msgs.last : null;
    TransferRecord? lastRec;
    for (final r in history) {
      if (r.peerIp == peerIp) {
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
    for (final p in peers) {
      if (p.canSendDirectly && !_hiddenPeerIps.contains(p.ip)) {
        merged[p.ip] = p;
      }
    }
    for (final entry in chatPeersByIp.entries) {
      if (!_hiddenPeerIps.contains(entry.key)) {
        merged.putIfAbsent(entry.key, () => entry.value);
      }
    }
    for (final ip in chatMessagesByPeer.keys) {
      if (ip.startsWith('group:') || _hiddenPeerIps.contains(ip)) continue;
      final msgs = chatMessagesByPeer[ip];
      if (msgs != null && msgs.isNotEmpty) {
        merged.putIfAbsent(
          ip,
          () => PeerDevice(
            id: 'chat_$ip',
            name: msgs.last.peerName,
            ip: ip,
            port: msgs.last.peerPort,
            transport: 'lan',
            status: 'connected',
          ),
        );
      }
    }
    for (final r in history) {
      if (r.peerIp.isNotEmpty &&
          r.peerIp != '0.0.0.0' &&
          !_hiddenPeerIps.contains(r.peerIp)) {
        merged.putIfAbsent(
          r.peerIp,
          () => PeerDevice(
            id: 'chat_${r.peerIp}',
            name: r.peerName,
            ip: r.peerIp,
            port: 45454,
            transport: 'lan',
            status: 'connected',
          ),
        );
      }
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
    final live = peers.firstWhereOrNull((p) => p.ip == ip);
    if (live != null) return live;
    final cached = chatPeersByIp[ip];
    if (cached != null) return cached;
    return PeerDevice(
      id: 'chat_$ip',
      name: fallbackName.isEmpty ? ip : fallbackName,
      ip: ip,
      port: fallbackPort,
      transport: 'lan',
      status: 'connected',
    );
  }

  void _rememberChatPeer(String ip, String name, int port) {
    chatPeersByIp[ip] = PeerDevice(
      id: 'chat_$ip',
      name: name.isEmpty ? ip : name,
      ip: ip,
      port: port > 0 ? port : 45454,
      transport: 'lan',
      status: 'connected',
    );
  }

  void _ingestIncomingChatMessage(Map<dynamic, dynamic> raw) {
    final msg = ChatMessage.fromMap(raw);
    if (msg.peerIp.isEmpty || msg.text.trim().isEmpty) return;
    _hiddenPeerIps.remove(msg.peerIp);
    _rememberChatPeer(msg.peerIp, msg.peerName, msg.peerPort);
    _setPeerTyping(msg.peerIp, false);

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
      groupsById[gid] = GroupChat(
        id: gid,
        name: msg.groupName ?? existingGroup?.name ?? 'Group Chat',
        members: memberMap.values.toList(),
        createdAtMs: existingGroup?.createdAtMs ?? msg.timestampMs,
      );
      groupsById.refresh();

      final existing = List<ChatMessage>.from(
        chatMessagesByPeer[gKey] ?? const [],
      );
      if (existing.any((m) => m.id == msg.id)) return;
      existing.add(msg);
      chatMessagesByPeer[gKey] = existing;
      chatMessagesByPeer.refresh();

      if (activeChatPeerIp.value != gKey) {
        chatUnreadByPeer[gKey] = (chatUnreadByPeer[gKey] ?? 0) + 1;
        chatUnreadByPeer.refresh();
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

    if (activeChatPeerIp.value == msg.peerIp) {
      unawaited(
        _sendReadReceiptsFor(
          resolveChatPeer(msg.peerIp, msg.peerName, msg.peerPort),
          [msg.id],
        ),
      );
    } else {
      chatUnreadByPeer[msg.peerIp] = (chatUnreadByPeer[msg.peerIp] ?? 0) + 1;
      chatUnreadByPeer.refresh();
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
    var changed = false;
    final updated = existing.map((m) {
      if (m.isSent && m.status != 'read' && messageIds.contains(m.id)) {
        changed = true;
        return m.copyWith(status: 'read', error: null);
      }
      return m;
    }).toList();
    if (changed) {
      chatMessagesByPeer[peerIp] = updated;
      chatMessagesByPeer.refresh();
    }
  }

  Future<void> _sendReadReceiptsFor(
    PeerDevice peer,
    List<String> messageIds,
  ) async {
    final fresh = messageIds.where((id) => _sentReadIds.add(id)).toList();
    if (fresh.isEmpty || !peer.canSendDirectly) return;
    final ok = await _bridge.sendChatRead(
      targetIp: peer.ip,
      targetPort: peer.port,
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
    _rememberChatPeer(peer.ip, peer.name, peer.port);
    activeChatPeerIp.value = peer.ip;
    unawaited(_bridge.setActiveChatPeer(peer.ip));
    if (chatUnreadByPeer.containsKey(peer.ip)) {
      chatUnreadByPeer.remove(peer.ip);
      chatUnreadByPeer.refresh();
    }
    final unreadIncomingIds = (chatMessagesByPeer[peer.ip] ?? const [])
        .where((m) => !m.isSent && !_sentReadIds.contains(m.id))
        .map((m) => m.id)
        .toList();
    if (unreadIncomingIds.isNotEmpty) {
      unawaited(_sendReadReceiptsFor(peer, unreadIncomingIds));
    }
  }

  void closeChat(String peerIp) {
    if (activeChatPeerIp.value == peerIp) {
      activeChatPeerIp.value = null;
      unawaited(_bridge.setActiveChatPeer(null));
    }
  }

  Future<void> setChatTyping(PeerDevice peer, bool isTyping) async {
    if (!peer.canSendDirectly) return;
    await _bridge.sendChatTyping(
      targetIp: peer.ip,
      targetPort: peer.port,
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
    _hiddenPeerIps.add(peer.ip);
    chatPeersByIp.remove(peer.ip);
    chatUnreadByPeer.remove(peer.ip);
    typingByPeer.remove(peer.ip);
    chatPeersByIp.refresh();
    chatUnreadByPeer.refresh();
    typingByPeer.refresh();
    if (peer.transport == 'manual') {
      await removeManualPeer(peer.id);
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
    return group;
  }

  void openGroupChat(GroupChat group) {
    final key = group.threadKey;
    activeChatPeerIp.value = key;
    unawaited(_bridge.setActiveChatPeer(key));
    if (chatUnreadByPeer.containsKey(key)) {
      chatUnreadByPeer.remove(key);
      chatUnreadByPeer.refresh();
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
        final res = await _bridge.sendChatMessage(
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
    _showNotice('Sending ${items.length} item(s) to ${group.name}');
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

  Future<void> _deliverChatMessage(PeerDevice peer, ChatMessage msg) async {
    try {
      final res = await _bridge.sendChatMessage(
        targetIp: peer.ip,
        targetPort: peer.port,
        messageId: msg.id,
        text: msg.text,
      );
      if (res.ok) {
        final nextStatus = res.status == 'received' ? 'received' : 'sent';
        final current = (chatMessagesByPeer[peer.ip] ?? const [])
            .firstWhereOrNull((m) => m.id == msg.id);
        if (current?.status != 'read') {
          _updateChatMessage(
            peer.ip,
            msg.copyWith(status: nextStatus, error: null),
          );
        }
      } else {
        _updateChatMessage(
          peer.ip,
          msg.copyWith(
            status: 'failed',
            error: res.error ?? 'Failed to send message',
          ),
        );
        _showNotice(res.error ?? 'Could not deliver message', isError: true);
      }
    } catch (e) {
      _updateChatMessage(
        peer.ip,
        msg.copyWith(status: 'failed', error: '$e'),
      );
      _showNotice('Chat error: $e', isError: true);
    }
  }

  void _appendChatMessage(ChatMessage msg) {
    final list = List<ChatMessage>.from(
      chatMessagesByPeer[msg.peerIp] ?? const [],
    );
    list.add(msg);
    chatMessagesByPeer[msg.peerIp] = list;
    chatMessagesByPeer.refresh();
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
  }

  void _showNotice(String message, {bool isError = false}) {
    if (Get.overlayContext == null) return;
    Get.snackbar(
      isError ? 'Notice' : 'BeamDrop',
      message,
      snackPosition: SnackPosition.BOTTOM,
      duration: const Duration(seconds: 3),
      backgroundColor: isError ? const Color(0xFFB91C1C) : null,
      colorText: isError ? Colors.white : null,
    );
  }

  @override
  void onClose() {
    for (final timer in _typingResetTimers.values) {
      timer.cancel();
    }
    _typingResetTimers.clear();
    _eventSub?.cancel();
    super.onClose();
  }
}
