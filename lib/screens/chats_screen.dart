import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';
import '../widgets/connect_sheet.dart';
import 'chat_screen.dart';
import 'group_chat_screen.dart';

Future<void> showCreateGroupSheet(
  BuildContext context,
  AppController controller,
) async {
  final peers = controller.chatThreadPeers;
  final nameController = TextEditingController();
  final selectedIps = <String>{};
  String? errorText;

  final created = await showModalBottomSheet<GroupChat>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) {
        final scheme = Theme.of(ctx).colorScheme;
        final bottomInset = MediaQuery.of(ctx).viewInsets.bottom;
        return SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, 4, 20, bottomInset + 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'New Group Chat',
                  textAlign: TextAlign.center,
                  style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: nameController,
                  maxLength: 36,
                  textCapitalization: TextCapitalization.words,
                  decoration: InputDecoration(
                    labelText: 'Group name',
                    hintText: 'e.g. Friends or Team',
                    errorText: errorText,
                    prefixIcon: const Icon(Icons.groups_rounded),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Select connected devices (${selectedIps.length})',
                  style: Theme.of(ctx).textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 6),
                if (peers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      'No connected devices yet. Open the Nearby tab to scan or connect via QR / IP first.',
                      textAlign: TextAlign.center,
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 240),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: peers.length,
                      itemBuilder: (_, i) {
                        final peer = peers[i];
                        final checked = selectedIps.contains(peer.ip);
                        return CheckboxListTile(
                          value: checked,
                          onChanged: (_) => setSheetState(() {
                            if (checked) {
                              selectedIps.remove(peer.ip);
                            } else {
                              selectedIps.add(peer.ip);
                            }
                            errorText = null;
                          }),
                          title: Text(peer.name, maxLines: 1),
                          subtitle: Text(connectionTypeLabel(peer.transport)),
                        );
                      },
                    ),
                  ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: peers.isEmpty
                      ? null
                      : () {
                          final trimmed = nameController.text.trim();
                          if (trimmed.isEmpty) {
                            setSheetState(
                              () => errorText = 'Enter a group name',
                            );
                            return;
                          }
                          if (selectedIps.isEmpty) {
                            setSheetState(
                              () => errorText = 'Pick at least one device',
                            );
                            return;
                          }
                          final members = peers
                              .where((p) => selectedIps.contains(p.ip))
                              .toList();
                          final group = controller.createGroupChat(
                            name: trimmed,
                            selectedPeers: members,
                          );
                          Navigator.of(ctx).pop(group);
                        },
                  icon: const Icon(Icons.check_rounded),
                  label: const Text('Create Group'),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );

  if (created != null && context.mounted) {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => GroupChatScreen(group: created)),
    );
  }
}

class ChatsScreen extends GetView<AppController> {
  const ChatsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Obx(() {
      final net = controller.networkState.value;
      final bannerMsg = net.bannerMessage;
      final groups = controller.sortedGroups;
      final threadPeers = controller.chatThreadPeers;
      if (groups.isEmpty && threadPeers.isEmpty) {
        return Column(
          children: [
            if (bannerMsg.isNotEmpty) _buildNetworkBanner(context, net),
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 32,
                  ),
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
                        'Connect via QR code, add a device IP, or open Nearby to scan and start chatting or sharing files.',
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
              ),
            ),
          ],
        );
      }

      return Column(
        children: [
          if (bannerMsg.isNotEmpty) _buildNetworkBanner(context, net),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                for (final group in groups) ...[
                  _buildGroupCard(context, group),
                  const SizedBox(height: 8),
                ],
                for (final peer in threadPeers) ...[
                  _buildConversationCard(context, peer),
                  const SizedBox(height: 8),
                ],
              ],
            ),
          ),
        ],
      );
    });
  }

  Widget _buildNetworkBanner(BuildContext context, NetworkState net) {
    final scheme = Theme.of(context).colorScheme;
    final bg = net.isOffline
        ? scheme.errorContainer
        : const Color(0xFFFEF3C7);
    final fg = net.isOffline
        ? scheme.onErrorContainer
        : const Color(0xFF92400E);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            net.isOffline ? Icons.wifi_off_rounded : Icons.cloud_off_rounded,
            size: 18,
            color: fg,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              net.bannerMessage,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: fg,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupCard(BuildContext context, GroupChat group) {
    final scheme = Theme.of(context).colorScheme;
    final msgs = controller.messagesForPeer(group.threadKey);
    final last = msgs.isNotEmpty ? msgs.last : null;
    final unread = controller.unreadChatCountFor(group.threadKey);

    return Card(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: unread > 0
              ? scheme.secondary.withValues(alpha: 0.5)
              : scheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => GroupChatScreen(group: group)),
        ),
        onLongPress: () => _showGroupOptions(context, group),
        leading: CircleAvatar(
          radius: 23,
          backgroundColor: scheme.secondaryContainer,
          child: Icon(Icons.groups_rounded, color: scheme.secondary),
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                group.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: unread > 0 ? FontWeight.w800 : FontWeight.w700,
                ),
              ),
            ),
            if (last != null) ...[
              const SizedBox(width: 8),
              Text(
                formatTimestamp(last.timestampMs),
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: unread > 0
                          ? scheme.secondary
                          : scheme.onSurfaceVariant,
                    ),
              ),
            ],
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  last != null
                      ? (last.isSent ? 'You: ${last.text}' : '${last.peerName}: ${last.text}')
                      : '${group.members.length} member(s)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: unread > 0
                            ? scheme.onSurface
                            : scheme.onSurfaceVariant,
                        fontWeight: unread > 0 ? FontWeight.w700 : null,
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
                    color: scheme.secondary,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '$unread',
                    style: TextStyle(
                      color: scheme.onSecondary,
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
      'internet' => const Color(0xFF4F46E5),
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
        onLongPress: () => _showPeerOptions(context, peer),
        leading: CircleAvatar(
          radius: 23,
          backgroundColor: badgeColor.withValues(alpha: 0.16),
          child: Icon(
            peer.transport == 'wifi_direct'
                ? Icons.phonelink_ring_rounded
                : (peer.transport == 'internet'
                    ? Icons.public_rounded
                    : Icons.smartphone_rounded),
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

  Future<void> _showGroupOptions(BuildContext context, GroupChat group) async {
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
              leading: const Icon(Icons.chat_bubble_outline_rounded),
              title: const Text('Clear group chat'),
              onTap: () {
                Navigator.of(ctx).pop();
                controller.clearChat(group.threadKey);
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_forever_rounded, color: scheme.error),
              title: Text(
                'Delete group',
                style: TextStyle(color: scheme.error),
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                controller.deleteGroup(group.id);
              },
            ),
            const SizedBox(height: 8),
          ],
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
              subtitle: Text('Clear messages and shared files with ${peer.name}'),
              onTap: () {
                Navigator.of(ctx).pop();
                controller.clearChat(peer.ip);
                controller.deleteTransfersForPeer(peer.ip);
              },
            ),
            ListTile(
              leading: Icon(Icons.link_off_rounded, color: scheme.error),
              title: Text(
                'Remove connection',
                style: TextStyle(color: scheme.error),
              ),
              subtitle: Text('Disconnect and hide ${peer.name}'),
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
