import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';
import '../widgets/connect_sheet.dart';
import '../widgets/custom_list_sheets.dart';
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
      final allGroups = controller.sortedGroups;
      final allPeers = controller.chatThreadPeers;
      final filter = controller.selectedChatFilter.value;
      final lists = controller.customChatLists;

      final activeList = filter.startsWith('list:')
          ? lists.firstWhereOrNull((l) => l.id == filter.substring(5))
          : null;

      final groups = allGroups.where((g) {
        if (filter == 'all') return true;
        if (filter == 'groups') return true;
        if (filter == 'unread') {
          return controller.unreadChatCountFor(g.threadKey) > 0;
        }
        if (filter == 'local' || filter == 'internet') return false;
        if (activeList != null) {
          return controller.isChatInList(activeList.id, g.threadKey);
        }
        return true;
      }).toList();

      final threadPeers = allPeers.where((p) {
        if (filter == 'all') return true;
        if (filter == 'groups') return false;
        if (filter == 'unread') {
          return controller.unreadChatCountFor(p.ip) > 0;
        }
        if (filter == 'local') return p.transport != 'internet';
        if (filter == 'internet') return p.transport == 'internet';
        if (activeList != null) {
          return controller.isChatInList(activeList.id, p.ip);
        }
        return true;
      }).toList();

      if (allGroups.isEmpty && allPeers.isEmpty) {
        return Column(
          children: [
            if (bannerMsg.isNotEmpty) _buildNetworkBanner(context, net),
            _buildFilterChipBar(context, allGroups, allPeers, lists, filter),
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
          _buildFilterChipBar(context, allGroups, allPeers, lists, filter),
          Expanded(
            child: (groups.isEmpty && threadPeers.isEmpty)
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.filter_list_off_rounded,
                            size: 40,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            activeList != null
                                ? 'No chats in "${activeList.name}" yet'
                                : 'No matching chats',
                            style: Theme.of(context)
                                .textTheme
                                .titleSmall
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            alignment: WrapAlignment.center,
                            children: [
                              if (activeList != null)
                                FilledButton.tonalIcon(
                                  onPressed: () =>
                                      showCreateOrEditCustomListSheet(
                                    context,
                                    controller,
                                    existing: activeList,
                                  ),
                                  icon: const Icon(Icons.edit_outlined),
                                  label: const Text('Add chats'),
                                ),
                              OutlinedButton(
                                onPressed: () =>
                                    controller.setSelectedChatFilter('all'),
                                child: const Text('Show all'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
                    children: [
                      if (groups.isNotEmpty) ...[
                        _buildSectionLabel(context, 'Groups', groups.length),
                        const SizedBox(height: 6),
                        for (final group in groups) ...[
                          _buildGroupCard(context, group),
                          const SizedBox(height: 6),
                        ],
                        if (threadPeers.isNotEmpty) const SizedBox(height: 10),
                      ],
                      if (threadPeers.isNotEmpty) ...[
                        _buildSectionLabel(
                          context,
                          'Direct Chats',
                          threadPeers.length,
                        ),
                        const SizedBox(height: 6),
                        for (final peer in threadPeers) ...[
                          _buildConversationCard(context, peer),
                          const SizedBox(height: 6),
                        ],
                      ],
                    ],
                  ),
          ),
        ],
      );
    });
  }

  Widget _buildFilterChipBar(
    BuildContext context,
    List<GroupChat> allGroups,
    List<PeerDevice> allPeers,
    List<CustomChatList> lists,
    String activeFilter,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final unreadTotal = allPeers.fold<int>(
          0,
          (sum, p) => sum + controller.unreadChatCountFor(p.ip),
        ) +
        allGroups.fold<int>(
          0,
          (sum, g) => sum + controller.unreadChatCountFor(g.threadKey),
        );

    Widget chip({
      required String keyId,
      required String label,
      Color? dotColor,
      int? count,
      VoidCallback? onLongPress,
    }) {
      final selected = activeFilter == keyId;
      return GestureDetector(
        onLongPress: onLongPress,
        child: FilterChip(
          selected: selected,
          showCheckmark: false,
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          side: BorderSide(
            color: selected
                ? (dotColor ?? scheme.primary)
                : scheme.outlineVariant.withValues(alpha: 0.45),
          ),
          selectedColor: (dotColor ?? scheme.primary).withValues(alpha: 0.16),
          avatar: dotColor == null
              ? null
              : Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: dotColor,
                    shape: BoxShape.circle,
                  ),
                ),
          label: Text(
            count != null && count > 0 ? '$label $count' : label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
              color: selected
                  ? (dotColor ?? scheme.primary)
                  : scheme.onSurfaceVariant,
            ),
          ),
          onSelected: (_) => controller.setSelectedChatFilter(keyId),
        ),
      );
    }

    return SizedBox(
      height: 46,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
        children: [
          chip(keyId: 'all', label: 'All'),
          const SizedBox(width: 7),
          chip(keyId: 'unread', label: 'Unread', count: unreadTotal),
          const SizedBox(width: 7),
          chip(keyId: 'groups', label: 'Groups'),
          const SizedBox(width: 7),
          chip(keyId: 'local', label: 'Local'),
          const SizedBox(width: 7),
          chip(keyId: 'internet', label: 'Internet'),
          for (final list in lists) ...[
            const SizedBox(width: 7),
            chip(
              keyId: 'list:${list.id}',
              label: list.name,
              dotColor: Color(list.colorValue),
              onLongPress: () => showCreateOrEditCustomListSheet(
                context,
                controller,
                existing: list,
              ),
            ),
          ],
          const SizedBox(width: 7),
          ActionChip(
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            avatar: Icon(Icons.add_rounded, size: 16, color: scheme.primary),
            label: Text(
              'New list',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: scheme.primary,
              ),
            ),
            onPressed: () =>
                showCreateOrEditCustomListSheet(context, controller),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionLabel(BuildContext context, String label, int count) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 6, 0),
      child: Row(
        children: [
          Text(
            label.toUpperCase(),
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.9,
                ),
          ),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '$count',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurfaceVariant,
                  ),
            ),
          ),
        ],
      ),
    );
  }

  String _initialsFor(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) {
      return parts.first.substring(0, parts.first.length.clamp(1, 2)).toUpperCase();
    }
    return '${parts.first[0]}${parts[1][0]}'.toUpperCase();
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

    return Material(
      color: unread > 0
          ? scheme.secondaryContainer.withValues(alpha: 0.28)
          : scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => GroupChatScreen(group: group)),
        ),
        onLongPress: () => _showGroupOptions(context, group),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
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
                  color: scheme.onSecondary,
                  size: 24,
                ),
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
                            group.name,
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
                        if (last != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            formatTimestamp(last.timestampMs),
                            style: Theme.of(context)
                                .textTheme
                                .labelSmall
                                ?.copyWith(
                                  color: unread > 0
                                      ? scheme.secondary
                                      : scheme.onSurfaceVariant,
                                  fontWeight:
                                      unread > 0 ? FontWeight.w700 : null,
                                ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            last != null
                                ? (last.isSent
                                    ? 'You: ${last.text}'
                                    : '${last.peerName}: ${last.text}')
                                : '${group.members.length} member(s)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: unread > 0
                                          ? scheme.onSurface
                                          : scheme.onSurfaceVariant,
                                      fontWeight:
                                          unread > 0 ? FontWeight.w600 : null,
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
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '$unread',
                              style: TextStyle(
                                color: scheme.onSecondary,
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
      _ => const Color(0xFF0E7490),
    };
    final statusDotColor = switch (peer.status) {
      'connected' => const Color(0xFF22C55E),
      'connecting' || 'reconnecting' || 'waiting_network' =>
        const Color(0xFFF59E0B),
      _ => const Color(0xFF94A3B8),
    };
    final readColor = isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);
    final isInternet = peer.transport == 'internet';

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
                        letterSpacing: 0.4,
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
                        color: statusDotColor,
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
                                isInternet
                                    ? Icons.public_rounded
                                    : Icons.wifi_rounded,
                                size: 10,
                                color: badgeColor,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                isInternet ? 'Internet' : 'Local',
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
              leading: const Icon(Icons.playlist_add_rounded),
              title: const Text('Add to list'),
              onTap: () {
                Navigator.of(ctx).pop();
                showManageChatListsSheet(
                  context,
                  controller,
                  chatKey: group.threadKey,
                  chatName: group.name,
                );
              },
            ),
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
              leading: const Icon(Icons.playlist_add_rounded),
              title: const Text('Add to list'),
              subtitle: Text('Organize ${peer.name} into a custom list'),
              onTap: () {
                Navigator.of(ctx).pop();
                showManageChatListsSheet(
                  context,
                  controller,
                  chatKey: peer.ip,
                  chatName: peer.name,
                );
              },
            ),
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
