import 'package:flutter/services.dart';

import '../models/models.dart';

class NativeEvent {
  const NativeEvent({required this.type, required this.data});

  final String type;
  final Map<dynamic, dynamic> data;
}

class NativeBridge {
  NativeBridge._();

  static final NativeBridge instance = NativeBridge._();

  static const MethodChannel _method = MethodChannel('com.beamdrop.share/native');
  static const EventChannel _events = EventChannel('com.beamdrop.share/events');

  Stream<NativeEvent>? _eventStream;

  Stream<NativeEvent> get events {
    _eventStream ??= _events.receiveBroadcastStream().map((raw) {
      if (raw is Map) {
        final type = (raw['type'] as String?) ?? 'unknown';
        final data = (raw['data'] as Map<dynamic, dynamic>?) ?? const {};
        return NativeEvent(type: type, data: data);
      }
      return const NativeEvent(type: 'unknown', data: {});
    });
    return _eventStream!;
  }

  Future<DeviceInfo> getDeviceInfo() async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>('getDeviceInfo');
    return DeviceInfo.fromMap(map ?? const {});
  }

  Future<DeviceInfo> setDeviceName(String name) async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>(
      'setDeviceName',
      {'name': name},
    );
    return DeviceInfo.fromMap(map ?? const {});
  }

  Future<DeviceInfo> updateProfile({
    required String name,
    required String bio,
    required String avatar,
    required int color,
  }) async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>(
      'updateProfile',
      {
        'name': name,
        'bio': bio,
        'avatar': avatar,
        'color': color,
      },
    );
    return DeviceInfo.fromMap(map ?? const {});
  }

  Future<PermissionState> getPermissions() async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>('getPermissions');
    return PermissionState.fromMap(map ?? const {});
  }

  Future<PermissionState> requestPermissions() async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>('requestPermissions');
    return PermissionState.fromMap(map ?? const {});
  }

  Future<void> openInstallPermissionSettings() async {
    await _method.invokeMethod('openInstallPermissionSettings');
  }

  Future<void> openAppSettings() async {
    await _method.invokeMethod('openAppSettings');
  }

  Future<void> startDiscovery({String mode = 'all'}) async {
    await _method.invokeMethod('startDiscovery', {'mode': mode});
  }

  Future<void> stopDiscovery() async {
    await _method.invokeMethod('stopDiscovery');
  }

  Future<List<PeerDevice>> getPeers() async {
    final raw = await _method.invokeListMethod<dynamic>('getPeers') ?? const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map(PeerDevice.fromMap)
        .toList();
  }

  Future<WifiDirectState> getWifiDirectState() async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>('getWifiDirectState');
    return WifiDirectState.fromMap(map ?? const {});
  }

  Future<({bool ok, String? error})> connectWifiDirect(String deviceAddress) async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>(
      'connectWifiDirect',
      {'deviceAddress': deviceAddress},
    );
    return (
      ok: (map?['ok'] as bool?) ?? false,
      error: map?['error'] as String?,
    );
  }

  Future<({bool ok, String? error})> createWifiDirectGroup() async {
    final map = await _method
        .invokeMapMethod<dynamic, dynamic>('createWifiDirectGroup');
    return (
      ok: (map?['ok'] as bool?) ?? false,
      error: map?['error'] as String?,
    );
  }

  Future<bool> disconnectWifiDirect() async {
    return (await _method.invokeMethod<bool>('disconnectWifiDirect')) ?? false;
  }

  Future<PeerDevice> addManualPeer({
    required String name,
    required String ip,
    required int port,
  }) async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>(
      'addManualPeer',
      {'name': name, 'ip': ip, 'port': port},
    );
    return PeerDevice.fromMap(map ?? const {});
  }

  Future<void> removeManualPeer(String id) async {
    await _method.invokeMethod('removeManualPeer', {'id': id});
  }

  Future<List<InstalledApp>> getInstalledApps({
    bool includeSystem = false,
    bool forceRefresh = false,
  }) async {
    final raw = await _method.invokeListMethod<dynamic>(
          'getInstalledApps',
          {
            'includeSystem': includeSystem,
            'forceRefresh': forceRefresh,
          },
        ) ??
        const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map(InstalledApp.fromMap)
        .toList();
  }

  Future<Uint8List?> getAppIconBytes(String packageName) async {
    return _method.invokeMethod<Uint8List>(
      'getAppIcon',
      {'packageName': packageName},
    );
  }

  Future<Uint8List?> getMediaThumbnail({
    required String path,
    required String mimeType,
    required String name,
    int maxSize = 512,
  }) async {
    try {
      return await _method.invokeMethod<Uint8List>(
        'getMediaThumbnail',
        {
          'path': path,
          'mimeType': mimeType,
          'name': name,
          'maxSize': maxSize,
        },
      );
    } catch (_) {
      return null;
    }
  }

  Future<List<ShareItem>> pickFiles({
    String mimeType = '*/*',
    bool multiple = true,
    List<String>? extraMimeTypes,
  }) async {
    final raw = await _method.invokeListMethod<dynamic>(
          'pickFiles',
          {
            'mimeType': mimeType,
            'multiple': multiple,
            'extraMimeTypes': ?extraMimeTypes,
          },
        ) ??
        const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map(ShareItem.fromMap)
        .toList();
  }

  Future<String> sendItems({
    required String targetIp,
    required int targetPort,
    required String targetName,
    required List<ShareItem> items,
  }) async {
    final batchId = await _method.invokeMethod<String>('sendItems', {
      'targetIp': targetIp,
      'targetPort': targetPort,
      'targetName': targetName,
      'items': items.map((e) => e.toMap()).toList(),
    });
    return batchId ?? '';
  }

  Future<({bool ok, String status, String? error})> sendChatMessage({
    required String targetIp,
    required int targetPort,
    required String messageId,
    required String text,
    String? groupId,
    String? groupName,
    List<GroupMember>? groupMembers,
  }) async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>(
      'sendChatMessage',
      {
        'targetIp': targetIp,
        'targetPort': targetPort,
        'messageId': messageId,
        'text': text,
        'groupId': ?groupId,
        'groupName': ?groupName,
        if (groupMembers != null && groupMembers.isNotEmpty)
          'groupMembers': groupMembers.map((m) => m.toMap()).toList(),
      },
    );
    return (
      ok: (map?['ok'] as bool?) ?? false,
      status: (map?['status'] as String?) ?? 'sent',
      error: map?['error'] as String?,
    );
  }

  Future<bool> sendChatRead({
    required String targetIp,
    required int targetPort,
    required List<String> messageIds,
  }) async {
    try {
      return (await _method.invokeMethod<bool>('sendChatRead', {
            'targetIp': targetIp,
            'targetPort': targetPort,
            'messageIds': messageIds,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> sendChatTyping({
    required String targetIp,
    required int targetPort,
    required bool isTyping,
  }) async {
    try {
      return (await _method.invokeMethod<bool>('sendChatTyping', {
            'targetIp': targetIp,
            'targetPort': targetPort,
            'isTyping': isTyping,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> setActiveChatPeer(String? peerIp) async {
    try {
      await _method.invokeMethod('setActiveChatPeer', {'peerIp': peerIp});
    } catch (_) {
      // Ignore on unsupported/mock channels
    }
  }

  Future<Map<dynamic, dynamic>?> consumePendingOpenChat() async {
    try {
      return await _method.invokeMapMethod<dynamic, dynamic>(
        'consumePendingOpenChat',
      );
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<dynamic, dynamic>>> consumePendingChatMessages() async {
    try {
      final raw = await _method.invokeListMethod<dynamic>(
            'consumePendingChatMessages',
          ) ??
          const [];
      return raw.whereType<Map<dynamic, dynamic>>().toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> respondToIncoming(String batchId, bool accepted) async {
    await _method.invokeMethod('respondToIncoming', {
      'batchId': batchId,
      'accepted': accepted,
    });
  }

  Future<void> cancelTransfer(String batchId) async {
    await _method.invokeMethod('cancelTransfer', {'batchId': batchId});
  }

  Future<bool> setAutoAccept(bool enabled) async {
    return (await _method.invokeMethod<bool>('setAutoAccept', {'enabled': enabled})) ??
        enabled;
  }

  Future<({bool enabled, bool running})> setBackgroundService(bool enabled) async {
    try {
      final map = await _method.invokeMapMethod<dynamic, dynamic>(
        'setBackgroundService',
        {'enabled': enabled},
      );
      return (
        enabled: (map?['enabled'] as bool?) ?? enabled,
        running: (map?['running'] as bool?) ?? enabled,
      );
    } catch (_) {
      return (enabled: enabled, running: false);
    }
  }

  Future<List<TransferRecord>> getHistory() async {
    final raw = await _method.invokeListMethod<dynamic>('getHistory') ?? const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map(TransferRecord.fromMap)
        .toList();
  }

  Future<void> clearHistory() async {
    await _method.invokeMethod('clearHistory');
  }

  Future<void> deleteHistoryRecord(String id) async {
    try {
      await _method.invokeMethod('deleteHistoryRecord', {'id': id});
    } catch (_) {
      // Ignore on unsupported/mock channels
    }
  }

  Future<void> deleteHistoryForPeer(String peerIp) async {
    try {
      await _method.invokeMethod('deleteHistoryForPeer', {'peerIp': peerIp});
    } catch (_) {
      // Ignore on unsupported/mock channels
    }
  }

  Future<({bool ok, String? error})> openFile({
    required String path,
    required String mimeType,
  }) async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>(
      'openFile',
      {'path': path, 'mimeType': mimeType},
    );
    return (
      ok: (map?['ok'] as bool?) ?? false,
      error: map?['error'] as String?,
    );
  }

  Future<List<ShareItem>> consumePendingSharedItems() async {
    final raw =
        await _method.invokeListMethod<dynamic>('consumePendingSharedItems') ??
            const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map(ShareItem.fromMap)
        .toList();
  }
}
