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

  Future<void> setActiveChatPeer(String? peerIp, {String? altPeerIp}) async {
    try {
      await _method.invokeMethod('setActiveChatPeer', {
        'peerIp': peerIp,
        'altPeerIp': ?altPeerIp,
      });
    } catch (_) {
      // Ignore on unsupported/mock channels
    }
  }

  Future<void> showChatNotification({
    required String peerIp,
    required String peerName,
    required int peerPort,
    required String text,
    required int timestampMs,
  }) async {
    try {
      await _method.invokeMethod('showChatNotification', {
        'peerIp': peerIp,
        'peerName': peerName,
        'peerPort': peerPort,
        'text': text,
        'timestampMs': timestampMs,
      });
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

  Future<void> pauseTransfer(String batchId) async {
    try {
      await _method.invokeMethod('pauseTransfer', {'batchId': batchId});
    } catch (_) {}
  }

  Future<void> resumeTransfer(String batchId) async {
    try {
      await _method.invokeMethod('resumeTransfer', {'batchId': batchId});
    } catch (_) {}
  }

  Future<String> setThemeMode(String mode) async {
    try {
      return (await _method.invokeMethod<String>('setThemeMode', {'mode': mode})) ??
          mode;
    } catch (_) {
      return mode;
    }
  }

  Future<bool> setIncludeSystemApps(bool include) async {
    try {
      return (await _method.invokeMethod<bool>(
            'setIncludeSystemApps',
            {'include': include},
          )) ??
          include;
    } catch (_) {
      return include;
    }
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

  Future<void> updateBackgroundStatus(
    String text, {
    bool keepAlive = false,
  }) async {
    try {
      await _method.invokeMethod('updateBackgroundStatus', {
        'text': text,
        'keepAlive': keepAlive,
      });
    } catch (_) {}
  }

  Future<List<TransferRecord>> getHistory() async {
    final raw = await _method.invokeListMethod<dynamic>('getHistory') ?? const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map(TransferRecord.fromMap)
        .toList();
  }

  Future<String?> regenerateInternetCode() async {
    try {
      return await _method.invokeMethod<String>('regenerateInternetCode');
    } catch (_) {
      return null;
    }
  }

  Future<({bool ok, Uint8List bytes, bool eof, int totalSize, String? error})>
      readShareItemChunk({
    required String uriOrPath,
    String? packageName,
    required int offset,
    int length = 16384,
  }) async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>(
      'readShareItemChunk',
      {
        'uriOrPath': uriOrPath,
        'packageName': packageName,
        'offset': offset,
        'length': length,
      },
    );
    return (
      ok: (map?['ok'] as bool?) ?? false,
      bytes: (map?['bytes'] as Uint8List?) ?? Uint8List(0),
      eof: (map?['eof'] as bool?) ?? true,
      totalSize: ((map?['totalSize'] as num?)?.toInt()) ?? -1,
      error: map?['error'] as String?,
    );
  }

  Future<String?> createWebRtcIncomingFile({
    required String name,
    required String mimeType,
  }) async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>(
      'createWebRtcIncomingFile',
      {'name': name, 'mimeType': mimeType},
    );
    if ((map?['ok'] as bool?) != true) return null;
    return map?['tempPath'] as String?;
  }

  Future<bool> appendTempFileBytes({
    required String tempPath,
    required Uint8List bytes,
  }) async {
    return (await _method.invokeMethod<bool>(
          'appendTempFileBytes',
          {'tempPath': tempPath, 'bytes': bytes},
        )) ??
        false;
  }

  Future<String?> commitWebRtcIncomingFile({
    required String tempPath,
    required String name,
    required String mimeType,
    required String peerName,
    required String peerIp,
    required String kind,
    required int size,
    required String batchId,
  }) async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>(
      'commitWebRtcIncomingFile',
      {
        'tempPath': tempPath,
        'name': name,
        'mimeType': mimeType,
        'peerName': peerName,
        'peerIp': peerIp,
        'kind': kind,
        'size': size,
        'batchId': batchId,
      },
    );
    return map?['savedPath'] as String?;
  }

  Future<void> recordExternalTransfer({
    required String batchId,
    required String direction,
    required String peerName,
    required String peerIp,
    required String name,
    required String kind,
    required int size,
    required String mimeType,
    String? savedPath,
    String status = 'completed',
  }) async {
    try {
      await _method.invokeMethod('recordExternalTransfer', {
        'batchId': batchId,
        'direction': direction,
        'peerName': peerName,
        'peerIp': peerIp,
        'name': name,
        'kind': kind,
        'size': size,
        'mimeType': mimeType,
        'savedPath': savedPath,
        'status': status,
      });
    } catch (_) {
      // Ignore on unsupported/mock channels
    }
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

  Future<NetworkState> getNetworkState() async {
    try {
      final map =
          await _method.invokeMapMethod<dynamic, dynamic>('getNetworkState');
      if (map != null) return NetworkState.fromMap(map);
    } catch (_) {
      // Fall back to default on unsupported/mock channels
    }
    return NetworkState.initial();
  }

  Future<bool> probeTcpPeer({
    required String ip,
    required int port,
    int timeoutMs = 1000,
  }) async {
    try {
      return (await _method.invokeMethod<bool>('probeTcpPeer', {
            'ip': ip,
            'port': port,
            'timeoutMs': timeoutMs,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<({bool ok, Map<dynamic, dynamic>? peer})> sendPeerInfo({
    required String targetIp,
    required int targetPort,
  }) async {
    try {
      final map = await _method.invokeMapMethod<dynamic, dynamic>(
        'sendPeerInfo',
        {'targetIp': targetIp, 'targetPort': targetPort},
      );
      return (
        ok: (map?['ok'] as bool?) ?? false,
        peer: map?['peer'] as Map<dynamic, dynamic>?,
      );
    } catch (_) {
      return (ok: false, peer: null);
    }
  }

  Future<String> getPairedPeersJson() async {
    try {
      return (await _method.invokeMethod<String>('getPairedPeers')) ?? '[]';
    } catch (_) {
      return '[]';
    }
  }

  Future<void> savePairedPeersJson(String json) async {
    try {
      await _method.invokeMethod('savePairedPeers', {'json': json});
    } catch (_) {
      // Ignore on unsupported/mock channels
    }
  }

  Future<String> getCustomChatListsJson() async {
    try {
      return (await _method.invokeMethod<String>('getCustomChatLists')) ?? '[]';
    } catch (_) {
      return '[]';
    }
  }

  Future<void> saveCustomChatListsJson(String json) async {
    try {
      await _method.invokeMethod('saveCustomChatLists', {'json': json});
    } catch (_) {
      // Ignore on unsupported/mock channels
    }
  }

  Future<Map<dynamic, dynamic>?> getStoredChats() async {
    try {
      return await _method.invokeMapMethod<dynamic, dynamic>('getStoredChats');
    } catch (_) {
      return null;
    }
  }

  Future<void> saveChatMessage(String threadKey, ChatMessage msg) async {
    try {
      await _method.invokeMethod('saveChatMessage', {
        'threadKey': threadKey,
        'message': msg.toMap(),
      });
    } catch (_) {}
  }

  Future<void> updateChatStatus(
    String id,
    String status, {
    String? error,
  }) async {
    try {
      await _method.invokeMethod('updateChatStatus', {
        'id': id,
        'status': status,
        'error': error,
      });
    } catch (_) {}
  }

  Future<void> markChatMessagesRead(List<String> ids) async {
    if (ids.isEmpty) return;
    try {
      await _method.invokeMethod('markChatMessagesRead', {'ids': ids});
    } catch (_) {}
  }

  Future<void> deleteChatMessage(String id) async {
    try {
      await _method.invokeMethod('deleteChatMessage', {'id': id});
    } catch (_) {}
  }

  Future<void> clearChatThread(String threadKey) async {
    try {
      await _method.invokeMethod('clearChatThread', {'threadKey': threadKey});
    } catch (_) {}
  }

  Future<void> saveChatGroup(GroupChat group) async {
    try {
      await _method.invokeMethod('saveChatGroup', {'group': group.toMap()});
    } catch (_) {}
  }

  Future<void> deleteChatGroup(String id) async {
    try {
      await _method.invokeMethod('deleteChatGroup', {'id': id});
    } catch (_) {}
  }

  Future<void> setChatUnread(String threadKey, int count) async {
    try {
      await _method.invokeMethod('setChatUnread', {
        'threadKey': threadKey,
        'count': count,
      });
    } catch (_) {}
  }

  Future<bool> sendCallSignal({
    required String targetIp,
    required int targetPort,
    required String signalJson,
  }) async {
    try {
      final res = await _method.invokeMethod<bool>('sendCallSignal', {
        'targetIp': targetIp,
        'targetPort': targetPort,
        'signalJson': signalJson,
      });
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestCallPermissions({required bool video}) async {
    try {
      final res = await _method.invokeMethod<bool>(
        'requestCallPermissions',
        {'video': video},
      );
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> showCallNotification({
    required String peerIp,
    required String peerName,
    required int peerPort,
    required bool isVideo,
  }) async {
    try {
      await _method.invokeMethod('showCallNotification', {
        'peerIp': peerIp,
        'peerName': peerName,
        'peerPort': peerPort,
        'isVideo': isVideo,
      });
    } catch (_) {}
  }

  Future<void> cancelCallNotification() async {
    try {
      await _method.invokeMethod('cancelCallNotification');
    } catch (_) {}
  }

  Future<bool> enableWebRtcHotspotMode() async {
    try {
      return (await _method.invokeMethod<bool>('enableWebRtcHotspotMode')) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
