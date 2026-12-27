import 'dart:async';
import 'dart:typed_data';

import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart' show Color, Colors, ThemeMode;

import '../models/models.dart';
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

  final discoveryMode = 'all'.obs; // 'all', 'lan', 'wifi_direct'
  final lanDiscovering = false.obs;
  final p2pDiscovering = false.obs;
  final serverRunning = true.obs;
  final autoAccept = false.obs;
  final themeMode = ThemeMode.system.obs;

  final currentTabIndex = 0.obs;

  final peers = <PeerDevice>[].obs;
  final installedApps = <InstalledApp>[].obs;
  final loadingApps = false.obs;
  final includeSystemApps = false.obs;
  bool _appsLoadedOnce = false;

  // Per-package reactive icon slots so resolving an icon ONLY rebuilds that 42×42 tile.
  final Map<String, Rxn<Uint8List>> _iconObservables = {};
  final Set<String> _fetchingIcons = {};

  final stagedItems = <ShareItem>[].obs;
  final selectedAppPackages = <String>{}.obs;
  final activeTransfers = <String, TransferProgress>{}.obs;
  final history = <TransferRecord>[].obs;
  final incomingQueue = <IncomingRequest>[].obs;

  String? _shownIncomingBatchId;

  List<PeerDevice> get filteredPeers {
    final mode = discoveryMode.value;
    if (mode == 'all') return peers;
    if (mode == 'lan') {
      return peers
          .where((p) => p.transport == 'lan' || p.transport == 'manual')
          .toList();
    }
    return peers.where((p) => p.transport == 'wifi_direct').toList();
  }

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
      permissions.value = results[1] as PermissionState;
      peers.assignAll(results[2] as List<PeerDevice>);
      history.assignAll(results[3] as List<TransferRecord>);
      wifiDirect.value = results[4] as WifiDirectState;

      final shared = results[5] as List<ShareItem>;
      if (shared.isNotEmpty) {
        addStagedItems(shared);
        currentTabIndex.value = 1;
        _showNotice('${shared.length} shared item(s) ready to send');
      }

      if (!permissions.value.allCoreGranted) {
        permissions.value = await _bridge.requestPermissions();
      }
      await startDiscovery(mode: discoveryMode.value);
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
        final p2pErr = event.data['p2pError'] as String?;
        if (err != null) _showNotice(err, isError: true);
        if (p2pErr != null && discoveryMode.value == 'wifi_direct') {
          _showNotice(p2pErr, isError: true);
        }
        break;

      case 'wifiDirectState':
        wifiDirect.value = WifiDirectState.fromMap(event.data);
        break;

      case 'serverState':
        serverRunning.value =
            (event.data['running'] as bool?) ?? serverRunning.value;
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
          setTab(1);
          _showNotice('${items.length} file(s) added from share sheet');
        }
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
    // Lazily load installed apps only when the user actually visits the Send tab.
    if (index == 1 && !_appsLoadedOnce && !loadingApps.value) {
      unawaited(loadInstalledApps());
    }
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

  Future<void> setAutoAccept(bool value) async {
    try {
      autoAccept.value = await _bridge.setAutoAccept(value);
    } catch (e) {
      _showNotice('Could not update auto-accept: $e', isError: true);
    }
  }

  Future<void> requestPermissions() async {
    try {
      permissions.value = await _bridge.requestPermissions();
      if (permissions.value.allCoreGranted) {
        await startDiscovery(mode: discoveryMode.value);
        _showNotice('Permissions granted');
      }
    } catch (e) {
      _showNotice('Permission request failed: $e', isError: true);
    }
  }

  Future<void> openInstallSettings() => _bridge.openInstallPermissionSettings();
  Future<void> openAppSettings() => _bridge.openAppSettings();

  Future<void> setDiscoveryMode(String mode) async {
    discoveryMode.value = mode;
    await startDiscovery(mode: mode);
  }

  Future<void> startDiscovery({String? mode}) async {
    final targetMode = mode ?? discoveryMode.value;
    try {
      await _bridge.startDiscovery(mode: targetMode);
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
      currentTabIndex.value = 2; // Jump to Transfers view
      _showNotice('Sending ${itemsToSend.length} item(s) to ${peer.name}');
    } catch (e) {
      _showNotice('Failed to start transfer: $e', isError: true);
    }
  }

  Future<void> respondToIncoming(String batchId, bool accepted) async {
    incomingQueue.removeWhere((r) => r.batchId == batchId);
    await _bridge.respondToIncoming(batchId, accepted);
    if (accepted) {
      currentTabIndex.value = 2;
    }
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
    _eventSub?.cancel();
    super.onClose();
  }
}
