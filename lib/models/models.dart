class NetworkAddressInfo {
  const NetworkAddressInfo({
    required this.ip,
    required this.interfaceName,
    required this.kind,
  });

  final String ip;
  final String interfaceName;
  final String kind;

  factory NetworkAddressInfo.fromMap(Map<dynamic, dynamic> map) {
    return NetworkAddressInfo(
      ip: (map['ip'] as String?) ?? '0.0.0.0',
      interfaceName: (map['interface'] as String?) ?? 'net',
      kind: (map['kind'] as String?) ?? 'lan',
    );
  }
}

class WifiDirectState {
  const WifiDirectState({
    required this.supported,
    required this.enabled,
    required this.connected,
    required this.isGroupOwner,
    this.groupOwnerAddress,
    this.networkName,
    this.passphrase,
    this.clientCount = 0,
  });

  final bool supported;
  final bool enabled;
  final bool connected;
  final bool isGroupOwner;
  final String? groupOwnerAddress;
  final String? networkName;
  final String? passphrase;
  final int clientCount;

  factory WifiDirectState.initial() => const WifiDirectState(
        supported: false,
        enabled: false,
        connected: false,
        isGroupOwner: false,
      );

  factory WifiDirectState.fromMap(Map<dynamic, dynamic> map) {
    return WifiDirectState(
      supported: (map['supported'] as bool?) ?? false,
      enabled: (map['enabled'] as bool?) ?? false,
      connected: (map['connected'] as bool?) ?? false,
      isGroupOwner: (map['isGroupOwner'] as bool?) ?? false,
      groupOwnerAddress: map['groupOwnerAddress'] as String?,
      networkName: map['networkName'] as String?,
      passphrase: map['passphrase'] as String?,
      clientCount: ((map['clientCount'] as num?)?.toInt()) ?? 0,
    );
  }
}

class DeviceInfo {
  const DeviceInfo({
    required this.id,
    required this.name,
    this.profileBio = '',
    this.profileAvatar = 'person',
    this.profileColor = 0xFF0E7490,
    this.internetCode = '',
    required this.port,
    required this.primaryIp,
    required this.addresses,
    required this.connectionUri,
    required this.autoAccept,
    this.backgroundEnabled = true,
    this.backgroundServiceRunning = false,
    required this.model,
    required this.manufacturer,
    required this.androidVersion,
    required this.sdkInt,
    required this.wifiDirect,
  });

  final String id;
  final String name;
  final String profileBio;
  final String profileAvatar;
  final int profileColor;
  final String internetCode;
  final int port;
  final String primaryIp;
  final List<NetworkAddressInfo> addresses;
  final String connectionUri;
  final bool autoAccept;
  final bool backgroundEnabled;
  final bool backgroundServiceRunning;
  final String model;
  final String manufacturer;
  final String androidVersion;
  final int sdkInt;
  final WifiDirectState wifiDirect;

  factory DeviceInfo.fromMap(Map<dynamic, dynamic> map) {
    final rawAddrs = (map['addresses'] as List<dynamic>?) ?? const [];
    final rawP2p = (map['wifiDirect'] as Map<dynamic, dynamic>?) ?? const {};
    return DeviceInfo(
      id: (map['id'] as String?) ?? '',
      name: (map['name'] as String?) ?? 'BeamDrop Device',
      profileBio: (map['profileBio'] as String?) ?? '',
      profileAvatar: (map['profileAvatar'] as String?) ?? 'person',
      profileColor: ((map['profileColor'] as num?)?.toInt()) ?? 0xFF0E7490,
      internetCode: (map['internetCode'] as String?) ?? '',
      port: ((map['port'] as num?)?.toInt()) ?? 45454,
      primaryIp: (map['primaryIp'] as String?) ?? '0.0.0.0',
      addresses: rawAddrs
          .whereType<Map<dynamic, dynamic>>()
          .map(NetworkAddressInfo.fromMap)
          .toList(),
      connectionUri: (map['connectionUri'] as String?) ?? '',
      autoAccept: (map['autoAccept'] as bool?) ?? false,
      backgroundEnabled: (map['backgroundEnabled'] as bool?) ?? true,
      backgroundServiceRunning:
          (map['backgroundServiceRunning'] as bool?) ?? false,
      model: (map['model'] as String?) ?? 'Android',
      manufacturer: (map['manufacturer'] as String?) ?? '',
      androidVersion: (map['androidVersion'] as String?) ?? '',
      sdkInt: ((map['sdkInt'] as num?)?.toInt()) ?? 0,
      wifiDirect: WifiDirectState.fromMap(rawP2p),
    );
  }
}

