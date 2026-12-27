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
