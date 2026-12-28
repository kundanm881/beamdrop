import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:get/get.dart' hide navigator;

import '../models/models.dart';

/// Pure local-network peer-to-peer WebRTC voice & video calling service.
/// Signaling goes through Kotlin's local TCP `call_signal` frame, using
/// `WebRtcHotspotFix` + Kotlin's `LocalStunServer` so calls work on Wi-Fi,
/// LAN, and Android Hotspot with zero internet access.
class CallService {
  CallService({
    required this.sendSignal,
    required this.requestCallPermissions,
    required this.onCallEvent,
    required this.onShowIncomingNotification,
    required this.onCancelIncomingNotification,
    required this.isUiInForeground,
    required this.ensureHotspotMode,
  });

  final Future<bool> Function(
    String peerId,
    String peerIp,
    int peerPort,
    String transport,
    Map<String, dynamic> signal,
  ) sendSignal;
  final Future<bool> Function(bool isVideo) requestCallPermissions;
  final void Function(
    String peerId,
    String peerIp,
    String peerName,
    int peerPort,
    CallEventMeta event,
  ) onCallEvent;
  final void Function(
    String peerId,
    String peerIp,
    String peerName,
    int peerPort,
    bool isVideo,
  ) onShowIncomingNotification;
  final VoidCallback onCancelIncomingNotification;
  final bool Function() isUiInForeground;
  final Future<bool> Function() ensureHotspotMode;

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
  int _remoteStunPort = 0;
  final List<RTCIceCandidate> _pendingRemoteIce = [];

  Timer? _ringTimer;
  Timer? _durationTimer;
  Timer? _endedDismissTimer;
  bool _finalized = false;
  DateTime? _connectedAt;

  bool get isCallActive => activeCall.value?.isActive ?? false;

  Future<void> _ensureRenderers() async {
    final hotspotOk = await ensureHotspotMode();
    debugPrint('[Call] pre-init hotspotOk=$hotspotOk');
    try {
      await WebRTC.initialize();
    } catch (e) {
      debugPrint('[Call] WebRTC.initialize warning: $e');
    }
    if (_renderersInitialized) return;
    await localRenderer.initialize();
    await remoteRenderer.initialize();
    _renderersInitialized = true;
  }

