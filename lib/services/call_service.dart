import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:get/get.dart' hide navigator;

import '../models/models.dart';

/// Dedicated peer-to-peer WebRTC voice & video calling engine.
/// Uses its own [RTCPeerConnection] purely for media so it never collides with
/// the existing DataChannel connection, and routes signaling via [sendSignal]
/// (which works over both Local TCP and Internet WebRTC DataChannel).
class CallService {
  CallService({
    required this.sendSignal,
    required this.requestCallPermissions,
    required this.onCallEvent,
    required this.onShowIncomingNotification,
    required this.onCancelIncomingNotification,
    required this.isUiInForeground,
    this.ensureHotspotMode,
  });

  final Future<bool> Function(
    String peerIp,
    int peerPort,
    Map<String, dynamic> signal,
  ) sendSignal;
  final Future<bool> Function(bool isVideo) requestCallPermissions;
  final void Function(
    String peerIp,
    String peerName,
    int peerPort,
    CallEventMeta event,
  ) onCallEvent;
  final void Function(
    String peerIp,
    String peerName,
    int peerPort,
    bool isVideo,
  ) onShowIncomingNotification;
  final VoidCallback onCancelIncomingNotification;
  final bool Function() isUiInForeground;
  final Future<bool> Function()? ensureHotspotMode;

