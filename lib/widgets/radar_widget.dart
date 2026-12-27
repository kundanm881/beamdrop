import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/models.dart';

class RadarWidget extends StatefulWidget {
  const RadarWidget({
    super.key,
    required this.deviceName,
    required this.peers,
    required this.isScanning,
    required this.onPeerTap,
    this.onCenterTap,
  });

  final String deviceName;
  final List<PeerDevice> peers;
  final bool isScanning;
  final ValueChanged<PeerDevice> onPeerTap;
  final VoidCallback? onCenterTap;

  @override
  State<RadarWidget> createState() => _RadarWidgetState();
}

class _RadarWidgetState extends State<RadarWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2800),
    );
    if (widget.isScanning) {
      _controller.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant RadarWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isScanning && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!widget.isScanning && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final visiblePeers = widget.peers.take(6).toList();

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = math.min(constraints.maxWidth, 270.0);
        final center = Offset(size / 2, size / 2);
        final ringRadius = size * 0.36;

        return Center(
          child: SizedBox(
            width: size,
            height: size,
            child: Stack(
              alignment: Alignment.center,
              children: [
                RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _controller,
                    builder: (context, _) {
                      return CustomPaint(
                        isComplex: true,
                        willChange: widget.isScanning,
                        size: Size(size, size),
                        painter: _RadarPainter(
                          progress: _controller.value,
                          primaryColor: scheme.primary,
                          secondaryColor: scheme.tertiary,
                          outlineColor: scheme.outlineVariant,
                          isScanning: widget.isScanning,
                        ),
                      );
                    },
                  ),
                ),
                // Center local device icon (aligned to exact radar center)
                GestureDetector(
                  onTap: widget.onCenterTap,
                  child: Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: widget.isScanning
                            ? [scheme.primary, scheme.tertiary]
                            : [
                                scheme.surfaceContainerHighest,
                                scheme.surfaceContainerHigh,
                              ],
                      ),
                      border: widget.isScanning
                          ? null
                          : Border.all(
                              color: scheme.primary.withValues(alpha: 0.45),
                              width: 1.5,
                            ),
                      boxShadow: widget.isScanning
                          ? [
                              BoxShadow(
                                color: scheme.primary.withValues(alpha: 0.35),
                                blurRadius: 18,
                                spreadRadius: 2,
                              ),
                            ]
                          : null,
                    ),
                    child: Icon(
                      widget.isScanning
                          ? Icons.wifi_tethering_rounded
                          : Icons.radar_rounded,
                      color: widget.isScanning
                          ? scheme.onPrimary
                          : scheme.primary,
                      size: 30,
                    ),
                  ),
                ),
                // Device name label positioned below center without offsetting the icon
                Positioned(
                  top: center.dy + 36,
                  left: 16,
                  right: 16,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surface.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: scheme.outlineVariant.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Text(
                        widget.deviceName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                  ),
                ),
                // Positioned peer bubbles
                for (var i = 0; i < visiblePeers.length; i++)
                  _buildPeerNode(
                    context,
                    peer: visiblePeers[i],
                    index: i,
                    total: visiblePeers.length,
                    center: center,
                    radius: ringRadius,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildPeerNode(
    BuildContext context, {
    required PeerDevice peer,
    required int index,
    required int total,
    required Offset center,
    required double radius,
  }) {
    final angle = (-math.pi / 2) + (2 * math.pi * index / total);
    final dx = center.dx + math.cos(angle) * radius - 34;
    final dy = center.dy + math.sin(angle) * radius - 26;
    final scheme = Theme.of(context).colorScheme;
    final nodeColor = switch (peer.transport) {
      'wifi_direct' => const Color(0xFF8B5CF6),
      'manual' => const Color(0xFFF59E0B),
      _ => const Color(0xFF0EA5E9),
    };

    return Positioned(
      left: dx,
      top: dy,
      child: GestureDetector(
        onTap: () => widget.onPeerTap(peer),
        child: SizedBox(
          width: 68,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: nodeColor.withValues(alpha: 0.16),
                  border: Border.all(
                    color: peer.status == 'connected'
                        ? const Color(0xFF16A34A)
                        : nodeColor,
                    width: 2,
                  ),
                ),
                child: Icon(
                  peer.transport == 'wifi_direct'
                      ? Icons.phonelink_ring_rounded
                      : Icons.smartphone_rounded,
                  size: 20,
                  color: nodeColor,
                ),
              ),
              const SizedBox(height: 2),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  peer.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RadarPainter extends CustomPainter {
  _RadarPainter({
    required this.progress,
    required this.primaryColor,
    required this.secondaryColor,
    required this.outlineColor,
    required this.isScanning,
  });

  final double progress;
  final Color primaryColor;
  final Color secondaryColor;
  final Color outlineColor;
  final bool isScanning;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxRadius = math.min(size.width, size.height) * 0.48;

    // Static concentric guide rings
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = outlineColor.withValues(alpha: 0.45);

    for (final factor in const [0.38, 0.68, 0.98]) {
      canvas.drawCircle(center, maxRadius * factor, ringPaint);
    }

    if (!isScanning) return;

    // Expanding pulse waves
    for (var i = 0; i < 2; i++) {
      final phase = (progress + i * 0.5) % 1.0;
      final radius = maxRadius * (0.2 + 0.8 * phase);
      final alpha = (1.0 - phase) * 0.32;
      final pulsePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..color = primaryColor.withValues(alpha: alpha);
      canvas.drawCircle(center, radius, pulsePaint);
    }

    // Sweeping beam arc
    final sweepAngle = progress * 2 * math.pi;
    final sweepRect = Rect.fromCircle(center: center, radius: maxRadius);
    final sweepPaint = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: math.pi * 2,
        colors: [
          Colors.transparent,
          primaryColor.withValues(alpha: 0.0),
          secondaryColor.withValues(alpha: 0.22),
          primaryColor.withValues(alpha: 0.32),
        ],
        stops: const [0.0, 0.72, 0.92, 1.0],
        transform: GradientRotation(sweepAngle),
      ).createShader(sweepRect);

    canvas.drawCircle(center, maxRadius, sweepPaint);
  }

  @override
  bool shouldRepaint(covariant _RadarPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.isScanning != isScanning ||
        oldDelegate.primaryColor != primaryColor;
  }
}
