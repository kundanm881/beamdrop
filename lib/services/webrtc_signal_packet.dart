import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../utils/formatters.dart';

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
    this.sessionId,
  });

  static const String invitePrefix = _invitePrefix;
  static const String answerPrefix = _answerPrefix;

  final String kind; // 'offer' or 'answer'
  final String code;
  final String name;
  final String sdp;
  final String type;
  final String? deviceId;
  final String? localIp;
  final int? localPort;
  final String? internetCode;
  final String? sessionId;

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
      if (sessionId != null && sessionId!.isNotEmpty) 'si': sessionId,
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
      final sessionId = (map['si'] as String?)?.trim();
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
        sessionId: (sessionId != null && sessionId.isNotEmpty)
            ? sessionId
            : null,
      );
    } catch (_) {
      return null;
    }
  }
}
