import 'dart:async';

import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';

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
            CircleAvatar(
              radius: 18,
              backgroundColor: scheme.primaryContainer,
              child: Icon(
                peer.transport == 'wifi_direct'
                    ? Icons.phonelink_ring_rounded
                    : Icons.smartphone_rounded,
                size: 18,
                color: scheme.primary,
              ),
            ),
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
                    return Text(
                      typing
                          ? 'typing...'
                          : (peer.canSendDirectly
                              ? '${transportLabel(peer.transport)} · ${peer.ip}:${peer.port}'
                              : transportLabel(peer.transport)),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: typing
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                            fontWeight: typing ? FontWeight.w700 : null,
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
          Obx(() {
            final hasMessages =
                _controller.messagesForPeer(peer.ip).isNotEmpty;
            if (!hasMessages) return const SizedBox.shrink();
            return IconButton(
              tooltip: 'Clear chat',
              onPressed: () => _controller.clearChat(peer.ip),
              icon: const Icon(Icons.delete_outline_rounded),
            );
          }),
        ],
      ),
      body: Column(
        children: [
          Obx(() {
            TransferProgress? active;
            for (final t in _controller.activeTransfers.values) {
              if (!t.isFinished && t.peerIp == peer.ip) {
                active = t;
                break;
              }
            }
            if (active == null) return const SizedBox.shrink();
            return _buildActiveTransferStrip(context, active);
          }),
          Expanded(
            child: Obx(() {
              final messages = _controller.messagesForPeer(peer.ip);
              final typing = _controller.isPeerTyping(peer.ip);

              if (messages.length != _lastMessageCount ||
                  typing != _lastTypingVisible) {
                _lastMessageCount = messages.length;
                _lastTypingVisible = typing;
                _scrollToBottom();
              }

              if (messages.isEmpty && !typing) {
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
                          'Messages are sent directly over your local Wi-Fi or Wi-Fi Direct connection — no internet required.',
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

              final lastSentIndex = messages.lastIndexWhere((m) => m.isSent);

              return ListView.builder(
                controller: _scrollController,
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                itemCount: messages.length + (typing ? 1 : 0),
                itemBuilder: (context, index) {
                  if (typing && index == messages.length) {
                    return _TypingBubble(peerName: peer.name);
                  }
                  final msg = messages[index];
                  return _buildMessageBubble(
                    context,
                    msg,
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

  Widget _buildActiveTransferStrip(
    BuildContext context,
    TransferProgress active,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final eta = formatEta(active.etaSeconds);
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                active.direction == 'send'
                    ? Icons.upload_rounded
                    : Icons.download_rounded,
                size: 16,
                color: scheme.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${active.direction == 'send' ? 'Sending' : 'Receiving'} ${active.itemName}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ),
              Text(
                eta.isEmpty
                    ? formatSpeed(active.speedBps)
                    : '${formatSpeed(active.speedBps)} · $eta',
                style: Theme.of(context).textTheme.labelSmall,
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Cancel transfer',
                onPressed: () => _controller.cancelTransfer(active.batchId),
                icon: const Icon(Icons.close_rounded, size: 16),
              ),
            ],
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: active.totalBytes > 0 ? active.progress : null,
            borderRadius: BorderRadius.circular(6),
          ),
        ],
      ),
    );
  }

  Future<void> _showAttachSheet(BuildContext context) async {
    final peer = widget.peer;
    final scheme = Theme.of(context).colorScheme;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Send to ${peer.name}',
                  style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 12),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  leading: CircleAvatar(
                    backgroundColor: scheme.primaryContainer,
                    child: Icon(
                      Icons.insert_drive_file_rounded,
                      color: scheme.primary,
                    ),
                  ),
                  title: const Text('Files & Documents'),
                  subtitle: const Text('Pick any file, PDF, archive, etc.'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    unawaited(_controller.pickAndSendFiles(peer));
                  },
                ),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  leading: CircleAvatar(
                    backgroundColor:
                        const Color(0xFF0EA5E9).withValues(alpha: 0.16),
                    child: const Icon(
                      Icons.perm_media_rounded,
                      color: Color(0xFF0EA5E9),
                    ),
                  ),
                  title: const Text('Photos & Videos'),
                  subtitle: const Text('Images and videos from your device'),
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
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  leading: CircleAvatar(
                    backgroundColor:
                        const Color(0xFFEC4899).withValues(alpha: 0.16),
                    child: const Icon(
                      Icons.audiotrack_rounded,
                      color: Color(0xFFEC4899),
                    ),
                  ),
                  title: const Text('Audio'),
                  subtitle: const Text('Music, recordings, and audio clips'),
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
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  leading: CircleAvatar(
                    backgroundColor:
                        const Color(0xFF16A34A).withValues(alpha: 0.16),
                    child: const Icon(
                      Icons.android_rounded,
                      color: Color(0xFF16A34A),
                    ),
                  ),
                  title: const Text('Installed Apps (APK)'),
                  subtitle: const Text('Share apps installed on this phone'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    unawaited(_showAppPickerSheet(context));
                  },
                ),
              ],
            ),
          ),
        );
      },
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
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        return SafeArea(
          top: false,
          child: Obx(() {
            final records = _controller.history
                .where((r) => r.peerIp == peer.ip)
                .toList();
            return ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.65,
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
                    if (records.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 28),
                        child: Text(
                          'No files shared with ${peer.name} yet. Tap the attach icon to send files or apps.',
                          textAlign: TextAlign.center,
                          style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                        ),
                      )
                    else
                      Flexible(
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: records.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (_, i) {
                            final r = records[i];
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
                                backgroundColor: accent.withValues(alpha: 0.15),
                                child: Icon(
                                  iconForItem(r.kind, r.mimeType, r.itemName),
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
                              subtitle: Text(
                                '${r.direction == 'sent' ? 'Sent' : 'Received'} · '
                                '${formatBytes(r.size)} · ${formatTimestamp(r.timestampMs)}',
                              ),
                              trailing: r.savedPath != null
                                  ? TextButton(
                                      onPressed: () {
                                        Navigator.of(ctx).pop();
                                        unawaited(
                                          _controller.openHistoryRecord(r),
                                        );
                                      },
                                      child: Text(apk ? 'Install' : 'Open'),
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