class PermissionState {
  const PermissionState({
    required this.nearbyDevices,
    required this.storage,
    required this.notifications,
    required this.installPackages,
    required this.sdkInt,
    required this.allCoreGranted,
  });

  final bool nearbyDevices;
  final bool storage;
  final bool notifications;
  final bool installPackages;
  final int sdkInt;
  final bool allCoreGranted;

  factory PermissionState.initial() => const PermissionState(
        nearbyDevices: false,
        storage: false,
        notifications: false,
        installPackages: false,
        sdkInt: 0,
        allCoreGranted: false,
      );

  factory PermissionState.fromMap(Map<dynamic, dynamic> map) {
    return PermissionState(
      nearbyDevices: (map['nearbyDevices'] as bool?) ?? false,
      storage: (map['storage'] as bool?) ?? false,
      notifications: (map['notifications'] as bool?) ?? false,
      installPackages: (map['installPackages'] as bool?) ?? false,
      sdkInt: ((map['sdkInt'] as num?)?.toInt()) ?? 0,
      allCoreGranted: (map['allCoreGranted'] as bool?) ?? false,
    );
  }
}

class PeerDevice {
  const PeerDevice({
    required this.id,
    required this.name,
    required this.ip,
    required this.port,
    required this.transport,
    this.deviceAddress,
    this.status = 'available',
    this.lastSeenMs = 0,
    this.isGroupOwner = false,
  });

  final String id;
  final String name;
  final String ip;
  final int port;
  final String transport; // 'lan', 'wifi_direct', 'manual'
  final String? deviceAddress;
  final String status;
  final int lastSeenMs;
  final bool isGroupOwner;

  bool get canSendDirectly => ip.isNotEmpty && ip != '0.0.0.0';

  factory PeerDevice.fromMap(Map<dynamic, dynamic> map) {
    return PeerDevice(
      id: (map['id'] as String?) ?? '',
      name: (map['name'] as String?) ?? 'Android Device',
      ip: (map['ip'] as String?) ?? '',
      port: ((map['port'] as num?)?.toInt()) ?? 45454,
      transport: (map['transport'] as String?) ?? 'lan',
      deviceAddress: map['deviceAddress'] as String?,
      status: (map['status'] as String?) ?? 'available',
      lastSeenMs: ((map['lastSeenMs'] as num?)?.toInt()) ?? 0,
      isGroupOwner: (map['isGroupOwner'] as bool?) ?? false,
    );
  }
}

class InstalledApp {
  const InstalledApp({
    required this.packageName,
    required this.name,
    required this.shareFileName,
    required this.versionName,
    required this.versionCode,
    required this.size,
    required this.baseSize,
    required this.sourceDir,
    required this.splitCount,
    required this.isSplitApk,
    required this.isSystem,
    required this.lastUpdateTime,
  });

  final String packageName;
  final String name;
  final String shareFileName;
  final String versionName;
  final int versionCode;
  final int size;
  final int baseSize;
  final String sourceDir;
  final int splitCount;
  final bool isSplitApk;
  final bool isSystem;
  final int lastUpdateTime;

  factory InstalledApp.fromMap(Map<dynamic, dynamic> map) {
    return InstalledApp(
      packageName: (map['packageName'] as String?) ?? '',
      name: (map['name'] as String?) ?? 'App',
      shareFileName: (map['shareFileName'] as String?) ?? 'app.apk',
      versionName: (map['versionName'] as String?) ?? '1.0',
      versionCode: ((map['versionCode'] as num?)?.toInt()) ?? 1,
      size: ((map['size'] as num?)?.toInt()) ?? 0,
      baseSize: ((map['baseSize'] as num?)?.toInt()) ?? 0,
      sourceDir: (map['sourceDir'] as String?) ?? '',
      splitCount: ((map['splitCount'] as num?)?.toInt()) ?? 0,
      isSplitApk: (map['isSplitApk'] as bool?) ?? false,
      isSystem: (map['isSystem'] as bool?) ?? false,
      lastUpdateTime: ((map['lastUpdateTime'] as num?)?.toInt()) ?? 0,
    );
  }