  static const _internetIceConfig = <String, dynamic>{
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
      {'urls': 'stun:stun.cloudflare.com:3478'},
    ],
  };

  Map<String, dynamic> _buildLocalIceConfig() {
    final stunIp = _remoteLocalIp;
    final stunPort = _remoteStunPort;
    final iceServers = <Map<String, dynamic>>[
      if (stunIp != null &&
          stunIp.isNotEmpty &&
          stunIp != '0.0.0.0' &&
          !stunIp.startsWith('webrtc:') &&
          stunPort > 0)
        {'urls': 'stun:$stunIp:$stunPort'},
    ];
    return <String, dynamic>{
      'iceServers': iceServers,
      'iceTransportPolicy': 'all',
      'candidateNetworkPolicy': 'all',
    };
  }

  final activeCall = Rxn<ActiveCallSnapshot>();
  final hasLocalStream = false.obs;
  final hasRemoteStream = false.obs;

  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();
  bool _renderersInitialized = false;

  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  MediaStream? _remoteStream;
  bool _remoteDescSet = false;
  final List<RTCIceCandidate> _pendingRemoteIce = [];
  String? _remoteLocalIp;
  int _remoteStunPort = 0;
  Future<void> _signalQueue = Future.value();

  Timer? _ringTimer;
  Timer? _connectingTimer;
  Timer? _durationTimer;
  Timer? _endedDismissTimer;
  bool _finalized = false;
  DateTime? _connectedAt;

  bool get isCallActive => activeCall.value?.isActive ?? false;

  String newCallId() => _newCallId();

  Future<void> _ensureRenderers() async {
    if (!_renderersInitialized) {
      await localRenderer.initialize();
      await remoteRenderer.initialize();
      _renderersInitialized = true;
    }
    // Apply hotspot fix BEFORE getUserMedia creates tracks so local tracks
    // and RTCPeerConnection always come from the same PeerConnectionFactory.
    final patched = await ensureHotspotMode?.call();
    if (patched != null) {
      debugPrint('[Call] ensureHotspotMode -> $patched');
    }
  }

  Future<bool> startCall(
    PeerDevice peer, {
    required bool isVideo,
    String? callId,
  }) async {
    if (isCallActive) return false;
    final granted = await requestCallPermissions(isVideo);
    if (!granted) {
      onCallEvent(
        peer.ip,
        peer.name,
        peer.port,
        CallEventMeta(
          callId: callId ?? _newCallId(),
          isVideo: isVideo,
          direction: 'outgoing',
          outcome: 'failed',
        ),
      );
      return false;
    }

    _resetCallInternals();
    final resolvedCallId = (callId != null && callId.isNotEmpty)
        ? callId
        : _newCallId();
    final isInternet = peer.transport == 'internet' || peer.ip.startsWith('webrtc:');
    if (!isInternet && peer.ip.isNotEmpty && peer.ip != '0.0.0.0') {
      _remoteLocalIp = peer.ip;
    }
    activeCall.value = ActiveCallSnapshot(
      callId: resolvedCallId,
      peerIp: peer.ip,
      peerName: peer.name,
      peerPort: peer.port,
      transport: isInternet ? 'internet' : 'local',
      isVideo: isVideo,
      isOutgoing: true,
      phase: CallPhase.outgoingRinging,
      isSpeakerOn: isVideo,
    );

    try {
      await _ensureRenderers();
      await _acquireLocalMedia(isVideo: isVideo);
      await Helper.setSpeakerphoneOn(isVideo);

      final sent = await sendSignal(peer.ip, peer.port, {
        'kind': 'invite',
        'callId': resolvedCallId,
        'isVideo': isVideo,
      });
      if (!sent) {
        await _finishCall(outcome: 'failed', statusNote: 'Peer unreachable');
        return false;
      }

      _startRingTimeout(isOutgoing: true);
      return true;
    } catch (e) {
      debugPrint('[Call] Failed to start call: $e');
      await _finishCall(outcome: 'failed', statusNote: 'Call failed');
      return false;
    }
  }

  Future<void> acceptCall() async {
    final call = activeCall.value;
    if (call == null || call.phase != CallPhase.incomingRinging) return;

    onCancelIncomingNotification();
    _ringTimer?.cancel();
    _ringTimer = null;

    final granted = await requestCallPermissions(call.isVideo);
    if (!granted) {
      await sendSignal(call.peerIp, call.peerPort, {
        'kind': 'decline',
        'callId': call.callId,
      });
      await _finishCall(outcome: 'declined', statusNote: 'Permission denied');
      return;
    }

    activeCall.value = call.copyWith(phase: CallPhase.connecting);
    _startConnectingTimeout();

    try {
      await _ensureRenderers();
      await _acquireLocalMedia(isVideo: call.isVideo);
      await Helper.setSpeakerphoneOn(call.isVideo);
      final sent = await sendSignal(call.peerIp, call.peerPort, {
        'kind': 'accept',
        'callId': call.callId,
      });
      if (!sent) {
        await _finishCall(outcome: 'failed', statusNote: 'Peer unreachable');
      }
    } catch (e) {
      debugPrint('[Call] Failed to accept call: $e');
      await sendSignal(call.peerIp, call.peerPort, {
        'kind': 'end',
        'callId': call.callId,
      });
      await _finishCall(outcome: 'failed', statusNote: 'Call failed');
    }
  }

  Future<void> declineCall() async {
    final call = activeCall.value;
    if (call == null || !call.isActive) return;
    onCancelIncomingNotification();
    unawaited(
      sendSignal(call.peerIp, call.peerPort, {
        'kind': 'decline',
        'callId': call.callId,
      }),
    );
    await _finishCall(outcome: 'declined', statusNote: 'Declined');
  }

  Future<void> endCall() async {
    final call = activeCall.value;
    if (call == null || !call.isActive) return;
    onCancelIncomingNotification();
    unawaited(
      sendSignal(call.peerIp, call.peerPort, {
        'kind': 'end',
        'callId': call.callId,
      }),
    );
    final outcome = _connectedAt != null
        ? 'answered'
        : (call.isOutgoing ? 'cancelled' : 'missed');
    await _finishCall(outcome: outcome, statusNote: 'Call ended');
  }

  Future<void> toggleMute() async {
    final call = activeCall.value;
    if (call == null || _localStream == null) return;
    final nextMuted = !call.isMuted;
    for (final track in _localStream!.getAudioTracks()) {
      track.enabled = !nextMuted;
    }
    activeCall.value = call.copyWith(isMuted: nextMuted);
  }

  Future<void> toggleCamera() async {
    final call = activeCall.value;
    if (call == null || !call.isVideo || _localStream == null) return;
    final nextOff = !call.isCameraOff;
    for (final track in _localStream!.getVideoTracks()) {
      track.enabled = !nextOff;
    }
    activeCall.value = call.copyWith(isCameraOff: nextOff);
    unawaited(
      sendSignal(call.peerIp, call.peerPort, {
        'kind': 'video_state',
        'callId': call.callId,
        'enabled': !nextOff,
      }),
    );
  }

  Future<void> switchCamera() async {
    final call = activeCall.value;
    if (call == null || !call.isVideo || _localStream == null) return;
    final tracks = _localStream!.getVideoTracks();
    if (tracks.isEmpty) return;
    try {
      await Helper.switchCamera(tracks.first);
    } catch (_) {
      // Ignore on devices without secondary camera
    }
  }

  Future<void> toggleSpeaker() async {
    final call = activeCall.value;
    if (call == null) return;
    final nextSpeaker = !call.isSpeakerOn;
    try {
      await Helper.setSpeakerphoneOn(nextSpeaker);
    } catch (_) {}
    activeCall.value = call.copyWith(isSpeakerOn: nextSpeaker);
  }

  Future<void> handleRemoteSignal({
    required String peerIp,
    required String peerName,
    required int peerPort,
    String transport = 'local',
    String? localIp,
    int peerStunPort = 0,
    required Map<String, dynamic> signal,
  }) {
    final next = _signalQueue.then(
      (_) => _handleRemoteSignalSerial(
        peerIp: peerIp,
        peerName: peerName,
        peerPort: peerPort,
        transport: transport,
        localIp: localIp,
        peerStunPort: peerStunPort,
        signal: signal,
      ),
    );
    _signalQueue = next.catchError((Object e) {
      debugPrint('[Call] signal queue error: $e');
    });
    return next;
  }

  Future<void> _handleRemoteSignalSerial({
    required String peerIp,
    required String peerName,
    required int peerPort,
    String transport = 'local',
    String? localIp,
    int peerStunPort = 0,
    required Map<String, dynamic> signal,
  }) async {
    final kind = (signal['kind'] as String?) ?? '';
    final callId = (signal['callId'] as String?) ?? '';
    if (kind.isEmpty || callId.isEmpty) return;
    debugPrint(
      '[Call] recv $kind ($callId) from $peerIp:$peerPort '
      'localIp=${localIp ?? '-'} stun=$peerStunPort [$transport]',
    );

    final current = activeCall.value;
    if (current != null && current.callId == callId) {
      if (localIp != null &&
          localIp.isNotEmpty &&
          localIp != '0.0.0.0' &&
          !localIp.startsWith('webrtc:')) {
        _remoteLocalIp = localIp;
      }
      if (peerStunPort > 0) {
        _remoteStunPort = peerStunPort;
      }
    }

    switch (kind) {
      case 'invite':
        final isVideo = (signal['isVideo'] as bool?) ?? false;
        if (current != null && current.isActive) {
          if (current.callId == callId) return;
          unawaited(
            sendSignal(peerIp, peerPort, {
              'kind': 'busy',
              'callId': callId,
            }),
          );
          onCallEvent(
            peerIp,
            peerName,
            peerPort,
            CallEventMeta(
              callId: callId,
              isVideo: isVideo,
              direction: 'incoming',
              outcome: 'missed',
            ),
          );
          return;
        }
        _resetCallInternals();
        if (localIp != null &&
            localIp.isNotEmpty &&
            localIp != '0.0.0.0' &&
            !localIp.startsWith('webrtc:')) {
          _remoteLocalIp = localIp;
        }
        if (peerStunPort > 0) {
          _remoteStunPort = peerStunPort;
        }
        activeCall.value = ActiveCallSnapshot(
          callId: callId,
          peerIp: peerIp,
          peerName: peerName,
          peerPort: peerPort,
          transport: transport == 'internet' ? 'internet' : 'local',
          isVideo: isVideo,
          isOutgoing: false,
          phase: CallPhase.incomingRinging,
          remoteVideoEnabled: isVideo,
          isSpeakerOn: isVideo,
        );
        if (!isUiInForeground()) {
          onShowIncomingNotification(peerIp, peerName, peerPort, isVideo);
        }
        _startRingTimeout(isOutgoing: false);
        break;

      case 'accept':
        if (current == null || current.callId != callId || !current.isOutgoing) {
          return;
        }
        _ringTimer?.cancel();
        _ringTimer = null;
        activeCall.value = current.copyWith(phase: CallPhase.connecting);
        _startConnectingTimeout();
        await _createAndSendOffer(current);
        break;

      case 'offer':
        if (current == null || current.callId != callId) return;
        final sdp = (signal['sdp'] as String?) ?? '';
        if (sdp.isEmpty) return;
        await _handleOfferAndSendAnswer(current, sdp);
        break;

      case 'answer':
        if (current == null || current.callId != callId) return;
        final sdp = (signal['sdp'] as String?) ?? '';
        if (sdp.isEmpty || _pc == null) return;
        try {
          await _pc!.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
          _remoteDescSet = true;
          await _flushPendingIce();
        } catch (e) {
          debugPrint('[Call] setRemoteDescription(answer) error: $e');
          await _finishCall(outcome: 'failed', statusNote: 'Connection failed');
        }
        break;

      case 'ice':
        if (current == null || current.callId != callId) return;
        final cand = (signal['candidate'] as String?) ?? '';
        if (cand.isEmpty) return;
        final sdpMid = signal['sdpMid'] as String?;
        final sdpMLineIndex = (signal['sdpMLineIndex'] as num?)?.toInt();
        final rtcCand = RTCIceCandidate(cand, sdpMid, sdpMLineIndex);
        if (_pc != null && _remoteDescSet) {
          try {
            await _pc!.addCandidate(rtcCand);
          } catch (e) {
            debugPrint('[Call] addCandidate error: $e');
          }
        } else {
          _pendingRemoteIce.add(rtcCand);
        }
        break;

      case 'video_state':
        if (current == null || current.callId != callId) return;
        activeCall.value = current.copyWith(
          remoteVideoEnabled: (signal['enabled'] as bool?) ?? false,
        );
        break;

      case 'decline':
        if (current == null || current.callId != callId) return;
        onCancelIncomingNotification();
        await _finishCall(outcome: 'declined', statusNote: 'Declined');
        break;

      case 'busy':
        if (current == null || current.callId != callId) return;
        onCancelIncomingNotification();
        await _finishCall(outcome: 'busy', statusNote: 'Line busy');
        break;

      case 'end':
        if (current == null || current.callId != callId) return;
        onCancelIncomingNotification();
        final outcome = _connectedAt != null
            ? 'answered'
            : (current.isOutgoing ? 'cancelled' : 'missed');
        await _finishCall(outcome: outcome, statusNote: 'Call ended');
        break;
    }
  }

  Future<void> _acquireLocalMedia({required bool isVideo}) async {
    final audioConstraints = <String, dynamic>{
      'echoCancellation': true,
      'noiseSuppression': true,
      'autoGainControl': true,
    };
    MediaStream stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia(<String, dynamic>{
        'audio': audioConstraints,
        'video': isVideo
            ? {
                'facingMode': 'user',
                'width': {'ideal': 640},
                'height': {'ideal': 480},
                'frameRate': {'ideal': 24},
              }
            : false,
      });
    } catch (e) {
      if (!isVideo) rethrow;
      debugPrint('[Call] Retrying getUserMedia with basic video constraint: $e');
      stream = await navigator.mediaDevices.getUserMedia(<String, dynamic>{
        'audio': true,
        'video': {'facingMode': 'user'},
      });
    }
    _localStream = stream;
    if (isVideo) {
      localRenderer.srcObject = stream;
      hasLocalStream.value = true;
    }
  }

  Future<RTCPeerConnection> _createMediaPeerConnection(
    ActiveCallSnapshot call,
  ) async {
    final iceConfig =
        call.transport == 'local' ? _buildLocalIceConfig() : _internetIceConfig;
    debugPrint(
      '[Call] Creating media PC (${call.transport}) for ${call.callId} '
      'iceConfig=$iceConfig',
    );
    final pc = await createPeerConnection(iceConfig);
    _pc = pc;
    _remoteDescSet = false;

    final local = _localStream;
    if (local != null) {
      for (final track in local.getTracks()) {
        await pc.addTrack(track, local);
      }
    }

    pc.onIceGatheringState = (state) {
      debugPrint('[Call] ICE gathering state: $state');
    };

    pc.onIceCandidate = (candidate) {
      final c = candidate.candidate;
      if (c == null || c.isEmpty) {
        debugPrint('[Call] ICE gathering complete');
        return;
      }
      debugPrint('[Call] local ICE candidate: $c');
      final active = activeCall.value;
      if (active == null || active.callId != call.callId) return;
      unawaited(
        sendSignal(call.peerIp, call.peerPort, {
          'kind': 'ice',
          'callId': call.callId,
          'candidate': c,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex,
        }),
      );
    };

    pc.onTrack = (event) {
      debugPrint('[Call] onTrack kind=${event.track.kind} streams=${event.streams.length}');
      if (event.streams.isNotEmpty) {
        _remoteStream = event.streams.first;
        remoteRenderer.srcObject = _remoteStream;
        hasRemoteStream.value = true;
        final current = activeCall.value;
        if (current != null &&
            current.callId == call.callId &&
            event.track.kind == 'video') {
          activeCall.value = current.copyWith(remoteVideoEnabled: true);
        }
      }
    };

    pc.onIceConnectionState = (state) {
      final current = activeCall.value;
      if (current == null || current.callId != call.callId) return;
      debugPrint('[Call] ICE state: $state');
      switch (state) {
        case RTCIceConnectionState.RTCIceConnectionStateConnected:
        case RTCIceConnectionState.RTCIceConnectionStateCompleted:
          _onCallConnected();
          break;
        case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
          if (_connectedAt != null) {
            activeCall.value = current.copyWith(phase: CallPhase.reconnecting);
          }
          break;
        case RTCIceConnectionState.RTCIceConnectionStateFailed:
          unawaited(
            _finishCall(
              outcome: _connectedAt != null ? 'answered' : 'failed',
              statusNote: 'Connection lost',
            ),
          );
          break;
        default:
          break;
      }
    };

    pc.onConnectionState = (state) {
      final current = activeCall.value;
      if (current == null || current.callId != call.callId) return;
      debugPrint('[Call] PC state: $state');
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _onCallConnected();
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          if (_connectedAt != null) {
            activeCall.value = current.copyWith(phase: CallPhase.reconnecting);
          }
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          unawaited(
            _finishCall(outcome: _connectedAt != null ? 'answered' : 'failed', statusNote: 'Connection lost'),
          );
          break;
        default:
          break;
      }
    };

    return pc;
  }

  Future<void> _createAndSendOffer(ActiveCallSnapshot call) async {
    try {
      final pc = await _createMediaPeerConnection(call);
      if (_finalized || activeCall.value?.callId != call.callId) return;
      final offer = await pc.createOffer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': call.isVideo,
      });
      if (_finalized || activeCall.value?.callId != call.callId) return;
      await pc.setLocalDescription(offer);
      if (_finalized || activeCall.value?.callId != call.callId) return;
      final sent = await sendSignal(call.peerIp, call.peerPort, {
        'kind': 'offer',
        'callId': call.callId,
        'sdp': offer.sdp,
      });
      if (!sent) {
        await _finishCall(outcome: 'failed', statusNote: 'Peer unreachable');
      }
    } catch (e) {
      debugPrint('[Call] Offer error: $e');
      await _finishCall(outcome: 'failed', statusNote: 'Call failed');
    }
  }

  Future<void> _handleOfferAndSendAnswer(
    ActiveCallSnapshot call,
    String offerSdp,
  ) async {
    try {
      final pc = _pc ?? await _createMediaPeerConnection(call);
      if (_finalized || activeCall.value?.callId != call.callId) return;
      await pc.setRemoteDescription(RTCSessionDescription(offerSdp, 'offer'));
      _remoteDescSet = true;
      await _flushPendingIce();
      if (_finalized || activeCall.value?.callId != call.callId) return;
      final answer = await pc.createAnswer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': call.isVideo,
      });
      if (_finalized || activeCall.value?.callId != call.callId) return;
      await pc.setLocalDescription(answer);
      if (_finalized || activeCall.value?.callId != call.callId) return;
      final sent = await sendSignal(call.peerIp, call.peerPort, {
        'kind': 'answer',
        'callId': call.callId,
        'sdp': answer.sdp,
      });
      if (!sent) {
        await _finishCall(outcome: 'failed', statusNote: 'Peer unreachable');
      }
    } catch (e) {
      debugPrint('[Call] Answer error: $e');
      await _finishCall(outcome: 'failed', statusNote: 'Call failed');
    }
  }

  Future<void> _flushPendingIce() async {
    final pc = _pc;
    if (pc == null || !_remoteDescSet) return;
    while (_pendingRemoteIce.isNotEmpty) {
      final cand = _pendingRemoteIce.removeAt(0);
      try {
        await pc.addCandidate(cand);
      } catch (e) {
        debugPrint('[Call] flush addCandidate error: $e');
      }
    }
  }

  void _onCallConnected() {
    final current = activeCall.value;
    if (current == null || _finalized) return;
    _connectingTimer?.cancel();
    _connectingTimer = null;
    if (_connectedAt == null) {
      _connectedAt = DateTime.now();
      _durationTimer?.cancel();
      _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        final c = activeCall.value;
        final started = _connectedAt;
        if (c == null || started == null) return;
        activeCall.value = c.copyWith(
          durationSeconds: DateTime.now().difference(started).inSeconds,
        );
      });
    }
    activeCall.value = current.copyWith(phase: CallPhase.connected, clearNote: true);
  }

  void _startConnectingTimeout() {
    _connectingTimer?.cancel();
    _connectingTimer = Timer(const Duration(seconds: 15), () {
      final call = activeCall.value;
      if (call == null || !call.isActive || _connectedAt != null) return;
      debugPrint('[Call] Connecting timed out for ${call.callId}');
      unawaited(
        sendSignal(call.peerIp, call.peerPort, {
          'kind': 'end',
          'callId': call.callId,
        }),
      );
      unawaited(_finishCall(outcome: 'failed', statusNote: 'Connection timed out'));
    });
  }

  void _startRingTimeout({required bool isOutgoing}) {
    _ringTimer?.cancel();
    _ringTimer = Timer(const Duration(seconds: 45), () {
      final call = activeCall.value;
      if (call == null || !call.isActive || _connectedAt != null) return;
      onCancelIncomingNotification();
      if (isOutgoing) {
        unawaited(
          sendSignal(call.peerIp, call.peerPort, {
            'kind': 'end',
            'callId': call.callId,
          }),
        );
        unawaited(_finishCall(outcome: 'cancelled', statusNote: 'No answer'));
      } else {
        unawaited(_finishCall(outcome: 'missed', statusNote: 'Missed call'));
      }
    });
  }

  Future<void> _finishCall({
    required String outcome,
    required String statusNote,
  }) async {
    if (_finalized) return;
    _finalized = true;
    _ringTimer?.cancel();
    _ringTimer = null;
    _connectingTimer?.cancel();
    _connectingTimer = null;
    _durationTimer?.cancel();
    _durationTimer = null;
    onCancelIncomingNotification();

    final call = activeCall.value;
    final durationSec = _connectedAt != null
        ? DateTime.now().difference(_connectedAt!).inSeconds
        : (call?.durationSeconds ?? 0);

    if (call != null) {
      activeCall.value = call.copyWith(
        phase: CallPhase.ended,
        durationSeconds: durationSec,
        statusNote: statusNote,
      );
      onCallEvent(
        call.peerIp,
        call.peerName,
        call.peerPort,
        CallEventMeta(
          callId: call.callId,
          isVideo: call.isVideo,
          direction: call.isOutgoing ? 'outgoing' : 'incoming',
          outcome: outcome,
          durationSeconds: durationSec,
        ),
      );
    }

    await _cleanupMedia();

    _endedDismissTimer?.cancel();
    _endedDismissTimer = Timer(const Duration(milliseconds: 900), () {
      if (activeCall.value?.phase == CallPhase.ended) {
        activeCall.value = null;
      }
    });
  }

  void _resetCallInternals() {
    _ringTimer?.cancel();
    _ringTimer = null;
    _connectingTimer?.cancel();
    _connectingTimer = null;
    _durationTimer?.cancel();
    _durationTimer = null;
    _endedDismissTimer?.cancel();
    _endedDismissTimer = null;
    _pendingRemoteIce.clear();
    _remoteDescSet = false;
    _remoteLocalIp = null;
    _remoteStunPort = 0;
    _finalized = false;
    _connectedAt = null;
  }

  Future<void> _cleanupMedia() async {
    hasLocalStream.value = false;
    hasRemoteStream.value = false;
    try {
      if (_renderersInitialized) {
        localRenderer.srcObject = null;
        remoteRenderer.srcObject = null;
      }
    } catch (_) {}
    try {
      for (final t in _localStream?.getTracks() ?? const <MediaStreamTrack>[]) {
        await t.stop();
      }
      await _localStream?.dispose();
    } catch (_) {}
    _localStream = null;
    try {
      await _remoteStream?.dispose();
    } catch (_) {}
    _remoteStream = null;
    try {
      await _pc?.close();
    } catch (_) {}
    _pc = null;
    try {
      await Helper.setSpeakerphoneOn(false);
    } catch (_) {}
  }

  Future<void> dispose() async {
    _resetCallInternals();
    await _cleanupMedia();
    if (_renderersInitialized) {
      try {
        await localRenderer.dispose();
      } catch (_) {}
      try {
        await remoteRenderer.dispose();
      } catch (_) {}
      _renderersInitialized = false;
    }
  }

  String _newCallId() => 'call_${DateTime.now().microsecondsSinceEpoch}';
}
