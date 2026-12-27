import 'dart:async';

import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';
import '../widgets/image_preview_screen.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.peer});

  final PeerDevice peer;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  late final AppController _controller;
  final TextEditingController _textController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  int _lastMessageCount = 0;
  bool _lastTypingVisible = false;
  bool _isLocalTyping = false;
  DateTime? _lastTypingSentAt;
  Timer? _typingStopTimer;

  @override
  void initState() {
    super.initState();
    _controller = Get.find<AppController>();
    _textController.addListener(_onTextChanged);
    // Defer reactive unread cleanup until after the first build frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _controller.openChat(widget.peer);
      }
    });
  }

  @override
  void dispose() {
    _typingStopTimer?.cancel();
    _textController.removeListener(_onTextChanged);
    if (_isLocalTyping) {
      unawaited(_controller.setChatTyping(widget.peer, false));
    }
    _controller.closeChat(widget.peer.ip);
    _textController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    final hasText = _textController.text.trim().isNotEmpty;
    if (!hasText) {
      _stopLocalTyping();
      return;
    }

    final now = DateTime.now();
    final shouldPing = !_isLocalTyping ||
        _lastTypingSentAt == null ||
        now.difference(_lastTypingSentAt!).inMilliseconds >= 2500;
    if (shouldPing) {
      _isLocalTyping = true;
      _lastTypingSentAt = now;
      unawaited(_controller.setChatTyping(widget.peer, true));
    }

    _typingStopTimer?.cancel();
    _typingStopTimer = Timer(const Duration(seconds: 3), _stopLocalTyping);
  }

  void _stopLocalTyping() {
    _typingStopTimer?.cancel();
    _typingStopTimer = null;
    if (_isLocalTyping) {
      _isLocalTyping = false;
      _lastTypingSentAt = null;
      unawaited(_controller.setChatTyping(widget.peer, false));
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _send() async {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    _stopLocalTyping();
    _textController.clear();
    await _controller.sendChatMessage(widget.peer, text);
  }

  String _formatClock(int epochMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final peer = widget.peer;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            Obx(() {
              final live = _controller.livePeerFor(peer);
              return CircleAvatar(
                radius: 18,
                backgroundColor: scheme.primaryContainer,
                child: Icon(
                  live.transport == 'wifi_direct'
                      ? Icons.phonelink_ring_rounded
                      : (live.transport == 'internet'
                          ? Icons.public_rounded
                          : Icons.smartphone_rounded),
                  size: 18,
                  color: scheme.primary,
                ),
              );
            }),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    peer.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Obx(() {
                    final typing = _controller.isPeerTyping(peer.ip);
                    final live = _controller.livePeerFor(peer);
                    final statusText = _controller.peerDisplayStatus(live);
                    final isWaiting = live.status == 'waiting_network' ||
                        live.status == 'reconnecting';
                    return Text(
                      typing ? 'typing...' : statusText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: typing
                                ? scheme.primary
                                : (isWaiting
                                    ? const Color(0xFFD97706)
                                    : scheme.onSurfaceVariant),
                            fontWeight: (typing || isWaiting)
                                ? FontWeight.w700
                                : null,
                          ),
                    );
                  }),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Shared files',
            onPressed: () => _showSharedFilesSheet(context),
            icon: const Icon(Icons.folder_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          Obx(() {
            final net = _controller.networkState.value;
            final msg = net.bannerMessage;
            if (msg.isEmpty) return const SizedBox.shrink();
            final bg =
                net.isOffline ? scheme.errorContainer : const Color(0xFFFEF3C7);
            final fg = net.isOffline
                ? scheme.onErrorContainer
                : const Color(0xFF92400E);
            return Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              color: bg,
              child: Row(
                children: [
                  Icon(
                    net.isOffline
                        ? Icons.wifi_off_rounded
                        : Icons.cloud_off_rounded,
                    size: 16,
                    color: fg,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      msg,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: fg,
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                  ),
                ],
              ),
            );
          }),
          Expanded(
            child: Obx(() {
              final timeline = _controller.timelineForPeer(peer.ip);
              final typing = _controller.isPeerTyping(peer.ip);

              if (timeline.length != _lastMessageCount ||
                  typing != _lastTypingVisible) {
                _lastMessageCount = timeline.length;
                _lastTypingVisible = typing;
                _scrollToBottom();
              }

              if (timeline.isEmpty && !typing) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer.withValues(
                              alpha: 0.6,
                            ),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.chat_bubble_outline_rounded,
                            size: 30,
                            color: scheme.primary,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          'Start chatting with ${peer.name}',
                          textAlign: TextAlign.center,
                          style:
                              Theme.of(context).textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Send messages, files, photos, or apps directly over local Wi-Fi or Wi-Fi Direct — no internet required.',
                          textAlign: TextAlign.center,
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                        ),
                      ],
                    ),
                  ),
                );
              }

              final lastSentIndex = timeline.lastIndexWhere(
                (item) => item.message?.isSent == true,
              );

              return ListView.builder(
                controller: _scrollController,
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                itemCount: timeline.length + (typing ? 1 : 0),
                itemBuilder: (context, index) {
                  if (typing && index == timeline.length) {
                    return _TypingBubble(peerName: peer.name);
                  }
                  final item = timeline[index];
                  if (item.activeTransfer != null) {
                    return _buildActiveTransferBubble(
                      context,
                      item.activeTransfer!,
                    );
                  }
                  if (item.transfer != null) {
                    return _buildTransferBubble(context, item.transfer!);
                  }
                  return _buildMessageBubble(
                    context,
                    item.message!,
                    showStatusLabel: index == lastSentIndex,
                  );
                },
              );
            }),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            decoration: BoxDecoration(
              color: scheme.surface,
              border: Border(
                top: BorderSide(
                  color: scheme.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
            ),
            child: SafeArea(
              top: false,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton.filledTonal(
                    tooltip: 'Attach files or apps',
                    onPressed: () => _showAttachSheet(context),
                    icon: const Icon(Icons.attach_file_rounded),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: TextField(
                      controller: _textController,
                      minLines: 1,
                      maxLines: 4,
                      textCapitalization: TextCapitalization.sentences,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => unawaited(_send()),
                      decoration: InputDecoration(
                        hintText: 'Message ${peer.name}...',
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        filled: true,
                        fillColor: scheme.surfaceContainerLow,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide(
                            color: scheme.outlineVariant.withValues(alpha: 0.5),
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide(
                            color: scheme.outlineVariant.withValues(alpha: 0.45),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    tooltip: 'Send message',
                    onPressed: () => unawaited(_send()),
                    icon: const Icon(Icons.send_rounded),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _fileTypeLabel(String kind, String name) {
    if (kind == 'app' || name.toLowerCase().endsWith('.apk')) return 'APK';
    if (name.toLowerCase().endsWith('.apks')) return 'APKS';
    final dot = name.lastIndexOf('.');
    if (dot > 0 && dot < name.length - 1) {
      return name.substring(dot + 1).toUpperCase().substring(
            0,
            (name.length - dot - 1).clamp(1, 5),
          );
    }
    return 'FILE';
  }

  bool _isImageRecord(TransferRecord r) {
    final lower = r.itemName.toLowerCase();
    return r.mimeType.startsWith('image/') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.bmp') ||
        lower.endsWith('.heic');
  }

  bool _isVideoRecord(TransferRecord r) {
    final lower = r.itemName.toLowerCase();
    return r.mimeType.startsWith('video/') ||
        lower.endsWith('.mp4') ||
        lower.endsWith('.mkv') ||
        lower.endsWith('.mov') ||
        lower.endsWith('.webm') ||
        lower.endsWith('.avi');
  }

  bool _isPdfRecord(TransferRecord r) {
    return r.mimeType == 'application/pdf' ||
        r.itemName.toLowerCase().endsWith('.pdf');
  }

  Widget _buildTransferBubble(BuildContext context, TransferRecord record) {
    final scheme = Theme.of(context).colorScheme;
    final isSent = record.direction == 'sent';
    final isFailed = record.status == 'failed' ||
        record.status == 'declined' ||
        record.status == 'cancelled';
    final canOpen = !isFailed &&
        record.savedPath != null &&
        record.savedPath!.isNotEmpty;

    final isImage = _isImageRecord(record);
    final isVideo = _isVideoRecord(record);
    final isPdf = _isPdfRecord(record);

    if (canOpen && (isImage || isVideo)) {
      final thumbRx = _controller.thumbnailObservableFor(record);
      return Align(
        alignment: isSent ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.72,
          ),
          child: Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: isSent ? scheme.primary : scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(18),
                topRight: const Radius.circular(18),
                bottomLeft: Radius.circular(isSent ? 18 : 4),
                bottomRight: Radius.circular(isSent ? 4 : 18),
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () {
                    if (isImage) {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => ImagePreviewScreen(
                            record: record,
                            controller: _controller,
                            initialBytes: thumbRx.value,
                          ),
                        ),
                      );
                    } else {
                      unawaited(_controller.openHistoryRecord(record));
                    }
                  },
                  onLongPress: () => _showTransferActions(context, record),
                  child: Stack(
                    children: [
                      Obx(() {
                        final bytes = thumbRx.value;
                        if (bytes != null && bytes.isNotEmpty) {
                          return Image.memory(
                            bytes,
                            width: double.infinity,
                            height: 205,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                          );
                        }
                        return Container(
                          width: double.infinity,
                          height: 140,
                          color: isSent
                              ? Colors.black.withValues(alpha: 0.16)
                              : scheme.surface.withValues(alpha: 0.7),
                          alignment: Alignment.center,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                isVideo
                                    ? Icons.videocam_rounded
                                    : Icons.image_rounded,
                                size: 36,
                                color: isSent
                                    ? scheme.onPrimary.withValues(alpha: 0.85)
                                    : scheme.primary,
                              ),
                              const SizedBox(height: 6),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                child: Text(
                                  record.itemName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: isSent
                                        ? scheme.onPrimary
                                        : scheme.onSurface,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                      if (isVideo)
                        Positioned.fill(
                          child: Center(
                            child: Container(
                              width: 48,
                              height: 48,
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.52),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 30,
                              ),
                            ),
                          ),
                        ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(8, 18, 8, 6),
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: [
                                Color(0xAA000000),
                                Colors.transparent,
                              ],
                            ),
                          ),
                          child: Row(
                            children: [
                              if (isVideo)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.45),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.videocam_rounded,
                                        size: 11,
                                        color: Colors.white,
                                      ),
                                      const SizedBox(width: 3),
                                      Text(
                                        formatBytes(record.size),
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else
                                Text(
                                  formatBytes(record.size),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              const Spacer(),
                              Text(
                                _formatClock(record.timestampMs),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (isSent) ...[
                                const SizedBox(width: 3),
                                Icon(
                                  record.verified
                                      ? Icons.done_all_rounded
                                      : Icons.done_rounded,
                                  size: 13,
                                  color: Colors.white,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final isApk = isInstallableApk(record.kind, record.mimeType, record.itemName);
    final accent = accentForItem(
      record.kind,
      record.mimeType,
      record.itemName,
      scheme,
    );
    final bubbleColor = isSent
        ? (isFailed ? scheme.errorContainer : scheme.primary)
        : scheme.surfaceContainerHighest;
    final innerColor = isSent
        ? (isFailed
            ? scheme.surface.withValues(alpha: 0.45)
            : Colors.black.withValues(alpha: 0.16))
        : scheme.surface.withValues(alpha: 0.72);
    final textColor = isSent
        ? (isFailed ? scheme.onErrorContainer : scheme.onPrimary)
        : scheme.onSurface;
    final metaColor = isSent
        ? (isFailed
            ? scheme.onErrorContainer.withValues(alpha: 0.85)
            : scheme.onPrimary.withValues(alpha: 0.8))
        : scheme.onSurfaceVariant;
    final pdfThumbRx =
        (canOpen && isPdf) ? _controller.thumbnailObservableFor(record) : null;

    return Align(
      alignment: isSent ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.78,
        ),
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: bubbleColor,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(18),
              topRight: const Radius.circular(18),
              bottomLeft: Radius.circular(isSent ? 18 : 4),
              bottomRight: Radius.circular(isSent ? 4 : 18),
            ),
          ),
          child: Column(
            crossAxisAlignment:
                isSent ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              Material(
                color: innerColor,
                borderRadius: BorderRadius.circular(12),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: canOpen
                      ? () => unawaited(_controller.openHistoryRecord(record))
                      : null,
                  onLongPress: () => _showTransferActions(context, record),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (pdfThumbRx != null)
                        Obx(() {
                          final bytes = pdfThumbRx.value;
                          if (bytes == null || bytes.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          return Container(
                            height: 118,
                            color: Colors.white,
                            child: Image.memory(
                              bytes,
                              fit: BoxFit.cover,
                              alignment: Alignment.topCenter,
                              gaplessPlayback: true,
                            ),
                          );
                        }),
                      Padding(
                        padding: const EdgeInsets.all(10),
                        child: Row(
                          children: [
                            Container(
                              width: 42,
                              height: 42,
                              decoration: BoxDecoration(
                                color: isSent
                                    ? Colors.white.withValues(alpha: 0.18)
                                    : accent.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                iconForItem(
                                  record.kind,
                                  record.mimeType,
                                  record.itemName,
                                ),
                                color: isSent ? textColor : accent,
                                size: 22,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    record.itemName,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: textColor,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${formatBytes(record.size)} · ${_fileTypeLabel(record.kind, record.itemName)}'
                                    '${record.verified ? ' · Verified' : ''}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: metaColor,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (canOpen) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: isSent
                                      ? Colors.white.withValues(alpha: 0.22)
                                      : scheme.primary.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Text(
                                  isApk ? 'Install' : 'Open',
                                  style: TextStyle(
                                    color: isSent ? textColor : scheme.primary,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 4, 6, 1),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      isFailed
                          ? '${record.status[0].toUpperCase()}${record.status.substring(1)}'
                          : _formatClock(record.timestampMs),
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w500,
                        color: metaColor,
                      ),
                    ),
                    if (isSent) ...[
                      const SizedBox(width: 4),
                      Icon(
                        isFailed
                            ? Icons.error_outline_rounded
                            : (record.verified
                                ? Icons.done_all_rounded
                                : Icons.done_rounded),
                        size: 13,
                        color: metaColor,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActiveTransferBubble(
    BuildContext context,
    TransferProgress active,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final isSent = active.direction == 'send';
    final bubbleColor = isSent ? scheme.primary : scheme.surfaceContainerHighest;
    final textColor = isSent ? scheme.onPrimary : scheme.onSurface;
    final metaColor = isSent
        ? scheme.onPrimary.withValues(alpha: 0.82)
        : scheme.onSurfaceVariant;
    final eta = formatEta(active.etaSeconds);
    final pct = (active.progress * 100).round();
    final isCancelled = active.status == 'cancelled';
    final isFailed = active.status == 'failed';
    final isStopped = isCancelled || isFailed;
    final canRetry =
        isStopped && isSent && _controller.canRetryTransfer(active.batchId);

    return Align(
      alignment: isSent ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.78,
        ),
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          decoration: BoxDecoration(
            color: isFailed
                ? scheme.errorContainer
                : (isCancelled
                    ? (isSent
                        ? bubbleColor.withValues(alpha: 0.78)
                        : scheme.surfaceContainerHighest)
                    : bubbleColor),
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(18),
              topRight: const Radius.circular(18),
              bottomLeft: Radius.circular(isSent ? 18 : 4),
              bottomRight: Radius.circular(isSent ? 4 : 18),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    isFailed
                        ? Icons.error_outline_rounded
                        : (isCancelled
                            ? Icons.cancel_outlined
                            : (isSent
                                ? Icons.upload_rounded
                                : Icons.download_rounded)),
                    size: 18,
                    color: isFailed ? scheme.onErrorContainer : textColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      active.itemName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isFailed ? scheme.onErrorContainer : textColor,
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                  if (isStopped) ...[
                    if (canRetry)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Retry transfer',
                        onPressed: () =>
                            _controller.retryTransfer(active.batchId),
                        icon: Icon(
                          Icons.refresh_rounded,
                          size: 18,
                          color: isFailed ? scheme.onErrorContainer : textColor,
                        ),
                      ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Remove',
                      onPressed: () =>
                          _controller.dismissFinishedTransfer(active.batchId),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: isFailed ? scheme.onErrorContainer : textColor,
                      ),
                    ),
                  ] else ...[
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: active.status == 'paused'
                          ? 'Resume transfer'
                          : 'Pause transfer',
                      onPressed: () => active.status == 'paused'
                          ? _controller.resumeTransfer(active.batchId)
                          : _controller.pauseTransfer(active.batchId),
                      icon: Icon(
                        active.status == 'paused'
                            ? Icons.play_arrow_rounded
                            : Icons.pause_rounded,
                        size: 18,
                        color: textColor,
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Cancel transfer',
                      onPressed: () =>
                          _controller.cancelTransfer(active.batchId),
                      icon: Icon(Icons.close_rounded, size: 18, color: textColor),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              LinearProgressIndicator(
                value: isStopped
                    ? active.progress
                    : (active.totalBytes > 0
                        ? active.progress
                        : (active.status == 'paused' ? 0 : null)),
                backgroundColor: isFailed
                    ? scheme.onErrorContainer.withValues(alpha: 0.18)
                    : (isSent
                        ? Colors.white.withValues(alpha: 0.25)
                        : scheme.surface),
                color: isFailed
                    ? scheme.error
                    : (isCancelled
                        ? (isSent ? Colors.white70 : scheme.outline)
                        : (isSent ? Colors.white : scheme.primary)),
                borderRadius: BorderRadius.circular(6),
              ),
              const SizedBox(height: 5),
              Text(
                isCancelled
                    ? 'Cancelled · $pct% · '
                        '${formatBytes(active.bytesTransferred)}'
                        '${active.totalBytes > 0 ? ' / ${formatBytes(active.totalBytes)}' : ''}'
                    : (isFailed
                        ? 'Failed${active.error != null && active.error!.isNotEmpty ? ' · ${active.error}' : ''}'
                        : (active.status == 'paused'
                            ? 'Paused · $pct% · '
                                '${formatBytes(active.bytesTransferred)}'
                                '${active.totalBytes > 0 ? ' / ${formatBytes(active.totalBytes)}' : ''}'
                            : '${isSent ? 'Sending' : 'Receiving'} · $pct% · '
                                '${formatSpeed(active.speedBps)}'
                                '${eta.isNotEmpty ? ' · $eta' : ''}')),
                style: TextStyle(
                  color: isFailed ? scheme.onErrorContainer : metaColor,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showAttachSheet(BuildContext context) async {
    final peer = widget.peer;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Share with ${peer.name}',
                  style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _attachOption(
                      ctx,
                      icon: Icons.insert_drive_file_rounded,
                      label: 'Document',
                      color: const Color(0xFF4F46E5),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        unawaited(_controller.pickAndSendFiles(peer));
                      },
                    ),
                    _attachOption(
                      ctx,
                      icon: Icons.photo_library_rounded,
                      label: 'Gallery',
                      color: const Color(0xFF0EA5E9),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        unawaited(
                          _controller.pickAndSendFiles(
                            peer,
                            extraMimeTypes: const ['image/*', 'video/*'],
                          ),
                        );
                      },
                    ),
                    _attachOption(
                      ctx,
                      icon: Icons.headphones_rounded,
                      label: 'Audio',
                      color: const Color(0xFFEC4899),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        unawaited(
                          _controller.pickAndSendFiles(
                            peer,
                            mimeType: 'audio/*',
                          ),
                        );
                      },
                    ),
                    _attachOption(
                      ctx,
                      icon: Icons.android_rounded,
                      label: 'Apps',
                      color: const Color(0xFF16A34A),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        unawaited(_showAppPickerSheet(context));
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _attachOption(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: color.withValues(alpha: 0.28),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Icon(icon, color: Colors.white, size: 26),
            ),
            const SizedBox(height: 8),
            Text(
              label,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showAppPickerSheet(BuildContext context) async {
    if (!_controller.appsLoadedOnce && !_controller.loadingApps.value) {
      unawaited(_controller.loadInstalledApps());
    }
    final selected = <String, InstalledApp>{};
    var query = '';

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.72,
              child: SafeArea(
                top: false,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Send Apps to ${widget.peer.name}',
                              style:
                                  Theme.of(ctx).textTheme.titleMedium?.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                            ),
                          ),
                          FilledButton(
                            onPressed: selected.isEmpty
                                ? null
                                : () {
                                    final items = selected.values
                                        .map((a) => a.toShareItem())
                                        .toList();
                                    Navigator.of(ctx).pop();
                                    unawaited(
                                      _controller.sendFilesDirectlyToPeer(
                                        widget.peer,
                                        items,
                                      ),
                                    );
                                  },
                            child: Text(
                              selected.isEmpty
                                  ? 'Send'
                                  : 'Send (${selected.length})',
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: TextField(
                        onChanged: (v) =>
                            setSheetState(() => query = v.trim().toLowerCase()),
                        decoration: InputDecoration(
                          hintText: 'Search installed apps...',
                          prefixIcon: const Icon(Icons.search_rounded),
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Obx(() {
                        if (_controller.loadingApps.value) {
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }
                        final apps = _controller.installedApps
                            .where(
                              (a) =>
                                  query.isEmpty ||
                                  a.name.toLowerCase().contains(query) ||
                                  a.packageName.toLowerCase().contains(query),
                            )
                            .toList();
                        if (apps.isEmpty) {
                          return const Center(
                            child: Text('No matching apps found'),
                          );
                        }
                        return ListView.builder(
                          itemCount: apps.length,
                          itemBuilder: (_, i) {
                            final app = apps[i];
                            final checked =
                                selected.containsKey(app.packageName);
                            final iconRx = _controller
                                .iconObservableFor(app.packageName);
                            return CheckboxListTile(
                              value: checked,
                              onChanged: (_) {
                                setSheetState(() {
                                  if (checked) {
                                    selected.remove(app.packageName);
                                  } else {
                                    selected[app.packageName] = app;
                                  }
                                });
                              },
                              secondary: Obx(() {
                                final bytes = iconRx.value;
                                if (bytes != null) {
                                  return Image.memory(
                                    bytes,
                                    width: 38,
                                    height: 38,
                                  );
                                }
                                return const Icon(
                                  Icons.android_rounded,
                                  color: Color(0xFF16A34A),
                                );
                              }),
                              title: Text(
                                app.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${app.versionName} · ${formatBytes(app.size)}',
                              ),
                            );
                          },
                        );
                      }),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _showSharedFilesSheet(BuildContext context) async {
    final peer = widget.peer;
    final scheme = Theme.of(context).colorScheme;
    var filter = 'all'; // 'all', 'sent', 'received'
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return SafeArea(
              top: false,
              child: Obx(() {
                final allRecords = _controller.recordsForPeer(peer.ip);
                final sentCount =
                    allRecords.where((r) => r.direction == 'sent').length;
                final receivedCount = allRecords.length - sentCount;
                final records = switch (filter) {
                  'sent' => allRecords
                      .where((r) => r.direction == 'sent')
                      .toList(),
                  'received' => allRecords
                      .where((r) => r.direction != 'sent')
                      .toList(),
                  _ => allRecords,
                };
                return ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(ctx).size.height * 0.72,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          'Shared with ${peer.name}',
                          style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                        const SizedBox(height: 10),
                        SegmentedButton<String>(
                          showSelectedIcon: false,
                          segments: [
                            ButtonSegment(
                              value: 'all',
                              label: Text('All (${allRecords.length})'),
                            ),
                            ButtonSegment(
                              value: 'sent',
                              label: Text('Sent ($sentCount)'),
                            ),
                            ButtonSegment(
                              value: 'received',
                              label: Text('Received ($receivedCount)'),
                            ),
                          ],
                          selected: {filter},
                          onSelectionChanged: (sel) =>
                              setSheetState(() => filter = sel.first),
                        ),
                        const SizedBox(height: 12),
                        if (records.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 28),
                            child: Text(
                              allRecords.isEmpty
                                  ? 'No files shared with ${peer.name} yet. Tap the attach icon to send files or apps.'
                                  : (filter == 'sent'
                                      ? 'No sent files yet.'
                                      : 'No received files yet.'),
                              textAlign: TextAlign.center,
                              style: Theme.of(ctx)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                            ),
                          )
                        else
                          Flexible(
                            child: ListView.separated(
                              shrinkWrap: true,
                              itemCount: records.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 6),
                              itemBuilder: (_, i) {
                                final r = records[i];
                                final isSent = r.direction == 'sent';
                                final accent = accentForItem(
                                  r.kind,
                                  r.mimeType,
                                  r.itemName,
                                  scheme,
                                );
                                final apk = isInstallableApk(
                                  r.kind,
                                  r.mimeType,
                                  r.itemName,
                                );
                                return ListTile(
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  tileColor: scheme.surfaceContainerLow,
                                  leading: CircleAvatar(
                                    backgroundColor:
                                        accent.withValues(alpha: 0.15),
                                    child: Icon(
                                      iconForItem(
                                        r.kind,
                                        r.mimeType,
                                        r.itemName,
                                      ),
                                      color: accent,
                                      size: 20,
                                    ),
                                  ),
                                  title: Text(
                                    r.itemName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  subtitle: Row(
                                    children: [
                                      Icon(
                                        isSent
                                            ? Icons.call_made_rounded
                                            : Icons.call_received_rounded,
                                        size: 13,
                                        color: isSent
                                            ? scheme.primary
                                            : const Color(0xFF16A34A),
                                      ),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: Text(
                                          '${isSent ? 'Sent' : 'Received'} · '
                                          '${formatBytes(r.size)} · '
                                          '${formatTimestamp(r.timestampMs)}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                  trailing: r.savedPath != null
                                      ? TextButton(
                                          onPressed: () {
                                            Navigator.of(ctx).pop();
                                            unawaited(
                                              _controller.openHistoryRecord(r),
                                            );
                                          },
                                          child:
                                              Text(apk ? 'Install' : 'Open'),
                                        )
                                      : null,
                                );
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              }),
            );
          },
        );
      },
    );
  }

  Future<void> _showMessageActions(BuildContext context, ChatMessage msg) async {
    final scheme = Theme.of(context).colorScheme;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: const Text('Copy text'),
              onTap: () {
                Clipboard.setData(ClipboardData(text: msg.text));
                Navigator.of(ctx).pop();
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: scheme.error),
              title: Text(
                'Delete message',
                style: TextStyle(color: scheme.error),
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                _controller.deleteMessage(widget.peer.ip, msg.id);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _showTransferActions(
    BuildContext context,
    TransferRecord record,
  ) async {
    final scheme = Theme.of(context).colorScheme;
    final apk = isInstallableApk(record.kind, record.mimeType, record.itemName);
    final canOpen = record.savedPath != null && record.savedPath!.isNotEmpty;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canOpen)
              ListTile(
                leading: Icon(
                  apk ? Icons.install_mobile_rounded : Icons.open_in_new_rounded,
                ),
                title: Text(apk ? 'Install APK' : 'Open file'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_controller.openHistoryRecord(record));
                },
              ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: scheme.error),
              title: Text(
                'Delete from chat',
                style: TextStyle(color: scheme.error),
              ),
              subtitle: Text(record.itemName, maxLines: 1),
              onTap: () {
                Navigator.of(ctx).pop();
                unawaited(_controller.deleteTransferRecord(record.id));
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _buildMessageBubble(
    BuildContext context,
    ChatMessage msg, {
    required bool showStatusLabel,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isSent = msg.isSent;
    final isFailed = msg.status == 'failed';
    final isRead = msg.status == 'read';

    final bubbleColor = isSent
        ? (isFailed ? scheme.errorContainer : scheme.primary)
        : scheme.surfaceContainerHighest;
    final textColor = isSent
        ? (isFailed ? scheme.onErrorContainer : scheme.onPrimary)
        : scheme.onSurface;
    final metaColor = isSent
        ? (isFailed
            ? scheme.onErrorContainer.withValues(alpha: 0.85)
            : scheme.onPrimary.withValues(alpha: 0.78))
        : scheme.onSurfaceVariant;

    final readAccent = isDark ? const Color(0xFF0369A1) : const Color(0xFF67E8F9);
    final statusColor = isRead ? readAccent : metaColor;

    final statusIcon = switch (msg.status) {
      'sending' => Icons.schedule_rounded,
      'received' || 'read' => Icons.done_all_rounded,
      'failed' => Icons.error_outline_rounded,
      _ => Icons.done_rounded,
    };

    final statusLabel = switch (msg.status) {
      'sending' => 'Sending',
      'received' => 'Received',
      'read' => 'Read',
      'failed' => 'Failed · Tap to retry',
      _ => 'Sent',
    };

    return Align(
      alignment: isSent ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.76,
        ),
        child: GestureDetector(
          onTap: isFailed
              ? () => _controller.retryChatMessage(widget.peer, msg)
              : null,
          onLongPress: () => _showMessageActions(context, msg),
          child: Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.fromLTRB(14, 9, 14, 7),
            decoration: BoxDecoration(
              color: bubbleColor,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(18),
                topRight: const Radius.circular(18),
                bottomLeft: Radius.circular(isSent ? 18 : 4),
                bottomRight: Radius.circular(isSent ? 4 : 18),
              ),
            ),
            child: Column(
              crossAxisAlignment:
                  isSent ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                SelectableText(
                  msg.text,
                  style: TextStyle(color: textColor, fontSize: 15),
                ),
                const SizedBox(height: 3),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      isFailed
                          ? statusLabel
                          : (isSent && showStatusLabel
                              ? '${_formatClock(msg.timestampMs)} · $statusLabel'
                              : _formatClock(msg.timestampMs)),
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: isRead && showStatusLabel
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: isSent && showStatusLabel && isRead
                            ? readAccent
                            : metaColor,
                      ),
                    ),
                    if (isSent) ...[
                      const SizedBox(width: 4),
                      Tooltip(
                        message: statusLabel,
                        child: Icon(
                          statusIcon,
                          size: 14,
                          color: statusColor,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TypingBubble extends StatefulWidget {
  const _TypingBubble({required this.peerName});

  final String peerName;

  @override
  State<_TypingBubble> createState() => _TypingBubbleState();
}

class _TypingBubbleState extends State<_TypingBubble>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat();
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(18),
            topRight: Radius.circular(18),
            bottomLeft: Radius.circular(4),
            bottomRight: Radius.circular(18),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedBuilder(
              animation: _anim,
              builder: (context, _) {
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < 3; i++)
                      _dot(scheme.onSurfaceVariant, (_anim.value + i * 0.22) % 1.0),
                  ],
                );
              },
            ),
            const SizedBox(width: 8),
            Text(
              '${widget.peerName} is typing...',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dot(Color color, double phase) {
    final opacity = phase < 0.5 ? 0.35 + (phase * 1.3) : 1.0 - ((phase - 0.5) * 1.3);
    return Container(
      width: 6,
      height: 6,
      margin: const EdgeInsets.symmetric(horizontal: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: opacity.clamp(0.25, 1.0)),
        shape: BoxShape.circle,
      ),
    );
  }
}