  ShareItem toShareItem() {
    return ShareItem(
      id: 'app_$packageName',
      name: shareFileName,
      kind: 'app',
      uriOrPath: sourceDir,
      size: size,
      mimeType: isSplitApk
          ? 'application/zip'
          : 'application/vnd.android.package-archive',
      packageName: packageName,
      versionName: versionName,
      isSplitApk: isSplitApk,
    );
  }
}

class ShareItem {
  const ShareItem({
    required this.id,
    required this.name,
    required this.kind,
    required this.uriOrPath,
    required this.size,
    required this.mimeType,
    this.packageName,
    this.versionName,
    this.isSplitApk = false,
  });

  final String id;
  final String name;
  final String kind; // 'file' or 'app'
  final String uriOrPath;
  final int size;
  final String mimeType;
  final String? packageName;
  final String? versionName;
  final bool isSplitApk;

  factory ShareItem.fromMap(Map<dynamic, dynamic> map) {
    return ShareItem(
      id: (map['id'] as String?) ?? '',
      name: (map['name'] as String?) ?? 'file',
      kind: (map['kind'] as String?) ?? 'file',
      uriOrPath: (map['uriOrPath'] as String?) ?? '',
      size: ((map['size'] as num?)?.toInt()) ?? 0,
      mimeType: (map['mimeType'] as String?) ?? 'application/octet-stream',
      packageName: map['packageName'] as String?,
      versionName: map['versionName'] as String?,
      isSplitApk: (map['isSplitApk'] as bool?) ?? false,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'kind': kind,
        'uriOrPath': uriOrPath,
        'size': size,
        'mimeType': mimeType,
        'packageName': packageName,
        'versionName': versionName,
        'isSplitApk': isSplitApk,
      };
}

class TransferProgress {
  const TransferProgress({
    required this.batchId,
    required this.direction,
    required this.peerName,
    required this.peerIp,
    required this.status,
    required this.itemName,
    required this.itemIndex,
    required this.itemCount,
    required this.bytesTransferred,
    required this.totalBytes,
    required this.progress,
    required this.speedBps,
    required this.etaSeconds,
    required this.verified,
    this.error,
  });

  final String batchId;
  final String direction; // 'send' or 'receive'
  final String peerName;
  final String peerIp;
  final String status;
  final String itemName;
  final int itemIndex;
  final int itemCount;
  final int bytesTransferred;
  final int totalBytes;
  final double progress;
  final int speedBps;
  final int etaSeconds;
  final bool verified;
  final String? error;

  bool get isFinished =>
      status == 'completed' ||
      status == 'failed' ||
      status == 'cancelled' ||
      status == 'declined';

  factory TransferProgress.fromMap(Map<dynamic, dynamic> map) {
    return TransferProgress(
      batchId: (map['batchId'] as String?) ?? '',
      direction: (map['direction'] as String?) ?? 'send',
      peerName: (map['peerName'] as String?) ?? 'Device',
      peerIp: (map['peerIp'] as String?) ?? '',
      status: (map['status'] as String?) ?? 'transferring',
      itemName: (map['itemName'] as String?) ?? 'Item',
      itemIndex: ((map['itemIndex'] as num?)?.toInt()) ?? 0,
      itemCount: ((map['itemCount'] as num?)?.toInt()) ?? 1,
      bytesTransferred: ((map['bytesTransferred'] as num?)?.toInt()) ?? 0,
      totalBytes: ((map['totalBytes'] as num?)?.toInt()) ?? 0,
      progress: ((map['progress'] as num?)?.toDouble()) ?? 0.0,
      speedBps: ((map['speedBps'] as num?)?.toInt()) ?? 0,
      etaSeconds: ((map['etaSeconds'] as num?)?.toInt()) ?? 0,
      verified: (map['verified'] as bool?) ?? false,
      error: map['error'] as String?,
    );
  }
}

class TransferRecord {
  const TransferRecord({
    required this.id,
    required this.batchId,
    required this.direction,
    required this.peerName,
    required this.peerIp,
    required this.itemName,
    required this.kind,
    required this.size,
    required this.mimeType,
    required this.savedPath,
    required this.status,
    required this.sha256,
    required this.verified,
    required this.timestampMs,
    this.error,
  });

  final String id;
  final String batchId;
  final String direction; // 'sent' or 'received'
  final String peerName;
  final String peerIp;
  final String itemName;
  final String kind; // 'file' or 'app'
  final int size;
  final String mimeType;
  final String? savedPath;
  final String status;
  final String? sha256;
  final bool verified;
  final int timestampMs;
  final String? error;

