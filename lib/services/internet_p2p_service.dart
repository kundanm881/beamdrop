import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../models/models.dart';
import '../utils/formatters.dart';
import 'native_bridge.dart';

const String _invitePrefix = 'BD2O:';
const String _answerPrefix = 'BD2A:';
const String _legacyInvitePrefix = 'BD1O:';
const String _legacyAnswerPrefix = 'BD1A:';

class _CompactCandidate {
  const _CompactCandidate({
    required this.type, // 0 = host, 1 = srflx, 2 = relay
    required this.addressBytes, // 4 bytes IPv4 or 16 bytes IPv6
    required this.port,
  });

  final int type;
  final Uint8List addressBytes;
  final int port;

  bool get isIpv6 => addressBytes.length == 16;

  String toSdpLine(int index) {
    final ip = InternetAddress.fromRawAddress(addressBytes).address;
    final foundation = index + 1;
    final typeName = switch (type) {
      1 => 'srflx',
      2 => 'relay',
      _ => 'host',
    };
    final priority = switch (type) {
      1 => 1686052607 - index,
      2 => 41885439 - index,
      _ => 2122260223 - index,
    };
    final relaySuffix =
        type == 0 ? '' : ' raddr ${isIpv6 ? '::' : '0.0.0.0'} rport 0';
    return 'a=candidate:$foundation 1 udp $priority $ip $port typ $typeName$relaySuffix generation 0';
  }
}

class WebRtcSignalPacket {
  const WebRtcSignalPacket({
    required this.kind,
    required this.code,
    required this.name,
    required this.sdp,
    required this.type,
    this.deviceId,
    this.localIp,
    this.localPort,
    this.internetCode,
  });

  final String kind; // 'offer' or 'answer'
  final String code;
  final String name;
  final String sdp;
  final String type;
  final String? deviceId;
  final String? localIp;
  final int? localPort;
  final String? internetCode;

  /// Encodes the exact, unmodified WebRTC SDP using gzip + base64Url (`BD1O:`/`BD1A:`).
  /// Used over the 8-digit `ntfy.sh` rendezvous so libwebrtc m-lines, `mid`, `BUNDLE`,
  /// and ICE candidates match byte-for-byte on both devices.
  String encodeExact() {
    final jsonText = jsonEncode({
      'c': code,
      'n': name,
      't': type,
      's': sdp,
      if (deviceId != null && deviceId!.isNotEmpty) 'di': deviceId,
      if (localIp != null && localIp!.isNotEmpty && localIp != '0.0.0.0')
        'li': localIp,
      if (localPort != null && localPort! > 0) 'lp': localPort,
      if (internetCode != null && internetCode!.isNotEmpty) 'ic': internetCode,
    });
    final compressed = gzip.encode(utf8.encode(jsonText));
    final prefix = kind == 'answer' ? _legacyAnswerPrefix : _legacyInvitePrefix;
    return '$prefix${base64UrlEncode(compressed)}';
  }

  /// Encodes DataChannel-only WebRTC SDP into a compact binary payload (~110–150 chars)
  /// by stripping deterministic boilerplate and storing the SHA-256 fingerprint &
  /// candidate IPs/ports as raw bytes. Falls back to [encodeExact] if needed.
  String encode() {
    final compact = _tryEncodeCompact();
    if (compact != null) return compact;
    return encodeExact();
  }

  String? _tryEncodeCompact() {
    final ufragMatch = RegExp(r'^a=ice-ufrag:(\S+)', multiLine: true).firstMatch(sdp);
    final pwdMatch = RegExp(r'^a=ice-pwd:(\S+)', multiLine: true).firstMatch(sdp);
    final fpMatch = RegExp(
      r'^a=fingerprint:sha-256\s+([0-9A-Fa-f:]+)',
      multiLine: true,
    ).firstMatch(sdp);
    if (ufragMatch == null || pwdMatch == null || fpMatch == null) {
      return null;
    }

    final ufragBytes = utf8.encode(ufragMatch.group(1)!);
    final pwdBytes = utf8.encode(pwdMatch.group(1)!);
    final fpHex = fpMatch.group(1)!.replaceAll(':', '');
    if (fpHex.length != 64 || ufragBytes.length > 255 || pwdBytes.length > 255) {
      return null;
    }
    final fpBytes = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      fpBytes[i] = int.parse(fpHex.substring(i * 2, i * 2 + 2), radix: 16);
    }

    final sctpMatch =
        RegExp(r'^a=sctp-port:(\d+)', multiLine: true).firstMatch(sdp);
    final sctpPort = int.tryParse(sctpMatch?.group(1) ?? '') ?? 5000;

    final candidates = _extractBestCandidates(sdp);

    final codeBytes = utf8.encode(normalizePairCode(code));
    final nameTrimmed = name.trim();
    var nameBytes = utf8.encode(nameTrimmed);
    if (nameBytes.length > 24) {
      final buf = StringBuffer();
      var used = 0;
      for (final rune in nameTrimmed.runes) {
        final ch = String.fromCharCode(rune);
        final len = utf8.encode(ch).length;
        if (used + len > 24) break;
        buf.write(ch);
        used += len;
      }
      nameBytes = utf8.encode(buf.toString());
    }

    final out = BytesBuilder(copy: false);
    // Flags byte: bit0 = isAnswer, bit1 = hasCustomSctpPort
    var flags = kind == 'answer' ? 1 : 0;
    if (sctpPort != 5000) flags |= 2;
    out.addByte(flags);
    out.addByte(codeBytes.length);
    out.add(codeBytes);
    out.addByte(nameBytes.length);
    out.add(nameBytes);
    out.addByte(ufragBytes.length);
    out.add(ufragBytes);
    out.addByte(pwdBytes.length);
    out.add(pwdBytes);
    out.add(fpBytes);
    if (sctpPort != 5000) {
      out.addByte((sctpPort >> 8) & 0xFF);
      out.addByte(sctpPort & 0xFF);
    }
    out.addByte(candidates.length);
    for (final c in candidates) {
      final header = (c.type & 0x03) | (c.isIpv6 ? 0x04 : 0x00);
      out.addByte(header);
      out.add(c.addressBytes);
      out.addByte((c.port >> 8) & 0xFF);
      out.addByte(c.port & 0xFF);
    }

