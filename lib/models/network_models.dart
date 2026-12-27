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