  factory TransferRecord.fromMap(Map<dynamic, dynamic> map) {
    return TransferRecord(
      id: (map['id'] as String?) ?? '',
      batchId: (map['batchId'] as String?) ?? '',
      direction: (map['direction'] as String?) ?? 'received',
      peerName: (map['peerName'] as String?) ?? 'Device',
      peerIp: (map['peerIp'] as String?) ?? '',
      itemName: (map['itemName'] as String?) ?? 'Item',
      kind: (map['kind'] as String?) ?? 'file',
      size: ((map['size'] as num?)?.toInt()) ?? 0,
      mimeType: (map['mimeType'] as String?) ?? 'application/octet-stream',
      savedPath: map['savedPath'] as String?,
      status: (map['status'] as String?) ?? 'completed',
      sha256: map['sha256'] as String?,
      verified: (map['verified'] as bool?) ?? false,
      timestampMs: ((map['timestampMs'] as num?)?.toInt()) ?? 0,
      error: map['error'] as String?,
    );
  }
}

class IncomingItem {
  const IncomingItem({
    required this.id,
    required this.name,
    required this.kind,
    required this.size,
    required this.mimeType,
    this.packageName,
    this.versionName,
    this.isSplitApk = false,
  });

  final String id;
  final String name;
  final String kind;
  final int size;
  final String mimeType;
  final String? packageName;
  final String? versionName;
  final bool isSplitApk;

  factory IncomingItem.fromMap(Map<dynamic, dynamic> map) {
    return IncomingItem(
      id: (map['id'] as String?) ?? '',
      name: (map['name'] as String?) ?? 'Item',
      kind: (map['kind'] as String?) ?? 'file',
      size: ((map['size'] as num?)?.toInt()) ?? 0,
      mimeType: (map['mimeType'] as String?) ?? 'application/octet-stream',
      packageName: map['packageName'] as String?,
      versionName: map['versionName'] as String?,
      isSplitApk: (map['isSplitApk'] as bool?) ?? false,
    );
  }
}

class IncomingRequest {
  const IncomingRequest({
    required this.batchId,
    required this.senderName,
    required this.senderIp,
    required this.totalBytes,
    required this.items,
  });

  final String batchId;
  final String senderName;
  final String senderIp;
  final int totalBytes;
  final List<IncomingItem> items;

  factory IncomingRequest.fromMap(Map<dynamic, dynamic> map) {
    final rawItems = (map['items'] as List<dynamic>?) ?? const [];
    return IncomingRequest(
      batchId: (map['batchId'] as String?) ?? '',
      senderName: (map['senderName'] as String?) ?? 'Unknown Device',
      senderIp: (map['senderIp'] as String?) ?? '',
      totalBytes: ((map['totalBytes'] as num?)?.toInt()) ?? 0,
      items: rawItems
          .whereType<Map<dynamic, dynamic>>()
          .map(IncomingItem.fromMap)
          .toList(),
    );
  }
}

class GroupMember {
  const GroupMember({
    required this.ip,
    required this.name,
    required this.port,
  });

  final String ip;
  final String name;
  final int port;

  PeerDevice toPeerDevice() => PeerDevice(
        id: 'chat_$ip',
        name: name.isEmpty ? ip : name,
        ip: ip,
        port: port > 0 ? port : 45454,
        transport: 'lan',
        status: 'connected',
      );

  Map<String, dynamic> toMap() => {
        'ip': ip,
        'name': name,
        'port': port,
      };

  factory GroupMember.fromMap(Map<dynamic, dynamic> map) {
    return GroupMember(
      ip: (map['ip'] as String?)?.trim() ?? '',
      name: (map['name'] as String?)?.trim() ?? '',
      port: ((map['port'] as num?)?.toInt()) ?? 45454,
    );
  }
}

class GroupChat {
  const GroupChat({
    required this.id,
    required this.name,
    required this.members,
    required this.createdAtMs,
  });

  final String id;
  final String name;
  final List<GroupMember> members;
  final int createdAtMs;

  String get threadKey => 'group:$id';

