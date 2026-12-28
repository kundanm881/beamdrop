import 'dart:async';

import 'package:flutter/services.dart';

import '../models/models.dart';

class NativeEvent {
  const NativeEvent({required this.type, required this.data});

  final String type;
  final Map<dynamic, dynamic> data;
}

/// Thin MethodChannel/EventChannel bridge to the Kotlin BeamDrop engine.
/// All networking, persistence, discovery, and file/media processing live in Kotlin.
class NativeBridge {
  NativeBridge._();

  static final NativeBridge instance = NativeBridge._();

  static const MethodChannel _method =
      MethodChannel('com.beamdrop.share/native');
  static const EventChannel _events =
      EventChannel('com.beamdrop.share/events');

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
      {'name': name, 'bio': bio, 'avatar': avatar, 'color': color},
    );
    return DeviceInfo.fromMap(map ?? const {});
  }

  Future<PermissionState> getPermissions() async {
    final map =
        await _method.invokeMapMethod<dynamic, dynamic>('getPermissions');
    return PermissionState.fromMap(map ?? const {});
  }

  Future<PermissionState> requestPermissions() async {
    final map =
        await _method.invokeMapMethod<dynamic, dynamic>('requestPermissions');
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
    final map =
        await _method.invokeMapMethod<dynamic, dynamic>('getWifiDirectState');
    return WifiDirectState.fromMap(map ?? const {});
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
    return PeerDevice.fromMap(map ?? {'name': name, 'ip': ip, 'port': port});
  }

  Future<void> removeManualPeer(String id) async {
    await _method.invokeMethod('removeManualPeer', {'id': id});
  }

  Future<({bool ok, String? error})> connectWifiDirect(
    String deviceAddress,
  ) async {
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
    final map = await _method.invokeMapMethod<dynamic, dynamic>(
      'createWifiDirectGroup',
    );
    return (
      ok: (map?['ok'] as bool?) ?? false,
      error: map?['error'] as String?,
    );
  }

  Future<bool> disconnectWifiDirect() async {
    return (await _method.invokeMethod<bool>('disconnectWifiDirect')) ?? false;
  }

  Future<({bool ok, PeerDevice? peer, String? transport, bool pending, String? error})>
      connectByDeviceId({
    required String deviceId,
    String? name,
  }) async {
    try {
      final map = await _method.invokeMapMethod<dynamic, dynamic>(
        'connectByDeviceId',
        {'deviceId': deviceId, 'name': name},
      );
      final rawPeer = map?['peer'];
      return (
        ok: (map?['ok'] as bool?) ?? false,
        peer: rawPeer is Map ? PeerDevice.fromMap(rawPeer) : null,
        transport: map?['transport'] as String?,
        pending: (map?['pending'] as bool?) ?? false,
        error: map?['error'] as String?,
      );
    } catch (e) {
      return (
        ok: false,
        peer: null,
        transport: null,
        pending: false,
        error: '$e',
      );
    }
  }

  Future<({bool ok, String? peerId, String? status, String? transport, String? error})>
      sendChatMessage({
    required String peerId,
    required String targetIp,
    required int targetPort,
    required String peerName,
    required String messageId,
    required String text,
    String transport = 'lan',
  }) async {
    final map = await _method.invokeMapMethod<dynamic, dynamic>(
      'sendChatMessage',
      {
        'peerId': peerId,
        'targetIp': targetIp,
        'targetPort': targetPort,
        'peerName': peerName,
        'messageId': messageId,
        'text': text,
        'transport': transport,
      },
    );
    return (
      ok: (map?['ok'] as bool?) ?? false,
      peerId: map?['peerId'] as String?,
      status: map?['status'] as String?,
      transport: map?['transport'] as String?,
      error: map?['error'] as String?,
    );
  }

  Future<bool> sendChatRead({
    String peerId = '',
    required String targetIp,
    required int targetPort,
    required List<String> messageIds,
  }) async {
    try {
      return (await _method.invokeMethod<bool>(
            'sendChatRead',
            {
              'peerId': peerId,
              'targetIp': targetIp,
              'targetPort': targetPort,
              'messageIds': messageIds,
            },
          )) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> sendChatTyping({
    String peerId = '',
    required String targetIp,
    required int targetPort,
    required bool isTyping,
  }) async {
    try {
      return (await _method.invokeMethod<bool>(
            'sendChatTyping',
            {
              'peerId': peerId,
              'targetIp': targetIp,
              'targetPort': targetPort,
              'isTyping': isTyping,
            },
          )) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<Map<dynamic, dynamic>?> sendPeerInfo({
    required String targetIp,
    required int targetPort,
  }) async {
    try {
      final res = await _method.invokeMapMethod<dynamic, dynamic>(
        'sendPeerInfo',
        {'targetIp': targetIp, 'targetPort': targetPort},
      );
      if (res?['ok'] == true && res?['peer'] is Map) {
        return res!['peer'] as Map<dynamic, dynamic>;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> setActiveChatPeer(String? peerId) async {
    try {
      await _method.invokeMethod('setActiveChatPeer', {'peerId': peerId});
    } catch (_) {}
  }

  Future<List<Map<dynamic, dynamic>>> consumePendingChatMessages() async {
    try {
      final raw = await _method
              .invokeListMethod<dynamic>('consumePendingChatMessages') ??
          const [];
      return raw.whereType<Map<dynamic, dynamic>>().toList();
    } catch (_) {
      return const [];
    }
  }

  Future<Map<dynamic, dynamic>?> consumePendingOpenChat() async {
    try {
      return await _method
          .invokeMapMethod<dynamic, dynamic>('consumePendingOpenChat');
    } catch (_) {
      return null;
    }
  }

  Future<List<InstalledApp>> getInstalledApps({
    bool includeSystem = false,
    bool forceRefresh = false,
  }) async {
    final raw = await _method.invokeListMethod<dynamic>(
          'getInstalledApps',
          {'includeSystem': includeSystem, 'forceRefresh': forceRefresh},
        ) ??
        const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map(InstalledApp.fromMap)
        .toList();
  }

  Future<Uint8List?> getAppIcon(String packageName) async {
    try {
      return await _method.invokeMethod<Uint8List>(
        'getAppIcon',
        {'packageName': packageName},
      );
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> getFileThumbnail({
    required String path,
    required String mimeType,
    required String name,
    int maxSize = 480,
  }) async {
    try {
      return await _method.invokeMethod<Uint8List>(
        'getFileThumbnail',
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
            if (extraMimeTypes != null && extraMimeTypes.isNotEmpty)
              'extraMimeTypes': extraMimeTypes,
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
    final batchId = await _method.invokeMethod<String>(
      'sendItems',
      {
        'targetIp': targetIp,
        'targetPort': targetPort,
        'targetName': targetName,
        'items': items.map((e) => e.toMap()).toList(),
      },
    );
    return batchId ?? '';
  }

  Future<void> respondIncomingTransfer({
    required String batchId,
    required bool accept,
  }) async {
    await _method.invokeMethod(
      'respondIncomingTransfer',
      {'batchId': batchId, 'accept': accept},
    );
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
      return (await _method.invokeMethod<String>(
            'setThemeMode',
            {'mode': mode},
          )) ??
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

  Future<({bool enabled, bool running})> setBackgroundService(
    bool enabled,
  ) async {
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
    final raw =
        await _method.invokeListMethod<dynamic>('getHistory') ?? const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map(TransferRecord.fromMap)
        .toList();
  }

  Future<void> deleteHistoryRecord(String id) async {
    try {
      await _method.invokeMethod('deleteHistoryRecord', {'id': id});
    } catch (_) {}
  }

  Future<void> deleteHistoryForPeer(String peerIp) async {
    try {
      await _method.invokeMethod('deleteHistoryForPeer', {'peerIp': peerIp});
    } catch (_) {}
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
    final raw = await _method
            .invokeListMethod<dynamic>('consumePendingSharedItems') ??
        const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map(ShareItem.fromMap)
        .toList();
  }

  Future<Map<dynamic, dynamic>?> getStoredChats() async {
    try {
      return await _method.invokeMapMethod<dynamic, dynamic>('getStoredChats');
    } catch (_) {
      return null;
    }
  }

  Future<void> saveChatMessage(ChatMessage msg) async {
    try {
      await _method.invokeMethod(
        'saveChatMessage',
        {'message': msg.toMap()},
      );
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

  Future<void> clearChatThread(String peerId) async {
    try {
      await _method.invokeMethod('clearChatThread', {'peerId': peerId});
    } catch (_) {}
  }

  Future<void> deleteKnownPeer(String peerId) async {
    try {
      await _method.invokeMethod('deleteKnownPeer', {'peerId': peerId});
    } catch (_) {}
  }

  Future<void> setChatUnread(String peerId, int count) async {
    try {
      await _method.invokeMethod('setChatUnread', {
        'peerId': peerId,
        'count': count,
      });
    } catch (_) {}
  }

  Future<bool> sendCallSignal({
    String peerId = '',
    required String targetIp,
    required int targetPort,
    String transport = 'lan',
    required String signalJson,
  }) async {
    try {
      final res = await _method.invokeMethod<bool>('sendCallSignal', {
        'peerId': peerId,
        'targetIp': targetIp,
        'targetPort': targetPort,
        'transport': transport,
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
    required String peerId,
    required String peerIp,
    required String peerName,
    required int peerPort,
    required bool isVideo,
  }) async {
    try {
      await _method.invokeMethod('showCallNotification', {
        'peerId': peerId,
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
