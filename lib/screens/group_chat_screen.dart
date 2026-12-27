import 'dart:async';

import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';

class GroupChatScreen extends StatefulWidget {
  const GroupChatScreen({super.key, required this.group});

  final GroupChat group;

  @override
  State<GroupChatScreen> createState() => _GroupChatScreenState();
}

class _GroupChatScreenState extends State<GroupChatScreen> {
  late final AppController _controller;
  final TextEditingController _textController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  bool _hasComposerText = false;
  int _lastCount = 0;

  @override
  void initState() {
    super.initState();
    _controller = Get.find<AppController>();
    _textController.addListener(_onTextChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _controller.openGroupChat(widget.group);
      }
    });
  }

  @override
  void dispose() {
    _textController.removeListener(_onTextChanged);
    _controller.closeGroupChat(widget.group.id);
    _textController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    final hasText = _textController.text.trim().isNotEmpty;
    if (hasText != _hasComposerText && mounted) {
      setState(() => _hasComposerText = hasText);
    }
  }

  GroupChat get _currentGroup =>
      _controller.groupsById[widget.group.id] ?? widget.group;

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
    _textController.clear();
    await _controller.sendGroupMessage(_currentGroup, text);
  }

  String _formatClock(int epochMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  String _formatDayLabel(int epochMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(dt.year, dt.month, dt.day);
    final diff = today.difference(target).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${dt.day} ${months[dt.month - 1]}${dt.year != now.year ? ' ${dt.year}' : ''}';
  }

  bool _isSameDay(int aMs, int bMs) {
    final a = DateTime.fromMillisecondsSinceEpoch(aMs);
    final b = DateTime.fromMillisecondsSinceEpoch(bMs);
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: isDark
          ? const Color(0xFF0C1219)
          : scheme.surfaceContainerLowest,
      appBar: AppBar(
        titleSpacing: 0,
        scrolledUnderElevation: 1,
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(
            height: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
        title: Obx(() {
          final group = _currentGroup;
          final names = group.members.map((m) => m.name).join(', ');
          return Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      scheme.secondary,
                      scheme.secondary.withValues(alpha: 0.72),
                    ],
                  ),
                ),
                child: Icon(
                  Icons.groups_rounded,
                  size: 20,
                  color: scheme.onSecondary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      group.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      names.isEmpty
                          ? 'No members'
                          : '${group.members.length} member(s) · $names',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                    ),
                  ],
                ),
              ),
            ],
          );
        }),
        actions: [
          IconButton(
            tooltip: 'Group members',
            onPressed: () => _showMembersSheet(context),
            icon: const Icon(Icons.people_outline_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Obx(() {
              final messages =
                  _controller.messagesForPeer(widget.group.threadKey);
              if (messages.length != _lastCount) {
                _lastCount = messages.length;
                _scrollToBottom();
              }

              if (messages.isEmpty) {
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
                            color: scheme.secondaryContainer.withValues(
                              alpha: 0.7,
                            ),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.groups_rounded,
                            size: 32,
                            color: scheme.secondary,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          '${_currentGroup.name} created',
                          textAlign: TextAlign.center,
                          style:
                              Theme.of(context).textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Send a message or attach files to share with everyone in this group.',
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

              return ListView.builder(
                controller: _scrollController,
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                itemCount: messages.length,
                itemBuilder: (context, index) {
                  final msg = messages[index];
                  final showDayHeader = index == 0 ||
                      !_isSameDay(
                        messages[index - 1].timestampMs,
                        msg.timestampMs,
                      );
                  final bubble = _buildBubble(context, msg);
                  if (!showDayHeader) return bubble;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          margin: const EdgeInsets.only(top: 6, bottom: 12),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerHigh
                                .withValues(alpha: 0.9),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            _formatDayLabel(msg.timestampMs),
                            style:
                                Theme.of(context).textTheme.labelSmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 11,
                                    ),
                          ),
                        ),
                      ),
                      bubble,
                    ],
                  );
                },
              );
            }),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: isDark
                            ? const Color(0xFF1A2330)
                            : scheme.surface,
                        borderRadius: BorderRadius.circular(28),
                        border: Border.all(
                          color: scheme.outlineVariant.withValues(alpha: 0.38),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: isDark ? 0.22 : 0.05,
                            ),
                            blurRadius: 10,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          IconButton(
                            tooltip: 'Attach files for group',
                            onPressed: () => _showAttachSheet(context),
                            icon: Icon(
                              Icons.attach_file_rounded,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          Expanded(
                            child: TextField(
                              controller: _textController,
                              minLines: 1,
                              maxLines: 5,
                              textCapitalization: TextCapitalization.sentences,
                              textInputAction: TextInputAction.send,
                              onSubmitted: (_) => unawaited(_send()),
                              decoration: InputDecoration(
                                hintText: 'Message ${_currentGroup.name}...',
                                hintStyle: TextStyle(
                                  color: scheme.onSurfaceVariant
                                      .withValues(alpha: 0.75),
                                ),
                                border: InputBorder.none,
                                isDense: true,
                                contentPadding: const EdgeInsets.fromLTRB(
                                  2,
                                  13,
                                  14,
                                  13,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOut,
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _hasComposerText
                          ? scheme.primary
                          : scheme.primary.withValues(alpha: 0.72),
                      boxShadow: [
                        BoxShadow(
                          color: scheme.primary.withValues(
                            alpha: _hasComposerText ? 0.35 : 0.16,
                          ),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: IconButton(
                      tooltip: 'Send message',
                      onPressed: () => unawaited(_send()),
                      icon: Icon(
                        Icons.send_rounded,
                        color: scheme.onPrimary,
                        size: 21,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBubble(BuildContext context, ChatMessage msg) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isSent = msg.isSent;
    final isFailed = msg.status == 'failed';

    final textColor = isSent
        ? (isFailed ? scheme.onErrorContainer : scheme.onPrimary)
        : scheme.onSurface;
    final metaColor = isSent
        ? (isFailed
            ? scheme.onErrorContainer.withValues(alpha: 0.85)
            : scheme.onPrimary.withValues(alpha: 0.8))
        : scheme.onSurfaceVariant;

    return Align(
      alignment: isSent ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.78,
        ),
        child: GestureDetector(
          onLongPress: () => _showMessageActions(context, msg),
          child: Container(
            margin: const EdgeInsets.only(bottom: 7),
            padding: const EdgeInsets.fromLTRB(14, 9, 13, 7),
            decoration: BoxDecoration(
              color: isSent
                  ? null
                  : (isDark ? const Color(0xFF1A2330) : scheme.surface),
              gradient: isSent
                  ? (isFailed
                      ? LinearGradient(
                          colors: [scheme.errorContainer, scheme.errorContainer],
                        )
                      : LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            scheme.primary,
                            scheme.primary.withValues(alpha: 0.86),
                          ],
                        ))
                  : null,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(20),
                topRight: const Radius.circular(20),
                bottomLeft: Radius.circular(isSent ? 20 : 5),
                bottomRight: Radius.circular(isSent ? 5 : 20),
              ),
              border: isSent
                  ? null
                  : Border.all(
                      color: scheme.outlineVariant.withValues(
                        alpha: isDark ? 0.18 : 0.32,
                      ),
                    ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.04),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment:
                  isSent ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                if (!isSent) ...[
                  Text(
                    msg.peerName,
                    style: TextStyle(
                      color: scheme.primary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                ],
                SelectableText(
                  msg.text,
                  style: TextStyle(color: textColor, fontSize: 15),
                ),
                const SizedBox(height: 3),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      isFailed ? 'Failed' : _formatClock(msg.timestampMs),
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w500,
                        color: metaColor,
                      ),
                    ),
                    if (isSent) ...[
                      const SizedBox(width: 4),
                      Icon(
                        switch (msg.status) {
                          'sending' => Icons.schedule_rounded,
                          'received' || 'read' => Icons.done_all_rounded,
                          'failed' => Icons.error_outline_rounded,
                          _ => Icons.done_rounded,
                        },
                        size: 13,
                        color: metaColor,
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
                _controller.deleteMessage(widget.group.threadKey, msg.id);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _showMembersSheet(BuildContext context) async {
    final group = _currentGroup;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Members (${group.members.length})',
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 10),
              for (final m in group.members)
                ListTile(
                  leading: const CircleAvatar(
                    child: Icon(Icons.smartphone_rounded, size: 18),
                  ),
                  title: Text(m.name),
                  subtitle: Text(
                    m.ip.startsWith('webrtc:') ? 'Internet' : 'Local',
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showAttachSheet(BuildContext context) async {
    final group = _currentGroup;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Share with ${group.name}',
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 18,
                runSpacing: 12,
                alignment: WrapAlignment.center,
                children: [
                  _groupAttachBtn(
                    ctx,
                    icon: Icons.insert_drive_file_rounded,
                    label: 'Document',
                    color: const Color(0xFF4F46E5),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      unawaited(_controller.pickAndSendFilesToGroup(group));
                    },
                  ),
                  _groupAttachBtn(
                    ctx,
                    icon: Icons.photo_library_rounded,
                    label: 'Gallery',
                    color: const Color(0xFF0EA5E9),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      unawaited(
                        _controller.pickAndSendFilesToGroup(
                          group,
                          extraMimeTypes: const ['image/*', 'video/*'],
                        ),
                      );
                    },
                  ),
                  _groupAttachBtn(
                    ctx,
                    icon: Icons.headphones_rounded,
                    label: 'Audio',
                    color: const Color(0xFFEC4899),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      unawaited(
                        _controller.pickAndSendFilesToGroup(
                          group,
                          mimeType: 'audio/*',
                        ),
                      );
                    },
                  ),
                  _groupAttachBtn(
                    ctx,
                    icon: Icons.android_rounded,
                    label: 'Apps',
                    color: const Color(0xFF16A34A),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      unawaited(_showGroupAppPicker(context, group));
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _groupAttachBtn(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: Icon(icon, color: Colors.white, size: 24),
          ),
          const SizedBox(height: 6),
          Text(label, style: Theme.of(context).textTheme.labelMedium),
        ],
      ),
    );
  }

  Future<void> _showGroupAppPicker(
    BuildContext context,
    GroupChat group,
  ) async {
    if (!_controller.appsLoadedOnce && !_controller.loadingApps.value) {
      unawaited(_controller.loadInstalledApps());
    }
    final selected = <String, InstalledApp>{};
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.65,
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
                          'Send Apps to ${group.name}',
                          style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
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
                                  _controller.sendFilesToGroup(group, items),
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
                Expanded(
                  child: Obx(() {
                    if (_controller.loadingApps.value) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    final apps = _controller.installedApps;
                    return ListView.builder(
                      itemCount: apps.length,
                      itemBuilder: (_, i) {
                        final app = apps[i];
                        final checked = selected.containsKey(app.packageName);
                        return CheckboxListTile(
                          value: checked,
                          onChanged: (_) => setSheetState(() {
                            if (checked) {
                              selected.remove(app.packageName);
                            } else {
                              selected[app.packageName] = app;
                            }
                          }),
                          title: Text(app.name, maxLines: 1),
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
        ),
      ),
    );
  }
}