  GroupChat copyWith({
    String? name,
    List<GroupMember>? members,
  }) {
    return GroupChat(
      id: id,
      name: name ?? this.name,
      members: members ?? this.members,
      createdAtMs: createdAtMs,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'members': members.map((m) => m.toMap()).toList(),
        'createdAtMs': createdAtMs,
      };

  factory GroupChat.fromMap(Map<dynamic, dynamic> map) {
    final rawMembers = (map['members'] as List<dynamic>?) ?? const [];
    return GroupChat(
      id: (map['id'] as String?) ?? '',
      name: (map['name'] as String?) ?? 'Group Chat',
      members: rawMembers
          .whereType<Map<dynamic, dynamic>>()
          .map(GroupMember.fromMap)
          .where((m) => m.ip.isNotEmpty)
          .toList(),
      createdAtMs: ((map['createdAtMs'] as num?)?.toInt()) ??
          DateTime.now().millisecondsSinceEpoch,
    );
  }
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.peerIp,
    required this.peerName,
    required this.peerPort,
    required this.text,
    required this.direction,
    required this.timestampMs,
    this.status = 'sent',
    this.error,
    this.groupId,
    this.groupName,
    this.groupMembers = const [],
  });

  final String id;
  final String peerIp;
  final String peerName;
  final int peerPort;
  final String text;
  final String direction; // 'sent' or 'received'
  final int timestampMs;
  final String status; // 'sending', 'sent', 'received', 'read', 'failed'
  final String? error;
  final String? groupId;
  final String? groupName;
  final List<GroupMember> groupMembers;

  bool get isSent => direction == 'sent';
  bool get isRead => status == 'read';
  bool get isReceived => status == 'received' || status == 'read';
  bool get isGroup => groupId != null && groupId!.isNotEmpty;

  ChatMessage copyWith({
    String? status,
    String? error,
  }) {
    return ChatMessage(
      id: id,
      peerIp: peerIp,
      peerName: peerName,
      peerPort: peerPort,
      text: text,
      direction: direction,
      timestampMs: timestampMs,
      status: status ?? this.status,
      error: error,
      groupId: groupId,
      groupName: groupName,
      groupMembers: groupMembers,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'peerIp': peerIp,
        'peerName': peerName,
        'peerPort': peerPort,
        'text': text,
        'direction': direction,
        'timestampMs': timestampMs,
        'status': status,
        'error': error,
        'groupId': groupId,
        'groupName': groupName,
        if (groupMembers.isNotEmpty)
          'groupMembers': groupMembers.map((m) => m.toMap()).toList(),
      };

  factory ChatMessage.fromMap(Map<dynamic, dynamic> map) {
    final rawMembers = map['groupMembers'] as List<dynamic>?;
    final members = rawMembers == null
        ? const <GroupMember>[]
        : rawMembers
            .whereType<Map<dynamic, dynamic>>()
            .map(GroupMember.fromMap)
            .where((m) => m.ip.isNotEmpty)
            .toList();
    final rawGroupId = (map['groupId'] as String?)?.trim();
    final rawGroupName = (map['groupName'] as String?)?.trim();
    return ChatMessage(
      id: (map['id'] as String?) ?? '',
      peerIp: (map['peerIp'] as String?) ?? '',
      peerName: (map['peerName'] as String?) ?? 'Device',
      peerPort: ((map['peerPort'] as num?)?.toInt()) ?? 45454,
      text: (map['text'] as String?) ?? '',
      direction: (map['direction'] as String?) ?? 'received',
      timestampMs: ((map['timestampMs'] as num?)?.toInt()) ??
          DateTime.now().millisecondsSinceEpoch,
      status: (map['status'] as String?) ?? 'received',
      error: map['error'] as String?,
      groupId: (rawGroupId != null && rawGroupId.isNotEmpty) ? rawGroupId : null,
      groupName:
          (rawGroupName != null && rawGroupName.isNotEmpty) ? rawGroupName : null,
      groupMembers: members,
    );
  }
}

class ChatTimelineItem {
  ChatTimelineItem.message(ChatMessage this.message)
      : transfer = null,
        activeTransfer = null,
        timestampMs = message.timestampMs;

  ChatTimelineItem.transfer(TransferRecord this.transfer)
      : message = null,
        activeTransfer = null,
        timestampMs = transfer.timestampMs;

  const ChatTimelineItem.active(
    TransferProgress this.activeTransfer,
    this.timestampMs,
  )   : message = null,
        transfer = null;

  final ChatMessage? message;
  final TransferRecord? transfer;
  final TransferProgress? activeTransfer;
  final int timestampMs;
}

class NetworkState {
  const NetworkState({
    required this.hasNetwork,
    required this.hasInternet,
    required this.hasWifi,
    required this.hasCellular,
    required this.validated,
    required this.localIp,
    required this.transport,
    required this.signature,
  });

