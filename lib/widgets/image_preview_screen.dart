import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';

class ImagePreviewScreen extends StatefulWidget {
  const ImagePreviewScreen({
    super.key,
    required this.record,
    required this.controller,
    this.initialBytes,
  });

  final TransferRecord record;
  final AppController controller;
  final Uint8List? initialBytes;

  @override
  State<ImagePreviewScreen> createState() => _ImagePreviewScreenState();
}

class _ImagePreviewScreenState extends State<ImagePreviewScreen> {
  Uint8List? _bytes;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _bytes = widget.initialBytes;
    _loading = _bytes == null;
    unawaited(_loadFullImage());
  }

  Future<void> _loadFullImage() async {
    final full = await widget.controller.loadFullImageBytes(widget.record);
    if (!mounted) return;
    setState(() {
      if (full != null && full.isNotEmpty) {
        _bytes = full;
      }
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.record;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              r.itemName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 15),
            ),
            Text(
              '${r.direction == 'sent' ? 'Sent' : 'Received'} · '
              '${formatBytes(r.size)} · ${formatTimestamp(r.timestampMs)}',
              style: const TextStyle(color: Colors.white70, fontSize: 11),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Open with',
            onPressed: () => unawaited(widget.controller.openHistoryRecord(r)),
            icon: const Icon(Icons.open_in_new_rounded, color: Colors.white),
          ),
        ],
      ),
      body: Center(
        child: _bytes != null
            ? InteractiveViewer(
                minScale: 0.7,
                maxScale: 4.5,
                child: Image.memory(
                  _bytes!,
                  fit: BoxFit.contain,
                ),
              )
            : _loading
                ? const CircularProgressIndicator(color: Colors.white)
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.broken_image_outlined,
                        color: Colors.white54,
                        size: 56,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Preview unavailable',
                        style: TextStyle(color: Colors.white70),
                      ),
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        onPressed: () =>
                            unawaited(widget.controller.openHistoryRecord(r)),
                        icon: const Icon(Icons.open_in_new_rounded),
                        label: const Text('Open File'),
                      ),
                    ],
                  ),
      ),
    );
  }
}
