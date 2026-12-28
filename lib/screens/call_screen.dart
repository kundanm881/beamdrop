import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_controller.dart';

class CallScreen extends StatefulWidget {
  const CallScreen({super.key});

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen>
    with SingleTickerProviderStateMixin {
  late final AppController _controller;
  late final AnimationController _pulseController;
  Worker? _closeWorker;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _controller = Get.find<AppController>();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);

    _closeWorker = ever<ActiveCallSnapshot?>(_controller.activeCall, (call) {
      if (call == null && mounted && !_closing) {
        _closing = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        });
      }
    });
  }

  @override
  void dispose() {
    _closeWorker?.dispose();
    _pulseController.dispose();
    _controller.markCallScreenClosed();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final call = _controller.activeCall.value;
      final allowPop = call == null || !call.isActive;
      final isVideoActive = call != null &&
          call.isVideo &&
          call.phase != CallPhase.incomingRinging &&
          call.phase != CallPhase.outgoingRinging;

      return PopScope(
        canPop: allowPop,
        child: Scaffold(
          backgroundColor: const Color(0xFF0B1320),
          body: call == null
              ? const SizedBox.shrink()
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    if (isVideoActive &&
                        _controller.hasRemoteVideoStream.value &&
                        call.remoteVideoEnabled)
                      RTCVideoView(
                        _controller.callRemoteRenderer,
                        objectFit:
                            RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                      )
                    else
                      _buildGradientBackdrop(call),
                    SafeArea(
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
                            child: Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        call.isInternet
                                            ? Icons.public_rounded
                                            : Icons.wifi_rounded,
                                        size: 14,
                                        color: Colors.white70,
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        call.isInternet ? 'Internet' : 'Local',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const Spacer(),
                                if (call.isVideo && isVideoActive)
                                  IconButton(
                                    tooltip: 'Switch camera',
                                    style: IconButton.styleFrom(
                                      backgroundColor:
                                          Colors.white.withValues(alpha: 0.14),
                                    ),
                                    onPressed: _controller.switchCallCamera,
                                    icon: const Icon(
                                      Icons.cameraswitch_rounded,
                                      color: Colors.white,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (!isVideoActive ||
                              !_controller.hasRemoteVideoStream.value ||
                              !call.remoteVideoEnabled) ...[
                            const Spacer(),
                            _buildAvatarHero(call),
                            const SizedBox(height: 22),
                            Text(
                              call.peerName,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 28,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              call.phaseLabel,
                              style: TextStyle(
                                color: call.phase == CallPhase.reconnecting
                                    ? const Color(0xFFFBBF24)
                                    : Colors.white70,
                                fontSize: 16,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const Spacer(flex: 2),
                          ] else ...[
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Column(
                                children: [
                                  Text(
                                    call.peerName,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 22,
                                      fontWeight: FontWeight.w700,
                                      shadows: [
                                        Shadow(
                                          blurRadius: 10,
                                          color: Colors.black54,
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    call.phaseLabel,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      shadows: [
                                        Shadow(
                                          blurRadius: 8,
                                          color: Colors.black54,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Spacer(),
                          ],
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                            child: call.phase == CallPhase.incomingRinging
                                ? _buildIncomingControls(call)
                                : _buildActiveControls(call),
                          ),
                        ],
                      ),
                    ),
                    if (call.isVideo &&
                        _controller.hasLocalVideoStream.value &&
                        !call.isCameraOff)
                      Positioned(
                        right: 16,
                        bottom: 128,
                        width: 112,
                        height: 156,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(18),
                          child: Container(
                            decoration: BoxDecoration(
                              color: Colors.black87,
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.35),
                                width: 1.5,
                              ),
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: RTCVideoView(
                              _controller.callLocalRenderer,
                              mirror: true,
                              objectFit: RTCVideoViewObjectFit
                                  .RTCVideoViewObjectFitCover,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      );
    });
  }

  Widget _buildGradientBackdrop(ActiveCallSnapshot call) {
    final topColor =
        call.isVideo ? const Color(0xFF0F172A) : const Color(0xFF0C2D3E);
    final bottomColor =
        call.isVideo ? const Color(0xFF1E1B4B) : const Color(0xFF0A121F);
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [topColor, bottomColor],
        ),
      ),
    );
  }

  Widget _buildAvatarHero(ActiveCallSnapshot call) {
    final shouldPulse = call.phase == CallPhase.outgoingRinging ||
        call.phase == CallPhase.incomingRinging ||
        call.phase == CallPhase.connecting;

    return AnimatedBuilder(
      animation: _pulseController,
      builder: (context, child) {
        final scale = shouldPulse ? (1.0 + _pulseController.value * 0.22) : 1.0;
        final alpha = shouldPulse ? (0.28 - _pulseController.value * 0.14) : 0.14;
        return Stack(
          alignment: Alignment.center,
          children: [
            Transform.scale(
              scale: scale,
              child: Container(
                width: 136,
                height: 136,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFF0EA5E9).withValues(alpha: alpha),
                ),
              ),
            ),
            child!,
          ],
        );
      },
      child: CircleAvatar(
        radius: 54,
        backgroundColor: const Color(0xFF0E7490),
        child: Icon(
          call.isVideo ? Icons.videocam_rounded : Icons.person_rounded,
          size: 52,
          color: Colors.white,
        ),
      ),
    );
  }

  Widget _buildIncomingControls(ActiveCallSnapshot call) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _roundAction(
          icon: Icons.call_end_rounded,
          label: 'Decline',
          bg: const Color(0xFFDC2626),
          size: 68,
          onTap: _controller.declineCall,
        ),
        _roundAction(
          icon: call.isVideo ? Icons.videocam_rounded : Icons.call_rounded,
          label: 'Accept',
          bg: const Color(0xFF16A34A),
          size: 68,
          onTap: _controller.acceptCall,
        ),
      ],
    );
  }

  Widget _buildActiveControls(ActiveCallSnapshot call) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(32),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _roundAction(
            icon: call.isMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
            label: call.isMuted ? 'Unmute' : 'Mute',
            bg: call.isMuted
                ? Colors.white
                : Colors.white.withValues(alpha: 0.16),
            fg: call.isMuted ? const Color(0xFF0F172A) : Colors.white,
            onTap: _controller.toggleCallMute,
          ),
          if (call.isVideo)
            _roundAction(
              icon: call.isCameraOff
                  ? Icons.videocam_off_rounded
                  : Icons.videocam_rounded,
              label: call.isCameraOff ? 'Cam off' : 'Camera',
              bg: call.isCameraOff
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.16),
              fg: call.isCameraOff ? const Color(0xFF0F172A) : Colors.white,
              onTap: _controller.toggleCallCamera,
            ),
          _roundAction(
            icon: call.isSpeakerOn
                ? Icons.volume_up_rounded
                : Icons.volume_down_rounded,
            label: 'Speaker',
            bg: call.isSpeakerOn
                ? Colors.white
                : Colors.white.withValues(alpha: 0.16),
            fg: call.isSpeakerOn ? const Color(0xFF0F172A) : Colors.white,
            onTap: _controller.toggleCallSpeaker,
          ),
          _roundAction(
            icon: Icons.call_end_rounded,
            label: 'End',
            bg: const Color(0xFFDC2626),
            onTap: _controller.endCall,
          ),
        ],
      ),
    );
  }

  Widget _roundAction({
    required IconData icon,
    required String label,
    required Color bg,
    Color fg = Colors.white,
    double size = 56,
    required VoidCallback onTap,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: bg,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(icon, color: fg, size: size * 0.46),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          label,
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}
