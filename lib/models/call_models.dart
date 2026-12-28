enum CallPhase {
  idle,
  outgoingRinging,
  incomingRinging,
  connecting,
  connected,
  reconnecting,
  ended,
}

class CallEventMeta {
  const CallEventMeta({
    required this.callId,
    required this.isVideo,
    required this.direction,
    required this.outcome,
    this.durationSeconds = 0,
  });

  final String callId;
  final bool isVideo;
  final String direction; // 'outgoing' or 'incoming'
  final String outcome; // 'answered', 'missed', 'declined', 'cancelled', 'busy', 'failed'
  final int durationSeconds;

  bool get isMissedOrFailed =>
      outcome == 'missed' ||
      outcome == 'declined' ||
      outcome == 'cancelled' ||
      outcome == 'busy' ||
      outcome == 'failed';

  String get formattedDuration {
    if (durationSeconds <= 0) return '';
    final h = durationSeconds ~/ 3600;
    final m = (durationSeconds % 3600) ~/ 60;
    final s = durationSeconds % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  String get title => isVideo ? 'Video call' : 'Voice call';

  String get summaryLabel {
    switch (outcome) {
      case 'answered':
        final d = formattedDuration;
        return d.isEmpty ? '$title · Answered' : '$title · $d';
      case 'missed':
        return isVideo ? 'Missed video call' : 'Missed voice call';
      case 'declined':
        return direction == 'outgoing' ? 'Call declined' : 'Declined';
      case 'cancelled':
        return direction == 'outgoing'
            ? 'No answer'
            : 'Missed ${isVideo ? 'video' : 'voice'} call';
      case 'busy':
        return 'Busy';
      case 'failed':
        return 'Call failed';
      default:
        return title;
    }
  }

  Map<String, dynamic> toMap() => {
        'callId': callId,
        'isVideo': isVideo,
        'direction': direction,
        'outcome': outcome,
        'durationSeconds': durationSeconds,
      };

  factory CallEventMeta.fromMap(Map<dynamic, dynamic> map) {
    return CallEventMeta(
      callId: (map['callId'] as String?) ?? '',
      isVideo: (map['isVideo'] as bool?) ?? false,
      direction: (map['direction'] as String?) ?? 'incoming',
      outcome: (map['outcome'] as String?) ?? 'missed',
      durationSeconds: ((map['durationSeconds'] as num?)?.toInt()) ?? 0,
    );
  }
}

class ActiveCallSnapshot {
  const ActiveCallSnapshot({
    required this.callId,
    required this.peerId,
    required this.peerIp,
    required this.peerName,
    required this.peerPort,
    required this.isVideo,
    required this.isOutgoing,
    required this.phase,
    this.transport = 'lan',
    this.durationSeconds = 0,
    this.isMuted = false,
    this.isCameraOff = false,
    this.isSpeakerOn = false,
    this.remoteVideoEnabled = false,
    this.statusNote,
  });

  final String callId;
  final String peerId;
  final String peerIp;
  final String peerName;
  final int peerPort;
  final bool isVideo;
  final bool isOutgoing;
  final CallPhase phase;
  final String transport; // 'lan' or 'internet'
  final int durationSeconds;
  final bool isMuted;
  final bool isCameraOff;
  final bool isSpeakerOn;
  final bool remoteVideoEnabled;
  final String? statusNote;

  bool get isInternet => transport == 'internet';
  bool get isActive => phase != CallPhase.idle && phase != CallPhase.ended;

  String get formattedDuration {
    final h = durationSeconds ~/ 3600;
    final m = (durationSeconds % 3600) ~/ 60;
    final s = durationSeconds % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  String get phaseLabel {
    if (statusNote != null && statusNote!.isNotEmpty) return statusNote!;
    return switch (phase) {
      CallPhase.outgoingRinging => 'Calling...',
      CallPhase.incomingRinging =>
        isVideo ? 'Incoming video call' : 'Incoming voice call',
      CallPhase.connecting => 'Connecting...',
      CallPhase.connected => formattedDuration,
      CallPhase.reconnecting => 'Reconnecting...',
      CallPhase.ended => 'Call ended',
      CallPhase.idle => '',
    };
  }

  ActiveCallSnapshot copyWith({
    CallPhase? phase,
    String? transport,
    int? durationSeconds,
    bool? isMuted,
    bool? isCameraOff,
    bool? isSpeakerOn,
    bool? remoteVideoEnabled,
    String? statusNote,
    bool clearNote = false,
  }) {
    return ActiveCallSnapshot(
      callId: callId,
      peerId: peerId,
      peerIp: peerIp,
      peerName: peerName,
      peerPort: peerPort,
      isVideo: isVideo,
      isOutgoing: isOutgoing,
      phase: phase ?? this.phase,
      transport: transport ?? this.transport,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      isMuted: isMuted ?? this.isMuted,
      isCameraOff: isCameraOff ?? this.isCameraOff,
      isSpeakerOn: isSpeakerOn ?? this.isSpeakerOn,
      remoteVideoEnabled: remoteVideoEnabled ?? this.remoteVideoEnabled,
      statusNote: clearNote ? null : (statusNote ?? this.statusNote),
    );
  }
}
