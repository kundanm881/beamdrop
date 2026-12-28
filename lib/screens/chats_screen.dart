import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';
import '../widgets/connect_sheet.dart';
import 'chat_screen.dart';

class ChatsScreen extends GetView<AppController> {
  const ChatsScreen({super.key});

  String _initialsFor(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) {
      return parts.first
          .substring(0, parts.first.length.clamp(1, 2))
          .toUpperCase();
    }
    return '${parts.first[0]}${parts[1][0]}'.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Obx(() {
      final threadPeers = controller.chatThreadPeers;
      if (threadPeers.isEmpty) {
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer.withValues(alpha: 0.65),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.forum_outlined,
                    size: 34,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'No chats yet',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Connect via QR code, add a local IP, or scan on Nearby to chat, call, and share files directly.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: () =>
                          showDeviceReceiveSheet(context, controller),
                      icon: const Icon(Icons.qr_code_2_rounded),
                      label: const Text('QR Connect'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () =>
                          showManualConnectDialog(context, controller),
                      icon: const Icon(Icons.add_link_rounded),
                      label: const Text('Enter ID'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      }

      return ListView.separated(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
        itemCount: threadPeers.length,
        separatorBuilder: (_, _) => const SizedBox(height: 6),
        itemBuilder: (context, index) =>
            _buildConversationCard(context, threadPeers[index]),
      );
    });
  }

  Widget _buildConversationCard(BuildContext context, PeerDevice peer) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activity = controller.lastActivityForPeer(peer);
    final lastMessage = activity.lastMessage;
    final unread = controller.unreadChatCountFor(peer.id);
    final typing = controller.isPeerTyping(peer.id);
    final badgeColor = peer.isInternet
        ? const Color(0xFF6366F1)
        : (peer.transport == 'wifi_direct'
            ? const Color(0xFF8B5CF6)
            : (peer.transport == 'manual'
                ? const Color(0xFFF59E0B)
                : const Color(0xFF0E7490)));
    final readColor = isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);

    return Material(
      color: unread > 0
          ? scheme.primaryContainer.withValues(alpha: isDark ? 0.24 : 0.32)
          : scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => ChatScreen(peer: peer)),
        ),
        onLongPress: () => _showPeerOptions(context, peer),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          badgeColor,
                          badgeColor.withValues(alpha: 0.72),
                        ],
                      ),
                    ),
                    child: Text(
                      _initialsFor(peer.name),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: peer.status == 'connected'
                            ? const Color(0xFF22C55E)
                            : const Color(0xFF94A3B8),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: scheme.surfaceContainerLow,
                          width: 2.2,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            peer.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: unread > 0
                                  ? FontWeight.w800
                                  : FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: badgeColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                peer.isInternet
                                    ? Icons.public_rounded
                                    : Icons.wifi_rounded,
                                size: 10,
                                color: badgeColor,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                peer.isInternet ? 'Internet' : 'Local',
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                  color: badgeColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (activity.timestampMs > 0) ...[
                          const SizedBox(width: 6),
                          Text(
                            formatTimestamp(activity.timestampMs),
                            style: Theme.of(context)
                                .textTheme
                                .labelSmall
                                ?.copyWith(
                                  fontSize: 11,
                                  color: unread > 0
                                      ? scheme.primary
                                      : scheme.onSurfaceVariant,
                                  fontWeight:
                                      unread > 0 ? FontWeight.w700 : null,
                                ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        if (!typing && activity.isTransfer) ...[
                          Icon(
                            Icons.insert_drive_file_rounded,
                            size: 14,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 4),
                        ] else if (!typing &&
                            lastMessage != null &&
                            lastMessage.isCallEvent) ...[
                          Icon(
                            lastMessage.callMeta!.isVideo
                                ? Icons.videocam_rounded
                                : Icons.call_rounded,
                            size: 14,
                            color: lastMessage.callMeta!.isMissedOrFailed
                                ? scheme.error
                                : const Color(0xFF16A34A),
                          ),
                          const SizedBox(width: 4),
                        ] else if (!typing &&
                            lastMessage != null &&
                            lastMessage.isSent) ...[
                          Icon(
                            switch (lastMessage.status) {
                              'sending' => Icons.schedule_rounded,
                              'received' || 'read' => Icons.done_all_rounded,
                              'failed' => Icons.error_outline_rounded,
                              _ => Icons.done_rounded,
                            },
                            size: 14,
                            color: lastMessage.status == 'read'
                                ? readColor
                                : (lastMessage.status == 'failed'
                                    ? scheme.error
                                    : scheme.onSurfaceVariant),
                          ),
                          const SizedBox(width: 4),
                        ],
                        Expanded(
                          child: Text(
                            typing
                                ? 'typing...'
                                : (activity.timestampMs > 0
                                    ? activity.preview
                                    : controller.peerDisplayStatus(peer)),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: typing
                                          ? scheme.primary
                                          : (unread > 0
                                              ? scheme.onSurface
                                              : scheme.onSurfaceVariant),
                                      fontWeight: (typing || unread > 0)
                                          ? FontWeight.w600
                                          : null,
                                    ),
                          ),
                        ),
                        if (unread > 0) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.primary,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '$unread',
                              style: TextStyle(
                                color: scheme.onPrimary,
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showPeerOptions(BuildContext context, PeerDevice peer) async {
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
              leading: const Icon(Icons.delete_outline_rounded),
              title: const Text('Delete chat & files'),
              subtitle:
                  Text('Clear messages and shared files with ${peer.name}'),
              onTap: () {
                Navigator.of(ctx).pop();
                controller.clearChat(peer.id);
                controller.deleteTransfersForPeer(peer.ip);
              },
            ),
            ListTile(
              leading: Icon(Icons.link_off_rounded, color: scheme.error),
              title: Text(
                'Remove connection',
                style: TextStyle(color: scheme.error),
              ),
              subtitle: Text('Remove ${peer.name} from chats'),
              onTap: () {
                Navigator.of(ctx).pop();
                controller.removeConnection(peer);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
