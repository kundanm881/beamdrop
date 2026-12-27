import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';
import '../widgets/connect_sheet.dart';
import 'chat_screen.dart';

class ChatsScreen extends GetView<AppController> {
  const ChatsScreen({super.key});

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
                  'Discover nearby devices on Wi-Fi / Wi-Fi Direct, scan a connection QR code, or add a device IP to chat and share files directly.',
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
                      label: const Text('Add IP'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      }

      return ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        itemCount: threadPeers.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          final peer = threadPeers[index];
          return _buildConversationCard(context, peer);
        },
      );
    });
  }

  Widget _buildConversationCard(BuildContext context, PeerDevice peer) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activity = controller.lastActivityForPeer(peer.ip);
    final lastMessage = activity.lastMessage;
    final unread = controller.unreadChatCountFor(peer.ip);
    final typing = controller.isPeerTyping(peer.ip);
    final badgeColor = switch (peer.transport) {
      'wifi_direct' => const Color(0xFF8B5CF6),
      'manual' => const Color(0xFFF59E0B),
      _ => const Color(0xFF0EA5E9),
    };

    final readColor = isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);

    return Card(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: unread > 0
              ? scheme.primary.withValues(alpha: 0.45)
              : scheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => ChatScreen(peer: peer)),
        ),
        leading: CircleAvatar(
          radius: 23,
          backgroundColor: badgeColor.withValues(alpha: 0.16),
          child: Icon(
            peer.transport == 'wifi_direct'
                ? Icons.phonelink_ring_rounded
                : Icons.smartphone_rounded,
            color: badgeColor,
          ),
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                peer.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: unread > 0 ? FontWeight.w800 : FontWeight.w700,
                ),
              ),
            ),
            if (activity.timestampMs > 0) ...[
              const SizedBox(width: 8),
              Text(
                formatTimestamp(activity.timestampMs),
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color:
                          unread > 0 ? scheme.primary : scheme.onSurfaceVariant,
                      fontWeight: unread > 0 ? FontWeight.w700 : null,
                    ),
              ),
            ],
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(
            children: [
              if (!typing && activity.isTransfer) ...[
                Icon(
                  Icons.insert_drive_file_rounded,
                  size: 14,
                  color: scheme.primary,
                ),
                const SizedBox(width: 4),
              ] else if (!typing && lastMessage != null && lastMessage.isSent) ...[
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
                          : '${transportLabel(peer.transport)} · ${peer.ip}:${peer.port}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: typing
                            ? scheme.primary
                            : (unread > 0
                                ? scheme.onSurface
                                : scheme.onSurfaceVariant),
                        fontWeight:
                            (typing || unread > 0) ? FontWeight.w700 : null,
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
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '$unread',
                    style: TextStyle(
                      color: scheme.onPrimary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
