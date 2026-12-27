import 'package:material_ui/material_ui.dart';

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unitIndex = 0;
  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex++;
  }
  final decimals = unitIndex == 0 ? 0 : (value >= 100 ? 0 : 1);
  return '${value.toStringAsFixed(decimals)} ${units[unitIndex]}';
}

String formatSpeed(int bytesPerSecond) {
  if (bytesPerSecond <= 0) return '0 B/s';
  return '${formatBytes(bytesPerSecond)}/s';
}

String formatEta(int seconds) {
  if (seconds <= 0) return '';
  if (seconds < 60) return '${seconds}s left';
  final minutes = seconds ~/ 60;
  final remSec = seconds % 60;
  if (minutes < 60) return '${minutes}m ${remSec}s left';
  final hours = minutes ~/ 60;
  return '${hours}h ${minutes % 60}m left';
}

String formatTimestamp(int epochMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final now = DateTime.now();
  final diff = now.difference(dt);
  if (diff.inSeconds < 60) return 'Just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24 && dt.day == now.day) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return 'Today $h:$m';
  }
  final month = dt.month.toString().padLeft(2, '0');
  final day = dt.day.toString().padLeft(2, '0');
  return '${dt.year}-$month-$day';
}

IconData iconForItem(String kind, String mimeType, String name) {
  final lowerName = name.toLowerCase();
  if (kind == 'app' ||
      lowerName.endsWith('.apk') ||
      lowerName.endsWith('.apks') ||
      mimeType == 'application/vnd.android.package-archive') {
    return Icons.android_rounded;
  }
  if (mimeType.startsWith('image/')) return Icons.image_rounded;
  if (mimeType.startsWith('video/')) return Icons.videocam_rounded;
  if (mimeType.startsWith('audio/')) return Icons.audiotrack_rounded;
  if (mimeType == 'application/pdf' || lowerName.endsWith('.pdf')) {
    return Icons.picture_as_pdf_rounded;
  }
  if (mimeType.contains('zip') ||
      mimeType.contains('tar') ||
      mimeType.contains('compressed') ||
      lowerName.endsWith('.zip') ||
      lowerName.endsWith('.rar') ||
      lowerName.endsWith('.7z')) {
    return Icons.folder_zip_rounded;
  }
  if (mimeType.startsWith('text/')) return Icons.description_rounded;
  return Icons.insert_drive_file_rounded;
}

Color accentForItem(String kind, String mimeType, String name, ColorScheme scheme) {
  final lowerName = name.toLowerCase();
  if (kind == 'app' ||
      lowerName.endsWith('.apk') ||
      lowerName.endsWith('.apks') ||
      mimeType == 'application/vnd.android.package-archive') {
    return const Color(0xFF16A34A); // Android green
  }
  if (mimeType.startsWith('image/')) return const Color(0xFF0EA5E9);
  if (mimeType.startsWith('video/')) return const Color(0xFF8B5CF6);
  if (mimeType.startsWith('audio/')) return const Color(0xFFEC4899);
  if (mimeType == 'application/pdf' || lowerName.endsWith('.pdf')) {
    return const Color(0xFFEF4444);
  }
  if (mimeType.contains('zip') || lowerName.endsWith('.zip')) {
    return const Color(0xFFF59E0B);
  }
  return scheme.primary;
}

bool isInstallableApk(String kind, String mimeType, String name) {
  final lower = name.toLowerCase();
  return lower.endsWith('.apk') ||
      mimeType == 'application/vnd.android.package-archive' ||
      (kind == 'app' && !lower.endsWith('.apks'));
}

String transportLabel(String transport) {
  switch (transport) {
    case 'wifi_direct':
      return 'Wi-Fi Direct';
    case 'manual':
      return 'Manual IP';
    case 'internet':
      return 'Internet (WebRTC)';
    default:
      return 'Wi-Fi / LAN';
  }
}

String connectionTypeLabel(String transport) =>
    transport == 'internet' ? 'Internet' : 'Local';

String normalizePairCode(String raw) {
  return raw.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
}

bool isValidPairCode(String raw) {
  final code = normalizePairCode(raw);
  return code.length >= 4 && code.length <= 12;
}

String normalizeNumericCode(String raw) => raw.replaceAll(RegExp(r'\D'), '');

bool isValidNumericConnectCode(String raw) {
  final digits = normalizeNumericCode(raw);
  return digits.length >= 7 && digits.length <= 10;
}

String formatNumericCode(String raw) {
  final d = normalizeNumericCode(raw);
  if (d.length <= 4) return d;
  if (d.length <= 8) return '${d.substring(0, 4)} ${d.substring(4)}';
  return '${d.substring(0, 4)} ${d.substring(4, 8)} ${d.substring(8)}';
}

bool isWebRtcInviteCode(String raw) {
  final t = raw.trim();
  return t.startsWith('BD2O:') || t.startsWith('BD1O:');
}

bool isWebRtcAnswerCode(String raw) {
  final t = raw.trim();
  return t.startsWith('BD2A:') || t.startsWith('BD1A:');
}

bool isValidIpv4(String input) {
  final trimmed = input.trim();
  final parts = trimmed.split('.');
  if (parts.length != 4) return false;
  for (final part in parts) {
    final value = int.tryParse(part);
    if (value == null || value < 0 || value > 255) return false;
  }
  return true;
}

class ParsedConnectionInfo {
  const ParsedConnectionInfo({
    required this.ip,
    required this.port,
    required this.name,
    this.id,
  });

  final String ip;
  final int port;
  final String name;
  final String? id;
}

/// Parses a scanned BeamDrop QR payload into connection details.
/// Supports `beamdrop://connect?ip=...&port=...&name=...&id=...`,
/// `ip:port`, and plain IPv4 strings.
ParsedConnectionInfo? parseConnectionCode(
  String raw, {
  int defaultPort = 45454,
}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;

  if (trimmed.startsWith('beamdrop://')) {
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host != 'connect') return null;
    final ip = uri.queryParameters['ip']?.trim() ?? '';
    if (!isValidIpv4(ip) || ip == '0.0.0.0') return null;
    final parsedPort = int.tryParse(uri.queryParameters['port']?.trim() ?? '');
    final port = (parsedPort != null && parsedPort >= 1 && parsedPort <= 65535)
        ? parsedPort
        : defaultPort;
    final rawName = uri.queryParameters['name']?.trim() ?? '';
    final id = uri.queryParameters['id']?.trim();
    return ParsedConnectionInfo(
      ip: ip,
      port: port,
      name: rawName.isEmpty ? ip : rawName,
      id: (id != null && id.isNotEmpty) ? id : null,
    );
  }

  final colonIndex = trimmed.lastIndexOf(':');
  if (colonIndex > 0) {
    final ip = trimmed.substring(0, colonIndex).trim();
    final portText = trimmed.substring(colonIndex + 1).trim();
    final port = int.tryParse(portText);
    if (isValidIpv4(ip) &&
        ip != '0.0.0.0' &&
        port != null &&
        port >= 1 &&
        port <= 65535) {
      return ParsedConnectionInfo(ip: ip, port: port, name: ip);
    }
  }

  if (isValidIpv4(trimmed) && trimmed != '0.0.0.0') {
    return ParsedConnectionInfo(ip: trimmed, port: defaultPort, name: trimmed);
  }

  return null;
}