  Future<bool> startCall(PeerDevice peer, {required bool isVideo}) async {
    if (isCallActive) return false;
    final granted = await requestCallPermissions(isVideo);
    if (!granted) {
      onCallEvent(
        peer.id,
        peer.ip,
        peer.name,
        peer.port,
        CallEventMeta(
          callId: _newCallId(),
          isVideo: isVideo,
          direction: 'outgoing',
          outcome: 'failed',
        ),
      );
      return false;
    }

    _resetCallInternals();
    final callId = _newCallId();
    final transport = peer.isInternet ? 'internet' : 'lan';
    activeCall.value = ActiveCallSnapshot(
      callId: callId,
      peerId: peer.id,
      peerIp: peer.ip,
      peerName: peer.name,
      peerPort: peer.port,
      isVideo: isVideo,
      isOutgoing: true,
      phase: CallPhase.outgoingRinging,
      transport: transport,
      isSpeakerOn: isVideo,
    );

    try {
      await _ensureRenderers();
      await _acquireLocalMedia(isVideo: isVideo);
      await Helper.setSpeakerphoneOn(isVideo);

      final sent = await sendSignal(peer.id, peer.ip, peer.port, transport, {
        'kind': 'invite',
        'callId': callId,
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
      await sendSignal(call.peerId, call.peerIp, call.peerPort, call.transport, {
        'kind': 'decline',
        'callId': call.callId,
      });
      await _finishCall(outcome: 'declined', statusNote: 'Permission denied');
      return;
    }

    activeCall.value = call.copyWith(phase: CallPhase.connecting);

    try {
      await _ensureRenderers();
      await _acquireLocalMedia(isVideo: call.isVideo);
      await Helper.setSpeakerphoneOn(call.isVideo);
      await sendSignal(call.peerId, call.peerIp, call.peerPort, call.transport, {
        'kind': 'accept',
        'callId': call.callId,
      });
    } catch (e) {
      debugPrint('[Call] Failed to accept call: $e');
      await sendSignal(call.peerId, call.peerIp, call.peerPort, call.transport, {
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
      sendSignal(call.peerId, call.peerIp, call.peerPort, call.transport, {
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
      sendSignal(call.peerId, call.peerIp, call.peerPort, call.transport, {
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
      sendSignal(call.peerId, call.peerIp, call.peerPort, call.transport, {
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
    } catch (_) {}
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
    required String peerId,
    required String peerIp,
    required String peerName,
    required int peerPort,
    String transport = 'lan',
    int peerStunPort = 0,
    required Map<String, dynamic> signal,
  }) async {
    final kind = (signal['kind'] as String?) ?? '';
    final callId = (signal['callId'] as String?) ?? '';
    if (kind.isEmpty || callId.isEmpty) return;
    if (peerStunPort > 0) _remoteStunPort = peerStunPort;

    final current = activeCall.value;
    switch (kind) {
      case 'invite':
        final isVideo = (signal['isVideo'] as bool?) ?? false;
        if (current != null && current.isActive) {
          if (current.callId == callId) return;
          unawaited(
            sendSignal(peerId, peerIp, peerPort, transport, {'kind': 'busy', 'callId': callId}),
          );
          onCallEvent(
            peerId,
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
        if (peerStunPort > 0) _remoteStunPort = peerStunPort;
        activeCall.value = ActiveCallSnapshot(
          callId: callId,
          peerId: peerId,
          peerIp: peerIp,
          peerName: peerName,
          peerPort: peerPort,
          isVideo: isVideo,
          isOutgoing: false,
          phase: CallPhase.incomingRinging,
          transport: transport,
          remoteVideoEnabled: isVideo,
          isSpeakerOn: isVideo,
        );
        if (!isUiInForeground()) {
          onShowIncomingNotification(peerId, peerIp, peerName, peerPort, isVideo);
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
        final rtcCand = RTCIceCandidate(
          cand,
          signal['sdpMid'] as String?,
          (signal['sdpMLineIndex'] as num?)?.toInt(),
        );
        if (_pc != null && _remoteDescSet) {
          try {
            await _pc!.addCandidate(rtcCand);
          } catch (_) {}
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
    MediaStream stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia(<String, dynamic>{
        'audio': {
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true,
        },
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
    final hotspotOk = await ensureHotspotMode();
    try {
      await WebRTC.initialize();
    } catch (e) {
      debugPrint('[Call] WebRTC.initialize warning: $e');
    }
    final iceServers = call.isInternet
        ? <Map<String, dynamic>>[
            {'urls': 'stun:stun.l.google.com:19302'},
            {'urls': 'stun:stun1.l.google.com:19302'},
          ]
        : (_remoteStunPort > 0 && call.peerIp.isNotEmpty && call.peerIp != '0.0.0.0'
            ? <Map<String, dynamic>>[
                {'urls': 'stun:${call.peerIp}:$_remoteStunPort'},
              ]
            : <Map<String, dynamic>>[]);
    final iceConfig = <String, dynamic>{
      'iceServers': iceServers,
      'iceTransportPolicy': 'all',
      'candidateNetworkPolicy': 'all',
    };
    debugPrint(
      '[Call] creating PC peer=${call.peerId} (${call.peerIp}:${call.peerPort}) '
      'transport=${call.transport} hotspotOk=$hotspotOk remoteStunPort=$_remoteStunPort '
      'video=${call.isVideo}',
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

    pc.onIceCandidate = (candidate) {
      if (_finalized) return;
      final c = candidate.candidate;
      if (c == null || c.isEmpty) return;
      final active = activeCall.value;
      if (active == null || !active.isActive || active.callId != call.callId) {
        return;
      }
      debugPrint('[Call] local ICE: $c');
      unawaited(
        sendSignal(call.peerId, call.peerIp, call.peerPort, call.transport, {
          'kind': 'ice',
          'callId': call.callId,
          'candidate': c,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex,
        }),
      );
    };

    pc.onIceGatheringState = (state) {
      debugPrint('[Call] iceGatheringState=$state');
    };

    pc.onTrack = (event) {
      if (_finalized) return;
      debugPrint('[Call] onTrack kind=${event.track.kind} streams=${event.streams.length}');
      if (event.streams.isNotEmpty) {
        _remoteStream = event.streams.first;
        remoteRenderer.srcObject = _remoteStream;
        hasRemoteStream.value = true;
        final current = activeCall.value;
        if (current != null &&
            current.isActive &&
            current.callId == call.callId &&
            event.track.kind == 'video') {
          activeCall.value = current.copyWith(remoteVideoEnabled: true);
        }
      }
    };

    pc.onIceConnectionState = (state) {
      debugPrint('[Call] iceConnectionState=$state');
      if (_finalized) return;
      final current = activeCall.value;
      if (current == null || !current.isActive || current.callId != call.callId) {
        return;
      }
      switch (state) {
        case RTCIceConnectionState.RTCIceConnectionStateConnected:
        case RTCIceConnectionState.RTCIceConnectionStateCompleted:
          _onCallConnected();
          break;
        case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
          if (_connectedAt != null && !_finalized) {
            activeCall.value = current.copyWith(phase: CallPhase.reconnecting);
          }
          break;
        case RTCIceConnectionState.RTCIceConnectionStateFailed:
          unawaited(
            sendSignal(call.peerId, call.peerIp, call.peerPort, call.transport, {
              'kind': 'end',
              'callId': call.callId,
            }),
          );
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
      debugPrint('[Call] connectionState=$state');
      if (_finalized) return;
      final current = activeCall.value;
      if (current == null || !current.isActive || current.callId != call.callId) {
        return;
      }
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _onCallConnected();
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          if (_connectedAt != null && !_finalized) {
            activeCall.value = current.copyWith(phase: CallPhase.reconnecting);
          }
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          unawaited(
            sendSignal(call.peerId, call.peerIp, call.peerPort, call.transport, {
              'kind': 'end',
              'callId': call.callId,
            }),
          );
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

    return pc;
  }

  Future<void> _createAndSendOffer(ActiveCallSnapshot call) async {
    try {
      final pc = await _createMediaPeerConnection(call);
      final offer = await pc.createOffer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': call.isVideo,
      });
      await pc.setLocalDescription(offer);
      final sent = await sendSignal(call.peerId, call.peerIp, call.peerPort, call.transport, {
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
      await pc.setRemoteDescription(RTCSessionDescription(offerSdp, 'offer'));
      _remoteDescSet = true;
      await _flushPendingIce();
      final answer = await pc.createAnswer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': call.isVideo,
      });
      await pc.setLocalDescription(answer);
      await sendSignal(call.peerId, call.peerIp, call.peerPort, call.transport, {
        'kind': 'answer',
        'callId': call.callId,
        'sdp': answer.sdp,
      });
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
      } catch (_) {}
    }
  }

  void _onCallConnected() {
    final current = activeCall.value;
    if (current == null || _finalized) return;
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
    activeCall.value =
        current.copyWith(phase: CallPhase.connected, clearNote: true);
  }

  void _startRingTimeout({required bool isOutgoing}) {
    _ringTimer?.cancel();
    _ringTimer = Timer(const Duration(seconds: 45), () {
      final call = activeCall.value;
      if (call == null || !call.isActive || _connectedAt != null) return;
      onCancelIncomingNotification();
      if (isOutgoing) {
        unawaited(
          sendSignal(call.peerId, call.peerIp, call.peerPort, call.transport, {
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
        call.peerId,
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

    _endedDismissTimer?.cancel();
    _endedDismissTimer = Timer(const Duration(milliseconds: 900), () {
      if (_finalized) {
        activeCall.value = null;
      }
    });

    await _cleanupMedia();
  }

  void _resetCallInternals() {
    _ringTimer?.cancel();
    _ringTimer = null;
    _durationTimer?.cancel();
    _durationTimer = null;
    _endedDismissTimer?.cancel();
    _endedDismissTimer = null;
    _pendingRemoteIce.clear();
    _remoteDescSet = false;
    _remoteStunPort = 0;
    _finalized = false;
    _connectedAt = null;
  }

  Future<void> _cleanupMedia() async {
    hasLocalStream.value = false;
    hasRemoteStream.value = false;
    final local = _localStream;
    final pc = _pc;
    _localStream = null;
    _remoteStream = null;
    _pc = null;

    try {
      if (_renderersInitialized) {
        localRenderer.srcObject = null;
        remoteRenderer.srcObject = null;
      }
    } catch (_) {}
    if (local != null) {
      for (final t in local.getTracks()) {
        try {
          await t.stop().timeout(const Duration(milliseconds: 1200));
        } catch (_) {}
      }
      try {
        await local.dispose().timeout(const Duration(milliseconds: 1200));
      } catch (_) {}
    }
    if (pc != null) {
      try {
        await pc.close().timeout(const Duration(milliseconds: 1800));
      } catch (_) {}
    }
    try {
      await Helper.setSpeakerphoneOn(false)
          .timeout(const Duration(milliseconds: 800));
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