    final prefix = kind == 'answer' ? _answerPrefix : _invitePrefix;
    final b64 = base64UrlEncode(out.toBytes()).replaceAll('=', '');
    return '$prefix$b64';
  }

  static List<_CompactCandidate> _extractBestCandidates(String sdp) {
    final regex = RegExp(
      r'^a=candidate:\S+\s+1\s+udp\s+\d+\s+(\S+)\s+(\d+)\s+typ\s+(host|srflx|relay)',
      multiLine: true,
      caseSensitive: false,
    );
    final ipv4 = <_CompactCandidate>[];
    final ipv6 = <_CompactCandidate>[];
    final seen = <String>{};

    for (final m in regex.allMatches(sdp)) {
      final ipStr = m.group(1)!;
      final port = int.tryParse(m.group(2)!) ?? 0;
      final typStr = m.group(3)!.toLowerCase();
      if (port <= 0 || port > 65535) continue;
      final addr = InternetAddress.tryParse(ipStr);
      if (addr == null || addr.isLoopback) continue;
      // Skip link-local IPv6 (fe80::) which never works over the internet
      if (addr.type == InternetAddressType.IPv6 &&
          addr.rawAddress[0] == 0xFE &&
          (addr.rawAddress[1] & 0xC0) == 0x80) {
        continue;
      }
      final key = '$typStr|$ipStr|$port';
      if (!seen.add(key)) continue;
      final typ = switch (typStr) {
        'srflx' => 1,
        'relay' => 2,
        _ => 0,
      };
      final item = _CompactCandidate(
        type: typ,
        addressBytes: Uint8List.fromList(addr.rawAddress),
        port: port,
      );
      if (addr.type == InternetAddressType.IPv4) {
        ipv4.add(item);
      } else {
        ipv6.add(item);
      }
    }

    // Prefer srflx & relay first (needed for internet NAT traversal), then host.
    int rank(int t) => switch (t) {
          1 => 0, // srflx
          2 => 1, // relay
          _ => 2, // host
        };
    ipv4.sort((a, b) => rank(a.type).compareTo(rank(b.type)));
    ipv6.sort((a, b) => rank(a.type).compareTo(rank(b.type)));

    final chosen = ipv4.isNotEmpty ? ipv4.take(3).toList() : ipv6.take(2).toList();
    return chosen;
  }

  static WebRtcSignalPacket? decode(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith(_invitePrefix) || trimmed.startsWith(_answerPrefix)) {
      return _decodeCompact(trimmed);
    }
    return _decodeLegacy(trimmed);
  }

  static WebRtcSignalPacket? _decodeCompact(String trimmed) {
    final isAnswer = trimmed.startsWith(_answerPrefix);
    final body = trimmed.substring(5).replaceAll(RegExp(r'\s+'), '');
    try {
      final bytes = base64Url.decode(base64Url.normalize(body));
      var pos = 0;
      int readByte() {
        if (pos >= bytes.length) throw const FormatException('Truncated');
        return bytes[pos++];
      }

      Uint8List readBytes(int count) {
        if (pos + count > bytes.length) throw const FormatException('Truncated');
        final slice = Uint8List.sublistView(bytes, pos, pos + count);
        pos += count;
        return slice;
      }

      final flags = readByte();
      final kind = ((flags & 1) == 1 || isAnswer) ? 'answer' : 'offer';
      final hasCustomSctp = (flags & 2) != 0;

      final code = normalizePairCode(utf8.decode(readBytes(readByte())));
      final name = utf8.decode(readBytes(readByte())).trim();
      final ufrag = utf8.decode(readBytes(readByte()));
      final pwd = utf8.decode(readBytes(readByte()));
      final fpBytes = readBytes(32);
      final sctpPort = hasCustomSctp ? ((readByte() << 8) | readByte()) : 5000;
      final candidateCount = readByte();

      final candidates = <_CompactCandidate>[];
      for (var i = 0; i < candidateCount; i++) {
        final header = readByte();
        final type = header & 0x03;
        final isIpv6 = (header & 0x04) != 0;
        final addrBytes = Uint8List.fromList(readBytes(isIpv6 ? 16 : 4));
        final port = (readByte() << 8) | readByte();
        candidates.add(
          _CompactCandidate(
            type: type,
            addressBytes: addrBytes,
            port: port,
          ),
        );
      }

      final fp = fpBytes
          .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
          .join(':');
      final setup = kind == 'answer' ? 'active' : 'actpass';
      final lines = <String>[
        'v=0',
        'o=- 1 2 IN IP4 127.0.0.1',
        's=-',
        't=0 0',
        'a=group:BUNDLE 0',
        'a=extmap-allow-mixed',
        'a=msid-semantic: WMS',
        'm=application 9 UDP/DTLS/SCTP webrtc-datachannel',
        'c=IN IP4 0.0.0.0',
        'a=ice-ufrag:$ufrag',
        'a=ice-pwd:$pwd',
        'a=fingerprint:sha-256 $fp',
        'a=setup:$setup',
        'a=mid:0',
        'a=sctp-port:$sctpPort',
        'a=max-message-size:262144',
        for (var i = 0; i < candidates.length; i++) candidates[i].toSdpLine(i),
      ];
      final sdp = '${lines.join('\r\n')}\r\n';
      if (code.isEmpty || ufrag.isEmpty || pwd.isEmpty) return null;
      return WebRtcSignalPacket(
        kind: kind,
        code: code,
        name: name.isEmpty ? code : name,
        sdp: sdp,
        type: kind,
      );
    } catch (_) {
      return null;
    }
  }

  static WebRtcSignalPacket? _decodeLegacy(String trimmed) {
    final String kind;
    final String body;
    if (trimmed.startsWith(_legacyInvitePrefix)) {
      kind = 'offer';
      body = trimmed
          .substring(_legacyInvitePrefix.length)
          .replaceAll(RegExp(r'\s+'), '');
    } else if (trimmed.startsWith(_legacyAnswerPrefix)) {
      kind = 'answer';
      body = trimmed
          .substring(_legacyAnswerPrefix.length)
          .replaceAll(RegExp(r'\s+'), '');
    } else {
      return null;
    }

    try {
      final padded = base64Url.normalize(body);
      final rawBytes = base64Url.decode(padded);
      final jsonText = utf8.decode(gzip.decode(rawBytes));
      final map = Map<String, dynamic>.from(jsonDecode(jsonText) as Map);
      final sdp = (map['s'] as String?) ?? '';
      final type = (map['t'] as String?) ?? kind;
      final code = normalizePairCode((map['c'] as String?) ?? '');
      final name = ((map['n'] as String?) ?? '').trim();
      final deviceId = (map['di'] as String?)?.trim();
      final localIp = (map['li'] as String?)?.trim();
      final localPort = (map['lp'] as num?)?.toInt();
      final internetCode = (map['ic'] as String?)?.trim();
      if (sdp.isEmpty || code.isEmpty) return null;
      return WebRtcSignalPacket(
        kind: kind,
        code: code,
        name: name.isEmpty ? code : name,
        sdp: sdp,
        type: type,
        deviceId: (deviceId != null && deviceId.isNotEmpty) ? deviceId : null,
        localIp: (localIp != null && localIp.isNotEmpty && localIp != '0.0.0.0')
            ? localIp
            : null,
        localPort: (localPort != null && localPort > 0) ? localPort : null,
        internetCode: (internetCode != null && internetCode.isNotEmpty)
            ? internetCode
            : null,
      );
    } catch (_) {
      return null;
    }
  }
}

class _IncomingWebRtcFile {
  _IncomingWebRtcFile({
    required this.batchId,
    required this.name,
    required this.mimeType,
    required this.kind,
    required this.totalSize,
    required this.tempPath,
    required this.peerName,
    required this.peerIp,
  });

  final String batchId;
  final String name;
  final String mimeType;
  final String kind;
  final int totalSize;
  final String tempPath;
  final String peerName;
  final String peerIp;
  int receivedBytes = 0;
  int lastEmitMs = 0;
  final int startMs = DateTime.now().millisecondsSinceEpoch;
}

class _WebRtcPeerSession {
  _WebRtcPeerSession({
    required this.code,
    required this.name,
    required this.pc,
  });

  final String code;
  String name;
  final RTCPeerConnection pc;
  RTCDataChannel? channel;
  bool isOpen = false;
  bool disposed = false;
  RTCIceConnectionState iceState =
      RTCIceConnectionState.RTCIceConnectionStateNew;
  RTCPeerConnectionState connectionState =
      RTCPeerConnectionState.RTCPeerConnectionStateNew;
  Timer? disconnectGraceTimer;
  _IncomingWebRtcFile? incomingFile;

  bool get isActiveOrConnecting =>
      !disposed &&
      (isOpen ||
          iceState == RTCIceConnectionState.RTCIceConnectionStateChecking ||
          iceState == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          iceState == RTCIceConnectionState.RTCIceConnectionStateCompleted ||
          connectionState ==
              RTCPeerConnectionState.RTCPeerConnectionStateConnecting ||
          connectionState ==
              RTCPeerConnectionState.RTCPeerConnectionStateConnected);

  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    isOpen = false;
    disconnectGraceTimer?.cancel();
    disconnectGraceTimer = null;
    try {
      channel?.onDataChannelState = null;
      channel?.onMessage = null;
    } catch (_) {}
    try {
      pc.onIceCandidate = null;
      pc.onIceGatheringState = null;
      pc.onIceConnectionState = null;
      pc.onConnectionState = null;
      pc.onDataChannel = null;
    } catch (_) {}
    try {
      await channel?.close();
    } catch (_) {}
    try {
      await pc.close();
    } catch (_) {}
  }
}

class _ReconnectEntry {
  _ReconnectEntry({
    required this.code,
    required this.name,
    required this.isHost,
  });

  final String code;
  String name;
  final bool isHost;
  int attempt = 0;
  bool inFlight = false;
  Timer? timer;

  void cancelTimer() {
    timer?.cancel();
    timer = null;
  }
}

class _QueuedOutboundChat {
  const _QueuedOutboundChat({
    required this.messageId,
    required this.payload,
  });

  final String messageId;
  final Map<String, dynamic> payload;
}

/// Serverless WebRTC peer-to-peer service using compressed copy/paste or QR
/// Offer/Answer codes and public STUN servers — no custom signaling server needed.
class InternetP2PService {
  InternetP2PService({
    required this.bridge,
    required this.onPeerConnected,
    required this.onPeerDisconnected,
    required this.onChatMessage,
    required this.onChatAck,
    required this.onChatRead,
    required this.onChatTyping,
    required this.onTransferProgress,
    required this.onNotice,
    this.isInternetAvailable,
    this.getLocalEndpoint,
    this.probeLocalReachable,
    this.onPeerEndpointInfo,
    this.onLocalPeerDetected,
  });

