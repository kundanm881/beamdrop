import 'transfer_models.dart';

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
    required this.port,
    required this.primaryIp,
    required this.addresses,
    required this.connectionUri,
    this.backgroundEnabled = true,
    this.backgroundServiceRunning = false,
    this.themeMode = 'system',
    this.includeSystemApps = false,
    required this.model,
    required this.manufacturer,
    required this.androidVersion,
    required this.sdkInt,
    required this.wifiDirect,
  });

  /// Permanent, unique device identifier (`BD-XXXX-XXXX-XXXX`).
  final String id;
  final String name;
  final String profileBio;
  final String profileAvatar;
  final int profileColor;
  final int port;
  final String primaryIp;
  final List<NetworkAddressInfo> addresses;
  final String connectionUri;
  final bool backgroundEnabled;
  final bool backgroundServiceRunning;
  final String themeMode;
  final bool includeSystemApps;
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
      port: ((map['port'] as num?)?.toInt()) ?? 45454,
      primaryIp: (map['primaryIp'] as String?) ?? '0.0.0.0',
      addresses: rawAddrs
          .whereType<Map<dynamic, dynamic>>()
          .map(NetworkAddressInfo.fromMap)
          .toList(),
      connectionUri: (map['connectionUri'] as String?) ?? '',
      backgroundEnabled: (map['backgroundEnabled'] as bool?) ?? true,
      backgroundServiceRunning:
          (map['backgroundServiceRunning'] as bool?) ?? false,
      themeMode: (map['themeMode'] as String?) ?? 'system',
      includeSystemApps: (map['includeSystemApps'] as bool?) ?? false,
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

  /// Canonical unique fixed device ID (`BD-XXXX-XXXX-XXXX`) when known,
  /// otherwise fallback identifier (e.g. IP) until `peer_info` completes.
  final String id;
  final String name;
  final String ip;
  final int port;
  final String transport; // 'lan', 'wifi_direct', 'manual', 'internet'
  final String? deviceAddress;
  final String status;
  final int lastSeenMs;
  final bool isGroupOwner;

  bool get isInternet => transport == 'internet';
  bool get hasLocalIp => ip.isNotEmpty && ip != '0.0.0.0';
  bool get canSendDirectly => hasLocalIp || isInternet || id.startsWith('BD-');

  PeerDevice copyWith({
    String? id,
    String? name,
    String? ip,
    int? port,
    String? transport,
    String? deviceAddress,
    String? status,
    int? lastSeenMs,
    bool? isGroupOwner,
  }) {
    return PeerDevice(
      id: id ?? this.id,
      name: name ?? this.name,
      ip: ip ?? this.ip,
      port: port ?? this.port,
      transport: transport ?? this.transport,
      deviceAddress: deviceAddress ?? this.deviceAddress,
      status: status ?? this.status,
      lastSeenMs: lastSeenMs ?? this.lastSeenMs,
      isGroupOwner: isGroupOwner ?? this.isGroupOwner,
    );
  }

  factory PeerDevice.fromMap(Map<dynamic, dynamic> map) {
    final ip = (map['ip'] as String?) ?? '';
    final rawId = (map['id'] as String?)?.trim() ?? '';
    return PeerDevice(
      id: rawId.isNotEmpty ? rawId : ip,
      name: (map['name'] as String?) ?? 'Android Device',
      ip: ip,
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