  final bool hasNetwork;
  final bool hasInternet;
  final bool hasWifi;
  final bool hasCellular;
  final bool validated;
  final String localIp;
  final String transport; // 'wifi', 'cellular', 'ethernet', 'local', 'none'
  final String signature;

  bool get isOffline => !hasNetwork;
  bool get isLocalOnly => hasWifi && !hasInternet;

  String get bannerMessage {
    if (isOffline) {
      return 'No network connection — waiting to reconnect';
    }
    if (isLocalOnly) {
      return 'No internet — Local Wi-Fi available (Internet reconnect queued)';
    }
    return '';
  }

  factory NetworkState.initial() => const NetworkState(
        hasNetwork: true,
        hasInternet: true,
        hasWifi: false,
        hasCellular: false,
        validated: true,
        localIp: '0.0.0.0',
        transport: 'unknown',
        signature: 'initial',
      );

  factory NetworkState.fromMap(Map<dynamic, dynamic> map) {
    return NetworkState(
      hasNetwork: (map['hasNetwork'] as bool?) ?? false,
      hasInternet: (map['hasInternet'] as bool?) ?? false,
      hasWifi: (map['hasWifi'] as bool?) ?? false,
      hasCellular: (map['hasCellular'] as bool?) ?? false,
      validated: (map['validated'] as bool?) ?? false,
      localIp: (map['localIp'] as String?) ?? '0.0.0.0',
      transport: (map['transport'] as String?) ?? 'none',
      signature: (map['signature'] as String?) ?? '',
    );
  }
}

class PairedPeer {
  const PairedPeer({
    required this.key,
    required this.name,
    this.deviceId,
    this.localIp,
    this.localPort = 45454,
    this.internetCode,
    this.activeRoute = 'internet',
    this.isHost = false,
    this.lastSeenMs = 0,
  });

  /// Canonical chat thread key (e.g. `webrtc:12345678` or `192.168.1.25`).
  final String key;
  final String name;
  final String? deviceId;
  final String? localIp;
  final int localPort;
  final String? internetCode;
  final String activeRoute; // 'local' or 'internet'
  final bool isHost;
  final int lastSeenMs;

  bool get hasLocalEndpoint =>
      localIp != null && localIp!.isNotEmpty && localIp != '0.0.0.0';

  bool get hasInternetEndpoint =>
      internetCode != null && internetCode!.length >= 7;

  PairedPeer copyWith({
    String? name,
    String? deviceId,
    String? localIp,
    int? localPort,
    String? internetCode,
    String? activeRoute,
    bool? isHost,
    int? lastSeenMs,
  }) {
    return PairedPeer(
      key: key,
      name: name ?? this.name,
      deviceId: (deviceId != null && deviceId.isNotEmpty)
          ? deviceId
          : this.deviceId,
      localIp: (localIp != null && localIp.isNotEmpty && localIp != '0.0.0.0')
          ? localIp
          : this.localIp,
      localPort: (localPort != null && localPort > 0)
          ? localPort
          : this.localPort,
      internetCode: (internetCode != null && internetCode.length >= 7)
          ? internetCode
          : this.internetCode,
      activeRoute: activeRoute ?? this.activeRoute,
      isHost: isHost ?? this.isHost,
      lastSeenMs: lastSeenMs ?? this.lastSeenMs,
    );
  }

  Map<String, dynamic> toMap() => {
        'key': key,
        'name': name,
        'deviceId': deviceId,
        'localIp': localIp,
        'localPort': localPort,
        'internetCode': internetCode,
        'activeRoute': activeRoute,
        'isHost': isHost,
        'lastSeenMs': lastSeenMs,
      };

  factory PairedPeer.fromMap(Map<dynamic, dynamic> map) {
    return PairedPeer(
      key: (map['key'] as String?) ?? '',
      name: (map['name'] as String?) ?? 'Device',
      deviceId: map['deviceId'] as String?,
      localIp: map['localIp'] as String?,
      localPort: ((map['localPort'] as num?)?.toInt()) ?? 45454,
      internetCode: map['internetCode'] as String?,
      activeRoute: (map['activeRoute'] as String?) ?? 'internet',
      isHost: (map['isHost'] as bool?) ?? false,
      lastSeenMs: ((map['lastSeenMs'] as num?)?.toInt()) ?? 0,
    );
  }
}