  static const _iceConfig = <String, dynamic>{
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
      {'urls': 'stun:stun.cloudflare.com:3478'},
    ],
  };

  final NativeBridge bridge;
  final void Function(PeerDevice peer) onPeerConnected;
  final void Function(String peerCode) onPeerDisconnected;
  final void Function(Map<String, dynamic> event) onChatMessage;
  final void Function(String peerIp, String messageId, String status) onChatAck;
  final void Function(String peerIp, List<String> messageIds) onChatRead;
  final void Function(String peerIp, String peerName, bool isTyping) onChatTyping;
  final void Function(TransferProgress progress) onTransferProgress;
  final void Function(String message, {bool isError}) onNotice;
  final bool Function()? isInternetAvailable;
  final ({String? deviceId, String? localIp, int? localPort, String? internetCode})
      Function()? getLocalEndpoint;
  final Future<bool> Function(String ip, int port)? probeLocalReachable;
  final void Function({
    required String code,
    required String name,
    String? deviceId,
    String? localIp,
    int? localPort,
    String? internetCode,
    required bool isHost,
  })? onPeerEndpointInfo;
  final void Function({
    required String code,
    required String name,
    String? deviceId,
    required String localIp,
    required int localPort,
    String? internetCode,
  })? onLocalPeerDetected;

  bool get _hasInternet => isInternetAvailable?.call() ?? true;

  bool isPeerSessionOpen(String peerIp) {
    final s = _sessionFor(peerIp);
    return s != null && !s.disposed && s.isOpen;
  }

  bool isPeerSessionActiveOrConnecting(String peerIp) {
    final s = _sessionFor(peerIp);
    return s != null && s.isActiveOrConnecting;
  }

  /// Wakes up queued internet reconnects immediately when network returns.
  void onNetworkRestored() {
    if (!_hasInternet) return;
    for (final entry in _reconnectQueue.values.toList()) {
      if (_manuallyRemovedCodes.contains(entry.code)) continue;
      final current = _sessions[entry.code];
      if (current != null && current.isActiveOrConnecting) continue;
      entry.attempt = 0;
      entry.cancelTimer();
      _scheduleReconnect(entry.code, force: true, immediate: true);
    }
  }

  /// Ensures a paired peer has an active internet reconnect entry when local
  /// LAN is unavailable.
  void ensurePeerReconnect({
    required String code,
    required String name,
    required bool isHost,
  }) {
    final digits = normalizeNumericCode(code);
    if (!isValidNumericConnectCode(digits)) return;
    _manuallyRemovedCodes.remove(digits);
    final current = _sessions[digits];
    if (current != null && current.isActiveOrConnecting) return;
    final entry = _reconnectQueue.putIfAbsent(
      digits,
      () => _ReconnectEntry(code: digits, name: name, isHost: isHost),
    );
    entry.name = name;
    if (!_hasInternet) {
      entry.cancelTimer();
      _notifyWaitingForNetwork(digits, entry.name);
      return;
    }
    _scheduleReconnect(digits, name: name, isHost: isHost, immediate: true);
  }

  /// Closes the WebRTC session when switching a paired peer to Local LAN,
  /// without marking it manually removed so it can fail back to Internet later.
  Future<void> pausePeerSession(String peerIp) async {
    final code = _codeFromPeerIp(peerIp);
    if (code == null) return;
    _reconnectQueue.remove(code)?.cancelTimer();
    if (_activeHostCode == code) {
      _activeInviteToken++;
      _activeHostCode = null;
    }
    await _closePeerSession(code);
  }

  void _notifyWaitingForNetwork(String code, String name) {
    if (code == 'PENDING') return;
    onPeerConnected(
      PeerDevice(
        id: 'internet_$code',
        name: name,
        ip: peerIpForCode(code),
        port: 0,
        transport: 'internet',
        status: 'waiting_network',
        lastSeenMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  static const _ntfyBaseUrl = 'https://ntfy.sh';

  String _selfName = 'BeamDrop';
  _WebRtcPeerSession? _pendingOfferSession;
  int _activeInviteToken = 0;
  String? _activeHostCode;
  final Map<String, _WebRtcPeerSession> _sessions = {};
  final Map<String, _ReconnectEntry> _reconnectQueue = {};
  final Set<String> _manuallyRemovedCodes = {};
  final Set<String> _processedOfferIds = {};
  final Set<String> _processedAnswerIds = {};
  final Map<String, List<_QueuedOutboundChat>> _queuedChats = {};

  bool get hasPendingInvite => _pendingOfferSession != null;
  String? get activeHostCode => _activeHostCode;
  int get reconnectQueueCount => _reconnectQueue.length;

  static int reconnectBackoffSeconds(int attempt) {
    return switch (attempt) {
      0 => 4,
      1 => 8,
      2 => 15,
      _ => 30,
    };
  }

  static String generateNumericCode() {
    final rng = Random.secure();
    final value = 10000000 + rng.nextInt(90000000); // Always 8 digits
    return value.toString();
  }

  static String topicForCode(String rawCode, String role) {
    final digits = normalizeNumericCode(rawCode);
    final digest = sha256.convert(utf8.encode('beamdrop-v2:$role:$digits'));
    return 'bd-${digest.toString().substring(0, 24)}';
  }

  Future<void> _publishSignal(String topic, String payload) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = Uri.parse('$_ntfyBaseUrl/$topic');
      final bodyBytes = utf8.encode(payload);
      final req = await client.postUrl(uri);
      req.headers.set(HttpHeaders.contentTypeHeader, 'text/plain; charset=utf-8');
      req.headers.set('Title', 'BeamDrop');
      req.contentLength = bodyBytes.length;
      req.add(bodyBytes);
      final resp = await req.close();
      final respBody = await resp.transform(utf8.decoder).join();
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final detail = respBody.trim();
        throw HttpException(
          detail.isNotEmpty
              ? 'Relay HTTP ${resp.statusCode}: $detail'
              : 'Relay returned HTTP ${resp.statusCode}',
        );
      }
    } on SocketException catch (e) {
      throw Exception('Cannot reach signaling relay (${e.message})');
    } finally {
      client.close(force: true);
    }
  }

  String _signalIdFromJson(Map<String, dynamic> obj, String msg) {
    final rawId = (obj['id'] as String?)?.trim() ?? '';
    if (rawId.isNotEmpty) return rawId;
    return sha256.convert(utf8.encode(msg)).toString().substring(0, 16);
  }

  Future<Set<String>> _fetchSignalIds(
    String topic,
    String expectedPrefix,
  ) async {
    final ids = <String>{};
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final uri = Uri.parse('$_ntfyBaseUrl/$topic/json?poll=1&since=10m');
      final req = await client.getUrl(uri);
      final resp = await req.close();
      if (resp.statusCode == 200) {
        final body = await resp.transform(utf8.decoder).join();
        for (final rawLine in body.split('\n')) {
          final line = rawLine.trim();
          if (line.isEmpty) continue;
          try {
            final obj = jsonDecode(line) as Map<String, dynamic>;
            if (obj['event'] == 'message') {
              final msg = (obj['message'] as String?)?.trim() ?? '';
              if (msg.startsWith(expectedPrefix) ||
                  (expectedPrefix == 'BD2O:' && msg.startsWith('BD1O:')) ||
                  (expectedPrefix == 'BD2A:' && msg.startsWith('BD1A:'))) {
                ids.add(_signalIdFromJson(obj, msg));
              }
            }
          } catch (_) {}
        }
      } else {
        await resp.drain<void>();
      }
    } catch (_) {
      // Best-effort snapshot; ignore transient network errors.
    } finally {
      client.close(force: true);
    }
    return ids;
  }

  Future<({String id, String message})?> _pollLatestSignal(
    String topic,
    String expectedPrefix, {
    required Duration timeout,
    required bool Function() isCancelled,
    Set<String> excludeIds = const {},
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!isCancelled() && DateTime.now().isBefore(deadline)) {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      try {
        final uri = Uri.parse('$_ntfyBaseUrl/$topic/json?poll=1&since=10m');
        final req = await client.getUrl(uri);
        final resp = await req.close();
        if (resp.statusCode == 200) {
          final body = await resp.transform(utf8.decoder).join();
          final lines = body.split('\n');
          for (var i = lines.length - 1; i >= 0; i--) {
            final line = lines[i].trim();
            if (line.isEmpty) continue;
            try {
              final obj = jsonDecode(line) as Map<String, dynamic>;
              if (obj['event'] == 'message') {
                final msg = (obj['message'] as String?)?.trim() ?? '';
                if (msg.startsWith(expectedPrefix) ||
                    (expectedPrefix == 'BD2O:' && msg.startsWith('BD1O:')) ||
                    (expectedPrefix == 'BD2A:' && msg.startsWith('BD1A:'))) {
                  final id = _signalIdFromJson(obj, msg);
                  if (excludeIds.contains(id)) continue;
                  return (id: id, message: msg);
                }
              }
            } catch (_) {}
          }
        } else {
          await resp.drain<void>();
        }
      } catch (_) {
        // Transient network hiccup; retry until deadline.
      } finally {
        client.close(force: true);
      }
      if (!isCancelled()) {
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      }
    }
    return null;
  }

  /// Publishes a compact WebRTC offer under the persistent [fixedCode] (8 digits)
  /// so the code never changes unless the user explicitly clicks "New Code".
  /// Automatically restarts polling when idle or after transient failures.
  Future<String> startNumericInvite({
    required String fixedCode,
    required String selfName,
    required void Function(String status) onStatus,
    required void Function(String peerName) onConnected,
    required void Function(String error) onError,
    bool isReconnect = false,
  }) async {
    final digits = normalizeNumericCode(fixedCode);
    final codeToUse =
        isValidNumericConnectCode(digits) ? digits : generateNumericCode();
    _manuallyRemovedCodes.remove(codeToUse);
    if (isReconnect && (_sessions[codeToUse]?.isActiveOrConnecting ?? false)) {
      debugPrint('[P2P] Host skip reconnect for $codeToUse (already active/connecting)');
      return codeToUse;
    }
    _activeHostCode = codeToUse;
    _reconnectQueue[codeToUse]?.cancelTimer();

    final token = ++_activeInviteToken;
    bool isCancelled() => token != _activeInviteToken;

    final entry = _reconnectQueue.putIfAbsent(
      codeToUse,
      () => _ReconnectEntry(
        code: codeToUse,
        name: 'Internet Peer',
        isHost: true,
      ),
    );
    entry.cancelTimer();

    if (!_hasInternet) {
      onStatus('Waiting for internet connection...');
      _notifyWaitingForNetwork(codeToUse, entry.name);
      return codeToUse;
    }

    onStatus('Publishing invite...');
    // Snapshot any older answers on the topic before publishing our new offer so
    // stale answers from previous sessions are never replayed.
    final answerTopic = topicForCode(codeToUse, 'answer');
    final existingAnswerIds = await _fetchSignalIds(answerTopic, _answerPrefix);
    _processedAnswerIds.addAll(existingAnswerIds);
    if (isCancelled()) return codeToUse;

    final offerCode = await createOfferInvite(
      selfCode: codeToUse,
      selfName: selfName,
      exactSdp: true,
    );
    if (isCancelled()) return codeToUse;

    await _publishSignal(topicForCode(codeToUse, 'offer'), offerCode);
    if (isCancelled()) return codeToUse;
    debugPrint('[P2P] Host published fresh offer for $codeToUse (ignored ${existingAnswerIds.length} old answers)');

    onStatus('Waiting for peer to enter code...');
    unawaited(() async {
      while (!isCancelled()) {
        if (!_hasInternet) {
          onStatus('Waiting for internet connection...');
          _notifyWaitingForNetwork(codeToUse, entry.name);
          return;
        }
        try {
          if (_sessions[codeToUse]?.isActiveOrConnecting ?? false) {
            debugPrint('[P2P] Host stopping answer poll for $codeToUse (session active)');
            return;
          }
          final answer = await _pollLatestSignal(
            answerTopic,
            _answerPrefix,
            timeout: const Duration(minutes: 2),
            isCancelled: () => isCancelled() || !_hasInternet,
            excludeIds: _processedAnswerIds,
          );
          if (isCancelled()) return;
          if (!_hasInternet) {
            onStatus('Waiting for internet connection...');
            _notifyWaitingForNetwork(codeToUse, entry.name);
            return;
          }
          if (_sessions[codeToUse]?.isActiveOrConnecting ?? false) {
            debugPrint('[P2P] Host stopping answer poll for $codeToUse after poll (session active)');
            return;
          }
          if (answer == null) {
            onStatus('Still waiting on same code...');
            final refreshedOffer = await createOfferInvite(
              selfCode: codeToUse,
              selfName: selfName,
              exactSdp: true,
            );
            if (!isCancelled()) {
              await _publishSignal(
                topicForCode(codeToUse, 'offer'),
                refreshedOffer,
              );
              debugPrint('[P2P] Host refreshed offer for $codeToUse');
            }
            continue;
          }
          _processedAnswerIds.add(answer.id);
          debugPrint('[P2P] Host received fresh answer ${answer.id} for $codeToUse');
          onStatus('Peer found! Connecting...');
          final packet = WebRtcSignalPacket.decode(answer.message);
          if (packet != null) {
            onPeerEndpointInfo?.call(
              code: codeToUse,
              name: packet.name,
              deviceId: packet.deviceId,
              localIp: packet.localIp,
              localPort: packet.localPort,
              internetCode: packet.internetCode ?? codeToUse,
              isHost: true,
            );
          }
          await completeOfferWithAnswer(answer.message);
          if (!isCancelled()) {
            onConnected(packet?.name ?? 'Internet Peer');
          }
          return;
        } catch (e) {
          if (isCancelled()) return;
          debugPrint('[P2P] Host poll/answer error for $codeToUse: $e');
          onStatus('Retrying connection on same code...');
          await Future<void>.delayed(const Duration(seconds: 4));
        }
      }
    }());

    return codeToUse;
  }

  /// Joins a peer using their 7–10 digit connection code via ntfy.sh and
  /// queues automatic reconnect attempts if the connection fails.
  /// If both devices are reachable on the same local network, connects directly
  /// over local TCP instead of WebRTC.
  Future<void> joinByNumericCode({
    required String rawCode,
    required String selfCode,
    required String selfName,
    required void Function(String status) onStatus,
    bool isReconnect = false,
  }) async {
    final digits = normalizeNumericCode(rawCode);
    if (!isValidNumericConnectCode(digits)) {
      throw const FormatException('Enter a 7 to 10 digit number.');
    }
    _manuallyRemovedCodes.remove(digits);
    if (isReconnect && (_sessions[digits]?.isActiveOrConnecting ?? false)) {
      debugPrint('[P2P] Joiner skip reconnect for $digits (already active/connecting)');
      return;
    }
    final entry = _reconnectQueue.putIfAbsent(
      digits,
      () => _ReconnectEntry(
        code: digits,
        name: formatNumericCode(digits),
        isHost: false,
      ),
    );
    entry.cancelTimer();

    if (!_hasInternet) {
      onStatus('Waiting for internet connection...');
      _notifyWaitingForNetwork(digits, entry.name);
      throw Exception('No internet connection — waiting to reconnect.');
    }

    onStatus('Looking up code ${formatNumericCode(digits)}...');
    final offer = await _pollLatestSignal(
      topicForCode(digits, 'offer'),
      _invitePrefix,
      timeout: const Duration(seconds: 25),
      isCancelled: () =>
          !_hasInternet ||
          _manuallyRemovedCodes.contains(digits) ||
          (isReconnect && (_sessions[digits]?.isActiveOrConnecting ?? false)),
      excludeIds: isReconnect ? _processedOfferIds : const {},
    );
    if (_manuallyRemovedCodes.contains(digits) ||
        (isReconnect && (_sessions[digits]?.isActiveOrConnecting ?? false))) {
      return;
    }
    if (!_hasInternet) {
      _notifyWaitingForNetwork(digits, entry.name);
      throw Exception('No internet connection — waiting to reconnect.');
    }
    if (offer == null) {
      throw Exception('Code not found or expired. Check the number and retry.');
    }
    debugPrint('[P2P] Joiner fetched offer ${offer.id} for $digits (isReconnect=$isReconnect)');

    final offerPacket = WebRtcSignalPacket.decode(offer.message);
    if (offerPacket != null) {
      onPeerEndpointInfo?.call(
        code: digits,
        name: offerPacket.name,
        deviceId: offerPacket.deviceId,
        localIp: offerPacket.localIp,
        localPort: offerPacket.localPort,
        internetCode: digits,
        isHost: false,
      );

      // Prefer local LAN TCP when both devices are on the same network and
      // directly reachable.
      final remoteLocalIp = offerPacket.localIp;
      final remoteLocalPort = offerPacket.localPort ?? 45454;
      if (remoteLocalIp != null &&
          remoteLocalIp.isNotEmpty &&
          remoteLocalIp != '0.0.0.0' &&
          probeLocalReachable != null) {
        onStatus('Checking local network...');
        final reachable = await probeLocalReachable!(
          remoteLocalIp,
          remoteLocalPort,
        );
        if (reachable) {
          _processedOfferIds.add(offer.id);
          debugPrint('[P2P] Same local network detected! Using TCP $remoteLocalIp:$remoteLocalPort');
          onStatus('Same network found! Connecting locally...');
          onLocalPeerDetected?.call(
            code: digits,
            name: offerPacket.name,
            deviceId: offerPacket.deviceId,
            localIp: remoteLocalIp,
            localPort: remoteLocalPort,
            internetCode: digits,
          );
          return;
        }
      }
    }

    onStatus('Creating direct P2P link...');
    final answerCode = await acceptOfferInvite(
      inviteCode: offer.message,
      selfCode: digits,
      selfName: selfName,
      exactSdp: true,
    );

    onStatus('Sending confirmation...');
    await _publishSignal(topicForCode(digits, 'answer'), answerCode);
    _processedOfferIds.add(offer.id);
    debugPrint('[P2P] Joiner published answer for offer ${offer.id} ($digits)');
    onStatus('Connecting over WebRTC...');
  }

  Future<void> cancelPendingInvite() async {
    _activeInviteToken++;
    final hostCode = _activeHostCode;
    _activeHostCode = null;
    if (hostCode != null) {
      _reconnectQueue.remove(hostCode)?.timer?.cancel();
    }
    if (_pendingOfferSession != null) {
      await _pendingOfferSession!.dispose();
      _pendingOfferSession = null;
    }
  }

  static String peerIpForCode(String code) => 'webrtc:${normalizePairCode(code)}';

  static String? _codeFromPeerIp(String peerIp) {
    if (!peerIp.startsWith('webrtc:')) return null;
    final code = normalizePairCode(peerIp.substring(7));
    return code.isEmpty ? null : code;
  }

  String _mergeGatheredCandidates(String baseSdp, List<String> extraCandidates) {
    final existing = baseSdp.trimRight();
    final buffer = StringBuffer(existing);
    if (existing.isNotEmpty) buffer.write('\r\n');
    for (final line in extraCandidates) {
      final cleaned = line.trim();
      if (cleaned.isEmpty) continue;
      final normalized =
          cleaned.startsWith('a=') ? cleaned : 'a=$cleaned';
      if (!existing.contains(normalized)) {
        buffer.write('$normalized\r\n');
      }
    }
    return buffer.toString();
  }

  /// Creates a serverless WebRTC offer invite code (`BD2O:...`) containing
  /// the SDP offer plus gathered ICE candidates.
  Future<String> createOfferInvite({
    required String selfCode,
    required String selfName,
    bool exactSdp = false,
  }) async {
    _selfName = selfName;
    if (_pendingOfferSession != null) {
      await _pendingOfferSession!.dispose();
      _pendingOfferSession = null;
    }

    final pc = await createPeerConnection(_iceConfig);
    final gatheringDone = Completer<void>();
    final gatheredLines = <String>[];
    var gotSrflx = false;
    Timer? earlyDoneTimer;

    pc.onIceCandidate = (candidate) {
      final line = candidate.candidate;
      if (line == null || line.isEmpty) {
        if (!gatheringDone.isCompleted) gatheringDone.complete();
        return;
      }
      gatheredLines.add(line);
      if (line.contains('typ srflx') && !gotSrflx) {
        gotSrflx = true;
        earlyDoneTimer?.cancel();
        earlyDoneTimer = Timer(const Duration(seconds: 2), () {
          if (!gatheringDone.isCompleted) gatheringDone.complete();
        });
      }
    };
    pc.onIceGatheringState = (state) {
      if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
          !gatheringDone.isCompleted) {
        gatheringDone.complete();
      }
    };

    const tempKey = 'PENDING';
    final session = _WebRtcPeerSession(
      code: tempKey,
      name: 'Internet Peer',
      pc: pc,
    );
    _pendingOfferSession = session;

    final init = RTCDataChannelInit()..ordered = true;
    final channel = await pc.createDataChannel('beamdrop', init);
    _bindDataChannel(session, channel);

    final offer = await pc.createOffer({
      'offerToReceiveAudio': false,
      'offerToReceiveVideo': false,
    });
    await pc.setLocalDescription(offer);
    await _waitForIceGathering(gatheringDone);
    earlyDoneTimer?.cancel();

    final local = await pc.getLocalDescription();
    final mergedSdp = _mergeGatheredCandidates(
      local?.sdp ?? offer.sdp ?? '',
      gatheredLines,
    );
    final ep = getLocalEndpoint?.call();
    final packet = WebRtcSignalPacket(
      kind: 'offer',
      code: normalizePairCode(selfCode),
      name: selfName,
      sdp: mergedSdp,
      type: local?.type ?? offer.type ?? 'offer',
      deviceId: ep?.deviceId,
      localIp: ep?.localIp,
      localPort: ep?.localPort,
      internetCode: ep?.internetCode,
    );
    return exactSdp ? packet.encodeExact() : packet.encode();
  }

  /// Accepts a peer's `BD2O:...` or `BD1O:...` invite code and returns a
  /// `BD2A:...` / `BD1A:...` answer code to send back to the inviter.
  Future<String> acceptOfferInvite({
    required String inviteCode,
    required String selfCode,
    required String selfName,
    bool exactSdp = false,
  }) async {
    _selfName = selfName;
    final packet = WebRtcSignalPacket.decode(inviteCode);
    if (packet == null || packet.kind != 'offer') {
      throw const FormatException('Invalid invite code. Expected a BD2O: code.');
    }

    final peerCode = packet.code;
    _reconnectQueue[peerCode]?.cancelTimer();
    await _closePeerSession(peerCode);

    final pc = await createPeerConnection(_iceConfig);
    final gatheringDone = Completer<void>();
    final gatheredLines = <String>[];
    var gotSrflx = false;
    Timer? earlyDoneTimer;

    pc.onIceCandidate = (candidate) {
      final line = candidate.candidate;
      if (line == null || line.isEmpty) {
        if (!gatheringDone.isCompleted) gatheringDone.complete();
        return;
      }
      gatheredLines.add(line);
      if (line.contains('typ srflx') && !gotSrflx) {
        gotSrflx = true;
        earlyDoneTimer?.cancel();
        earlyDoneTimer = Timer(const Duration(seconds: 2), () {
          if (!gatheringDone.isCompleted) gatheringDone.complete();
        });
      }
    };
    pc.onIceGatheringState = (state) {
      if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
          !gatheringDone.isCompleted) {
        gatheringDone.complete();
      }
    };

    final session = _WebRtcPeerSession(
      code: peerCode,
      name: packet.name,
      pc: pc,
    );
    _sessions[peerCode] = session;
    _notifyPeerState(session, status: 'connecting');

    pc.onDataChannel = (channel) => _bindDataChannel(session, channel);
    pc.onIceConnectionState = (state) => _handleIceState(session, state);
    pc.onConnectionState = (state) => _handleConnectionState(session, state);

    await pc.setRemoteDescription(
      RTCSessionDescription(packet.sdp, packet.type),
    );
    final answer = await pc.createAnswer();
    await pc.setLocalDescription(answer);
    await _waitForIceGathering(gatheringDone);
    earlyDoneTimer?.cancel();

    final local = await pc.getLocalDescription();
    final mergedSdp = _mergeGatheredCandidates(
      local?.sdp ?? answer.sdp ?? '',
      gatheredLines,
    );
    final ep = getLocalEndpoint?.call();
    final response = WebRtcSignalPacket(
      kind: 'answer',
      code: normalizePairCode(selfCode),
      name: selfName,
      sdp: mergedSdp,
      type: local?.type ?? answer.type ?? 'answer',
      deviceId: ep?.deviceId,
      localIp: ep?.localIp,
      localPort: ep?.localPort,
      internetCode: ep?.internetCode,
    );
    return exactSdp ? response.encodeExact() : response.encode();
  }

  /// Completes a pending invite created by [createOfferInvite] using the
  /// peer's `BD1A:...` answer code.
  Future<void> completeOfferWithAnswer(String answerCode) async {
    final pending = _pendingOfferSession;
    if (pending == null) {
      throw StateError('Create an invite code first before pasting an answer.');
    }
    final packet = WebRtcSignalPacket.decode(answerCode);
    if (packet == null || packet.kind != 'answer') {
      throw const FormatException('Invalid answer code. Expected a BD1A: code.');
    }

    _pendingOfferSession = null;
    _reconnectQueue[packet.code]?.cancelTimer();
    await _closePeerSession(packet.code);

    final promoted = _WebRtcPeerSession(
      code: packet.code,
      name: packet.name,
      pc: pending.pc,
    )..channel = pending.channel;
    _sessions[packet.code] = promoted;
    _notifyPeerState(promoted, status: 'connecting');

    if (promoted.channel != null) {
      _bindDataChannel(promoted, promoted.channel!);
    }
    promoted.pc.onIceConnectionState = (state) => _handleIceState(promoted, state);
    promoted.pc.onConnectionState =
        (state) => _handleConnectionState(promoted, state);

    await promoted.pc.setRemoteDescription(
      RTCSessionDescription(packet.sdp, packet.type),
    );
  }

  void _notifyPeerState(_WebRtcPeerSession session, {required String status}) {
    if (session.code == 'PENDING') return;
    onPeerConnected(
      PeerDevice(
        id: 'internet_${session.code}',
        name: session.name,
        ip: peerIpForCode(session.code),
        port: 0,
        transport: 'internet',
        status: status,
        lastSeenMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  bool _isCurrentSession(_WebRtcPeerSession session) =>
      !session.disposed && identical(_sessions[session.code], session);

  void _markSessionConnected(_WebRtcPeerSession session) {
    if (!_isCurrentSession(session)) return;
    session.disconnectGraceTimer?.cancel();
    session.disconnectGraceTimer = null;
    final wasOpen = session.isOpen;
    session.isOpen = true;
    final entry = _reconnectQueue[session.code];
    if (entry != null) {
      entry.attempt = 0;
      entry.cancelTimer();
    }
    if (!wasOpen) {
      debugPrint('[P2P] Session CONNECTED for ${session.code} (${session.name})');
      _notifyPeerState(session, status: 'connected');
      unawaited(_sendHello(session));
    } else {
      _notifyPeerState(session, status: 'connected');
    }
    unawaited(_flushQueuedMessages(session));
  }

  Future<void> _sendHello(_WebRtcPeerSession session) async {
    try {
      final ep = getLocalEndpoint?.call();
      await session.channel?.send(
        RTCDataChannelMessage(
          jsonEncode({
            'type': 'hello',
            'name': _selfName,
            if (ep?.deviceId != null && ep!.deviceId!.isNotEmpty)
              'deviceId': ep.deviceId,
            if (ep?.localIp != null &&
                ep!.localIp!.isNotEmpty &&
                ep.localIp != '0.0.0.0')
              'localIp': ep.localIp,
            if (ep?.localPort != null && ep!.localPort! > 0)
              'localPort': ep.localPort,
            if (ep?.internetCode != null && ep!.internetCode!.isNotEmpty)
              'internetCode': ep.internetCode,
          }),
        ),
      );
    } catch (_) {
      // Ignore if channel not yet writable
    }
  }

  void _handleIceState(_WebRtcPeerSession session, RTCIceConnectionState state) {
    if (!_isCurrentSession(session)) return;
    session.iceState = state;
    debugPrint('[P2P] ICE ${session.code}: $state (ch=${session.channel?.state})');

    if (state == RTCIceConnectionState.RTCIceConnectionStateChecking) {
      session.disconnectGraceTimer?.cancel();
      session.disconnectGraceTimer = null;
      _reconnectQueue[session.code]?.cancelTimer();
    } else if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
        state == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
      session.disconnectGraceTimer?.cancel();
      session.disconnectGraceTimer = null;
      final entry = _reconnectQueue[session.code];
      if (entry != null) {
        entry.attempt = 0;
        entry.cancelTimer();
      }
      if (session.channel?.state == RTCDataChannelState.RTCDataChannelOpen) {
        _markSessionConnected(session);
      } else {
        // On Android flutter_webrtc, DataChannel state can flip slightly after ICE.
        for (final delayMs in const [500, 1500]) {
          Future<void>.delayed(Duration(milliseconds: delayMs), () {
            if (_isCurrentSession(session) &&
                session.channel?.state ==
                    RTCDataChannelState.RTCDataChannelOpen) {
              _markSessionConnected(session);
            }
          });
        }
      }
    } else if (state ==
        RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
      // Cellular networks briefly blink disconnected; give ICE a grace period
      // before tearing down and reconnecting.
      session.disconnectGraceTimer ??= Timer(const Duration(seconds: 8), () {
        session.disconnectGraceTimer = null;
        if (_isCurrentSession(session) &&
            session.iceState ==
                RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
          debugPrint('[P2P] ICE grace expired for ${session.code}, reconnecting');
          _queueReconnect(session);
        }
      });
    } else if (state == RTCIceConnectionState.RTCIceConnectionStateFailed) {
      session.disconnectGraceTimer?.cancel();
      session.disconnectGraceTimer = null;
      _queueReconnect(session);
    } else if (state == RTCIceConnectionState.RTCIceConnectionStateClosed) {
      session.disconnectGraceTimer?.cancel();
      session.disconnectGraceTimer = null;
      if (!_manuallyRemovedCodes.contains(session.code)) {
        _queueReconnect(session);
      } else {
        unawaited(_closePeerSession(session.code));
      }
    }
  }

  void _handleConnectionState(
    _WebRtcPeerSession session,
    RTCPeerConnectionState state,
  ) {
    if (!_isCurrentSession(session)) return;
    session.connectionState = state;
    debugPrint('[P2P] PC ${session.code}: $state (ch=${session.channel?.state})');

    if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnecting) {
      session.disconnectGraceTimer?.cancel();
      session.disconnectGraceTimer = null;
      _reconnectQueue[session.code]?.cancelTimer();
    } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
      session.disconnectGraceTimer?.cancel();
      session.disconnectGraceTimer = null;
      if (session.channel?.state == RTCDataChannelState.RTCDataChannelOpen) {
        _markSessionConnected(session);
      }
    } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
      session.disconnectGraceTimer?.cancel();
      session.disconnectGraceTimer = null;
      _queueReconnect(session);
    } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
      session.disconnectGraceTimer?.cancel();
      session.disconnectGraceTimer = null;
      if (!_manuallyRemovedCodes.contains(session.code)) {
        _queueReconnect(session);
      } else {
        unawaited(_closePeerSession(session.code));
      }
    }
  }

  void _queueReconnect(_WebRtcPeerSession session) {
    if (!_isCurrentSession(session)) return;
    final code = session.code;
    if (code == 'PENDING' || _manuallyRemovedCodes.contains(code)) return;

    session.isOpen = false;
    _notifyPeerState(session, status: 'reconnecting');
    _scheduleReconnect(
      code,
      name: session.name,
      isHost: _activeHostCode == code,
      force: true,
    );
  }

  void _scheduleReconnect(
    String code, {
    String? name,
    bool? isHost,
    bool force = false,
    bool immediate = false,
  }) {
    if (code == 'PENDING' || _manuallyRemovedCodes.contains(code)) return;
    if (!force && (_sessions[code]?.isActiveOrConnecting ?? false)) return;

    final existing = _reconnectQueue.putIfAbsent(
      code,
      () => _ReconnectEntry(
        code: code,
        name: name ?? formatNumericCode(code),
        isHost: isHost ?? (_activeHostCode == code),
      ),
    );
    if (name != null && name.isNotEmpty) existing.name = name;
    if (!_hasInternet) {
      existing.cancelTimer();
      debugPrint('[P2P] No internet; waiting to reconnect $code');
      _notifyWaitingForNetwork(code, existing.name);
      return;
    }
    if (existing.timer != null || existing.inFlight) return;

    final delaySec = immediate ? 0 : reconnectBackoffSeconds(existing.attempt);
    if (!immediate) {
      existing.attempt = (existing.attempt + 1).clamp(0, 6);
    }
    debugPrint('[P2P] Scheduling reconnect for $code in ${delaySec}s (isHost=${existing.isHost}, attempt=${existing.attempt})');
    existing.timer = Timer(Duration(seconds: delaySec), () async {
      existing.timer = null;
      if (_manuallyRemovedCodes.contains(code)) return;
      if (!_hasInternet) {
        _notifyWaitingForNetwork(code, existing.name);
        return;
      }
      final current = _sessions[code];
      if (current != null && current.isActiveOrConnecting) {
        debugPrint('[P2P] Reconnect aborted for $code (session active/connecting)');
        return;
      }
      if (current != null &&
          current.channel?.state == RTCDataChannelState.RTCDataChannelOpen) {
        _markSessionConnected(current);
        return;
      }

      existing.inFlight = true;
      try {
        if (existing.isHost) {
          await startNumericInvite(
            fixedCode: code,
            selfName: _selfName,
            onStatus: (_) {},
            onConnected: (_) {},
            onError: (_) {},
            isReconnect: true,
          );
        } else {
          await joinByNumericCode(
            rawCode: code,
            selfCode: code,
            selfName: _selfName,
            onStatus: (_) {},
            isReconnect: true,
          );
        }
      } catch (e) {
        debugPrint('[P2P] Reconnect attempt failed for $code: $e');
        existing.inFlight = false;
        _scheduleReconnect(code);
        return;
      } finally {
        existing.inFlight = false;
      }
    });
  }

  Future<void> _flushQueuedMessages(_WebRtcPeerSession session) async {
    final peerIp = peerIpForCode(session.code);
    final pending = _queuedChats.remove(peerIp);
    if (pending == null || pending.isEmpty || session.channel == null) return;
    for (final item in pending) {
      try {
        await session.channel!.send(
          RTCDataChannelMessage(jsonEncode(item.payload)),
        );
        onChatAck(peerIp, item.messageId, 'sent');
      } catch (_) {
        _queuedChats.putIfAbsent(peerIp, () => []).add(item);
        break;
      }
    }
  }

  Future<void> disconnectAll() async {
    _activeInviteToken++;
    for (final entry in _reconnectQueue.values) {
      entry.timer?.cancel();
    }
    _reconnectQueue.clear();
    _queuedChats.clear();
    if (_pendingOfferSession != null) {
      await _pendingOfferSession!.dispose();
      _pendingOfferSession = null;
    }
    final active = _sessions.values.toList();
    _sessions.clear();
    for (final session in active) {
      await session.dispose();
      onPeerDisconnected(session.code);
    }
  }

  Future<void> disconnectPeer(String peerIp) async {
    final code = _codeFromPeerIp(peerIp);
    if (code != null) {
      _manuallyRemovedCodes.add(code);
      _reconnectQueue.remove(code)?.timer?.cancel();
      _queuedChats.remove(peerIp);
      if (_activeHostCode == code) {
        _activeInviteToken++;
        _activeHostCode = null;
      }
      await _closePeerSession(code);
    }
  }

  Future<void> _waitForIceGathering(Completer<void> done) async {
    try {
      await done.future.timeout(const Duration(seconds: 6));
    } on TimeoutException {
      // Proceed with whatever candidates were gathered so far.
    }
  }

  Future<({bool ok, String status, String? error})> sendChatMessage({
    required String peerIp,
    required String messageId,
    required String text,
    String? groupId,
    String? groupName,
    List<GroupMember>? groupMembers,
  }) async {
    final payload = <String, dynamic>{
      'type': 'chat',
      'id': messageId,
      'text': text,
      'senderName': _selfName,
      'timestampMs': DateTime.now().millisecondsSinceEpoch,
      'groupId': ?groupId,
      'groupName': ?groupName,
      if (groupMembers != null && groupMembers.isNotEmpty)
        'groupMembers': groupMembers.map((m) => m.toMap()).toList(),
    };
    final session = _sessionFor(peerIp);
    final code = _codeFromPeerIp(peerIp);
    if (session == null || !session.isOpen || session.channel == null) {
      if (code != null &&
          (_sessions.containsKey(code) || _reconnectQueue.containsKey(code))) {
        _queuedChats
            .putIfAbsent(peerIp, () => [])
            .add(_QueuedOutboundChat(messageId: messageId, payload: payload));
        return (ok: true, status: 'sending', error: null);
      }
      return (
        ok: false,
        status: 'failed',
        error: 'Internet peer is not connected',
      );
    }
    try {
      await session.channel!.send(RTCDataChannelMessage(jsonEncode(payload)));
      return (ok: true, status: 'sent', error: null);
    } catch (_) {
      _queuedChats
          .putIfAbsent(peerIp, () => [])
          .add(_QueuedOutboundChat(messageId: messageId, payload: payload));
      _queueReconnect(session);
      return (ok: true, status: 'sending', error: null);
    }
  }

  Future<void> sendChatRead(String peerIp, List<String> messageIds) async {
    final session = _sessionFor(peerIp);
    if (session == null || !session.isOpen || session.channel == null) return;
    try {
      await session.channel!.send(
        RTCDataChannelMessage(
          jsonEncode({'type': 'chat_read', 'messageIds': messageIds}),
        ),
      );
    } catch (_) {}
  }

  Future<void> sendChatTyping(String peerIp, bool isTyping) async {
    final session = _sessionFor(peerIp);
    if (session == null || !session.isOpen || session.channel == null) return;
    try {
      await session.channel!.send(
        RTCDataChannelMessage(
          jsonEncode({'type': 'chat_typing', 'isTyping': isTyping}),
        ),
      );
    } catch (_) {}
  }

  Future<void> sendItems(PeerDevice peer, List<ShareItem> items) async {
    final session = _sessionFor(peer.ip);
    if (session == null || !session.isOpen || session.channel == null) {
      onNotice('${peer.name} is not connected over WebRTC', isError: true);
      return;
    }

    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final batchId = 'rtc_${DateTime.now().microsecondsSinceEpoch}_$i';
      final startMs = DateTime.now().millisecondsSinceEpoch;
      var sentBytes = 0;
      var totalSize = item.size;
      var offset = 0;

      try {
        await session.channel!.send(
          RTCDataChannelMessage(
            jsonEncode({
              'type': 'file_meta',
              'batchId': batchId,
              'name': item.name,
              'mimeType': item.mimeType,
              'kind': item.kind,
              'size': item.size,
              'timestampMs': startMs,
            }),
          ),
        );

        while (true) {
          final chunk = await bridge.readShareItemChunk(
            uriOrPath: item.uriOrPath,
            packageName: item.packageName,
            offset: offset,
            length: 16384,
          );
          if (!chunk.ok) {
            throw Exception(chunk.error ?? 'Failed to read ${item.name}');
          }
          if (chunk.totalSize > 0) {
            totalSize = chunk.totalSize;
          }
          if (chunk.eof || chunk.bytes.isEmpty) break;

          while ((session.channel!.bufferedAmount ?? 0) > 1024 * 1024) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
          await session.channel!.send(
            RTCDataChannelMessage.fromBinary(chunk.bytes),
          );
          offset += chunk.bytes.length;
          sentBytes += chunk.bytes.length;

          final elapsedSec =
              (DateTime.now().millisecondsSinceEpoch - startMs) / 1000.0;
          final speed = elapsedSec > 0.05 ? (sentBytes / elapsedSec).round() : 0;
          final progress =
              totalSize > 0 ? (sentBytes / totalSize).clamp(0.0, 1.0) : 0.0;
          onTransferProgress(
            TransferProgress(
              batchId: batchId,
              direction: 'send',
              peerName: peer.name,
              peerIp: peer.ip,
              status: 'transferring',
              itemName: item.name,
              itemIndex: i,
              itemCount: items.length,
              bytesTransferred: sentBytes,
              totalBytes: totalSize,
              progress: progress,
              speedBps: speed,
              etaSeconds: speed > 0 && totalSize > sentBytes
                  ? ((totalSize - sentBytes) ~/ speed)
                  : 0,
              verified: false,
            ),
          );
        }

        await session.channel!.send(
          RTCDataChannelMessage(
            jsonEncode({'type': 'file_end', 'batchId': batchId}),
          ),
        );

        await bridge.recordExternalTransfer(
          batchId: batchId,
          direction: 'sent',
          peerName: peer.name,
          peerIp: peer.ip,
          name: item.name,
          kind: item.kind,
          size: sentBytes,
          mimeType: item.mimeType,
          savedPath: item.uriOrPath,
        );

        onTransferProgress(
          TransferProgress(
            batchId: batchId,
            direction: 'send',
            peerName: peer.name,
            peerIp: peer.ip,
            status: 'completed',
            itemName: item.name,
            itemIndex: i + 1,
            itemCount: items.length,
            bytesTransferred: sentBytes,
            totalBytes: totalSize > 0 ? totalSize : sentBytes,
            progress: 1.0,
            speedBps: 0,
            etaSeconds: 0,
            verified: false,
          ),
        );
      } catch (e) {
        onTransferProgress(
          TransferProgress(
            batchId: batchId,
            direction: 'send',
            peerName: peer.name,
            peerIp: peer.ip,
            status: 'failed',
            itemName: item.name,
            itemIndex: i,
            itemCount: items.length,
            bytesTransferred: sentBytes,
            totalBytes: totalSize,
            progress: 0,
            speedBps: 0,
            etaSeconds: 0,
            verified: false,
            error: '$e',
          ),
        );
        onNotice('WebRTC send failed: $e', isError: true);
      }
    }
  }

  _WebRtcPeerSession? _sessionFor(String peerIp) {
    final code = _codeFromPeerIp(peerIp);
    return code == null ? null : _sessions[code];
  }

  void _bindDataChannel(_WebRtcPeerSession session, RTCDataChannel channel) {
    session.channel = channel;
    if (session.code != 'PENDING' &&
        _isCurrentSession(session) &&
        channel.state == RTCDataChannelState.RTCDataChannelOpen) {
      _markSessionConnected(session);
    }
    channel.onDataChannelState = (state) {
      if (session.code == 'PENDING' || !_isCurrentSession(session)) return;
      debugPrint('[P2P] DC ${session.code}: $state');
      if (state == RTCDataChannelState.RTCDataChannelOpen) {
        _markSessionConnected(session);
      } else if (state == RTCDataChannelState.RTCDataChannelClosed) {
        if (!_manuallyRemovedCodes.contains(session.code)) {
          _queueReconnect(session);
        } else {
          unawaited(_closePeerSession(session.code));
        }
      }
    };

    channel.onMessage = (message) {
      if (session.code != 'PENDING' && _isCurrentSession(session)) {
        unawaited(_handleDataMessage(session, message));
      }
    };

    // Some Android builds populate channel.state asynchronously after onDataChannel.
    if (session.code != 'PENDING') {
      Future<void>.delayed(const Duration(milliseconds: 250), () {
        if (_isCurrentSession(session) &&
            !session.isOpen &&
            channel.state == RTCDataChannelState.RTCDataChannelOpen) {
          _markSessionConnected(session);
        }
      });
    }
  }

  Future<void> _handleDataMessage(
    _WebRtcPeerSession session,
    RTCDataChannelMessage message,
  ) async {
    // Receiving any frame proves the DataChannel is live on this side.
    if (!session.isOpen) {
      _markSessionConnected(session);
    }
    final peerIp = peerIpForCode(session.code);
    if (message.isBinary) {
      final incoming = session.incomingFile;
      if (incoming == null) return;
      final ok = await bridge.appendTempFileBytes(
        tempPath: incoming.tempPath,
        bytes: message.binary,
      );
      if (!ok) return;
      incoming.receivedBytes += message.binary.length;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - incoming.lastEmitMs >= 120) {
        incoming.lastEmitMs = now;
        final elapsedSec = (now - incoming.startMs) / 1000.0;
        final speed =
            elapsedSec > 0.05 ? (incoming.receivedBytes / elapsedSec).round() : 0;
        onTransferProgress(
          TransferProgress(
            batchId: incoming.batchId,
            direction: 'receive',
            peerName: incoming.peerName,
            peerIp: incoming.peerIp,
            status: 'transferring',
            itemName: incoming.name,
            itemIndex: 0,
            itemCount: 1,
            bytesTransferred: incoming.receivedBytes,
            totalBytes: incoming.totalSize,
            progress: incoming.totalSize > 0
                ? (incoming.receivedBytes / incoming.totalSize).clamp(0.0, 1.0)
                : 0.0,
            speedBps: speed,
            etaSeconds: speed > 0 && incoming.totalSize > incoming.receivedBytes
                ? ((incoming.totalSize - incoming.receivedBytes) ~/ speed)
                : 0,
            verified: false,
          ),
        );
      }
      return;
    }

    Map<String, dynamic> data;
    try {
      data = Map<String, dynamic>.from(jsonDecode(message.text) as Map);
    } catch (_) {
      return;
    }

    switch (data['type']) {
      case 'hello':
        final remoteName = (data['name'] as String?)?.trim();
        if (remoteName != null && remoteName.isNotEmpty) {
          session.name = remoteName;
        }
        onPeerEndpointInfo?.call(
          code: session.code,
          name: session.name,
          deviceId: (data['deviceId'] as String?)?.trim(),
          localIp: (data['localIp'] as String?)?.trim(),
          localPort: (data['localPort'] as num?)?.toInt(),
          internetCode: (data['internetCode'] as String?)?.trim(),
          isHost: _activeHostCode == session.code,
        );
        _markSessionConnected(session);
        break;
      case 'chat':
        final msgId = (data['id'] as String?) ?? '';
        final senderName = (data['senderName'] as String?) ?? session.name;
        session.name = senderName;
        onChatMessage({
          'id': msgId,
          'peerIp': peerIp,
          'peerName': senderName,
          'peerPort': 0,
          'text': (data['text'] as String?) ?? '',
          'direction': 'received',
          'timestampMs': ((data['timestampMs'] as num?)?.toInt()) ??
              DateTime.now().millisecondsSinceEpoch,
          'status': 'received',
          if (data['groupId'] != null) 'groupId': data['groupId'],
          if (data['groupName'] != null) 'groupName': data['groupName'],
          if (data['groupMembers'] != null) 'groupMembers': data['groupMembers'],
        });
        if (msgId.isNotEmpty) {
          await session.channel?.send(
            RTCDataChannelMessage(
              jsonEncode({'type': 'chat_ack', 'id': msgId, 'status': 'received'}),
            ),
          );
        }
        break;
      case 'chat_ack':
        final id = (data['id'] as String?) ?? '';
        final status = (data['status'] as String?) ?? 'received';
        if (id.isNotEmpty) onChatAck(peerIp, id, status);
        break;
      case 'chat_read':
        final ids = ((data['messageIds'] as List<dynamic>?) ?? const [])
            .whereType<String>()
            .toList();
        if (ids.isNotEmpty) onChatRead(peerIp, ids);
        break;
      case 'chat_typing':
        onChatTyping(
          peerIp,
          session.name,
          (data['isTyping'] as bool?) ?? false,
        );
        break;
      case 'file_meta':
        final name = (data['name'] as String?) ?? 'file';
        final mime = (data['mimeType'] as String?) ?? 'application/octet-stream';
        final tempPath = await bridge.createWebRtcIncomingFile(
          name: name,
          mimeType: mime,
        );
        if (tempPath == null) return;
        session.incomingFile = _IncomingWebRtcFile(
          batchId: (data['batchId'] as String?) ??
              'rtc_${DateTime.now().microsecondsSinceEpoch}',
          name: name,
          mimeType: mime,
          kind: (data['kind'] as String?) ?? 'file',
          totalSize: ((data['size'] as num?)?.toInt()) ?? 0,
          tempPath: tempPath,
          peerName: session.name,
          peerIp: peerIp,
        );
        break;
      case 'file_end':
        final incoming = session.incomingFile;
        session.incomingFile = null;
        if (incoming == null) return;
        final saved = await bridge.commitWebRtcIncomingFile(
          tempPath: incoming.tempPath,
          name: incoming.name,
          mimeType: incoming.mimeType,
          peerName: incoming.peerName,
          peerIp: incoming.peerIp,
          kind: incoming.kind,
          size: incoming.receivedBytes,
          batchId: incoming.batchId,
        );
        onTransferProgress(
          TransferProgress(
            batchId: incoming.batchId,
            direction: 'receive',
            peerName: incoming.peerName,
            peerIp: incoming.peerIp,
            status: saved != null ? 'completed' : 'failed',
            itemName: incoming.name,
            itemIndex: 1,
            itemCount: 1,
            bytesTransferred: incoming.receivedBytes,
            totalBytes: incoming.totalSize > 0
                ? incoming.totalSize
                : incoming.receivedBytes,
            progress: 1.0,
            speedBps: 0,
            etaSeconds: 0,
            verified: false,
          ),
        );
        break;
    }
  }

  Future<void> _closePeerSession(String peerCode) async {
    final session = _sessions.remove(peerCode);
    if (session == null) return;
    await session.dispose();
    onPeerDisconnected(peerCode);
  }
}
