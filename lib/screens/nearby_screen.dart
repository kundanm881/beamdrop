import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';
import '../widgets/connect_sheet.dart';
import '../widgets/radar_widget.dart';
import 'chat_screen.dart';

class NearbyScreen extends GetView<AppController> {
  const NearbyScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return RefreshIndicator(
      onRefresh: controller.startDiscovery,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          // Top hero radar card
          Container(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  scheme.primaryContainer.withValues(alpha: 0.45),
                  scheme.surfaceContainerLow,
                ],
              ),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            child: Column(
              children: [
                Obx(() {
                  final info = controller.deviceInfo.value;
                  final running = controller.serverRunning.value;
                  final scanning = controller.lanDiscovering.value ||
                      controller.p2pDiscovering.value;
                  return Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: (running
                                  ? const Color(0xFF16A34A)
                                  : scheme.error)
                              .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.circle,
                              size: 8,
                              color: running
                                  ? const Color(0xFF16A34A)
                                  : scheme.error,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              running
                                  ? 'Visible · ${info?.primaryIp ?? 'LAN'}'
                                  : 'Offline',
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      IconButton.filledTonal(
                        tooltip: 'Connection QR & scan',
                        onPressed: () =>
                            showDeviceReceiveSheet(context, controller),
                        icon: const Icon(Icons.qr_code_2_rounded, size: 20),
                      ),
                      const SizedBox(width: 4),
                      IconButton.filledTonal(
                        tooltip: scanning ? 'Stop scan' : 'Scan for new devices',
                        onPressed: () => scanning
                            ? controller.stopDiscovery()
                            : controller.startDiscovery(),
                        icon: Icon(
                          scanning
                              ? Icons.pause_rounded
                              : Icons.radar_rounded,
                          size: 20,
                        ),
                      ),
                    ],
                  );
                }),
                const SizedBox(height: 6),
                Obx(() {
                  final info = controller.deviceInfo.value;
                  final peers = controller.peers.toList();
                  final scanning = (controller.lanDiscovering.value ||
                          controller.p2pDiscovering.value) &&
                      controller.currentTabIndex.value == 0;
                  return RadarWidget(
                    deviceName: info?.name ?? 'This Device',
                    peers: peers,
                    isScanning: scanning,
                    onPeerTap: (peer) => _handlePeerTap(context, peer),
                    onCenterTap: () => scanning
                        ? controller.stopDiscovery()
                        : controller.startDiscovery(),
                  );
                }),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // Quick action strip
          Row(
            children: [
              Expanded(
                child: Obx(() {
                  final unread = controller.totalUnreadChats;
                  final staged = controller.stagedItems.length;
                  return FilledButton.icon(
                    onPressed: () => controller.setTab(1),
                    icon: const Icon(Icons.forum_rounded),
                    label: Text(
                      staged > 0
                          ? 'Chats ($staged staged)'
                          : (unread > 0 ? 'Chats ($unread)' : 'Open Chats'),
                    ),
                  );
                }),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () => showManualConnectDialog(context, controller),
                icon: const Icon(Icons.add_link_rounded),
                label: const Text('IP'),
              ),
            ],
          ),

          const SizedBox(height: 8),

          Obx(() {
            final p2p = controller.wifiDirect.value;
            final creating = controller.creatingWifiDirectGroup.value;
            if (!p2p.connected) {
              return OutlinedButton.icon(
                onPressed: creating || !p2p.supported
                    ? null
                    : controller.createWifiDirectGroup,
                icon: creating
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.wifi_tethering_rounded),
                label: Text(
                  creating
                      ? 'Creating Wi-Fi Direct Group...'
                      : 'Create Wi-Fi Direct Group (No Router)',
                ),
              );
            }

            final ssid = p2p.networkName;
            final password = p2p.passphrase;
            return Card(
              color: const Color(0xFF8B5CF6).withValues(alpha: 0.12),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(
                  color: const Color(0xFF8B5CF6).withValues(alpha: 0.45),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const CircleAvatar(
                          radius: 18,
                          backgroundColor: Color(0xFF8B5CF6),
                          child: Icon(
                            Icons.wifi_tethering_rounded,
                            color: Colors.white,
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                p2p.isGroupOwner
                                    ? 'Wi-Fi Direct Host Active'
                                    : 'Wi-Fi Direct Connected',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                p2p.groupOwnerAddress != null
                                    ? 'IP: ${p2p.groupOwnerAddress} · ${p2p.clientCount} connected'
                                    : 'Direct peer link established',
                                style: Theme.of(context)
                                    .textTheme
                                    .labelSmall
                                    ?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: controller.disconnectWifiDirect,
                          child: Text(p2p.isGroupOwner ? 'Stop' : 'Leave'),
                        ),
                      ],
                    ),
                    if (ssid != null && ssid.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      _copyInfoRow(context, 'Network', ssid),
                    ],
                    if (p2p.isGroupOwner &&
                        password != null &&
                        password.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      _copyInfoRow(context, 'Password', password),
                    ],
                  ],
                ),
              ),
            );
          }),

          Obx(() {
            if (!controller.hasActiveTransfers) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(top: 12),
              child: _buildActiveBanner(context),
            );
          }),

          Obx(() {
            if (controller.permissions.value.allCoreGranted) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Card(
                color: scheme.tertiaryContainer.withValues(alpha: 0.5),
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                child: ListTile(
                  leading: Icon(
                    Icons.security_rounded,
                    color: scheme.onTertiaryContainer,
                  ),
                  title: const Text(
                    'Nearby & media permissions needed',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Enable permissions for Wi-Fi Direct and file sharing.',
                  ),
                  trailing: FilledButton.tonal(
                    onPressed: controller.requestPermissions,
                    child: const Text('Grant'),
                  ),
                ),
              ),
            );
          }),

          const SizedBox(height: 18),

          Obx(() {
            final peers = controller.peers;
            final scanning = controller.lanDiscovering.value ||
                controller.p2pDiscovering.value;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      'Nearby Devices',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '${peers.length}',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: () => scanning
                          ? controller.stopDiscovery()
                          : controller.startDiscovery(),
                      icon: Icon(
                        scanning ? Icons.pause_rounded : Icons.radar_rounded,
                        size: 16,
                      ),
                      label: Text(scanning ? 'Stop' : 'Scan'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (peers.isEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      vertical: 30,
                      horizontal: 20,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: scheme.outlineVariant.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Column(
                      children: [
                        Icon(
                          Icons.devices_rounded,
                          size: 40,
                          color: scheme.outline,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          scanning
                              ? 'Searching via mDNS & Wi-Fi Direct...'
                              : 'Radar is off',
                          style:
                              Theme.of(context).textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          scanning
                              ? 'Keep BeamDrop open on the other Android phone, or use QR / IP to connect directly.'
                              : 'Tap Scan (or the center radar icon) when you want to find and add a new device, or connect via QR / IP.',
                          textAlign: TextAlign.center,
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                        ),
                        if (!scanning) ...[
                          const SizedBox(height: 14),
                          FilledButton.tonalIcon(
                            onPressed: controller.startDiscovery,
                            icon: const Icon(Icons.radar_rounded, size: 18),
                            label: const Text('Scan for Devices'),
                          ),
                        ],
                      ],
                    ),
                  )
                else
                  for (final peer in peers) _buildPeerCard(context, peer),
              ],
            );
          }),
        ],
      ),
    );
  }

  Widget _buildActiveBanner(BuildContext context) {
    final active =
        controller.activeTransfers.values.firstWhere((t) => !t.isFinished);
    final scheme = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: scheme.primaryContainer.withValues(alpha: 0.6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          final peer = controller.resolveChatPeer(
            active.peerIp,
            active.peerName,
            45454,
          );
          Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => ChatScreen(peer: peer)),
          );
        },
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    active.direction == 'send'
                        ? Icons.upload_rounded
                        : Icons.download_rounded,
                    size: 18,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${active.direction == 'send' ? 'Sending to' : 'Receiving from'} ${active.peerName}',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  Text(
                    formatSpeed(active.speedBps),
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: active.totalBytes > 0 ? active.progress : null,
                borderRadius: BorderRadius.circular(6),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPeerCard(BuildContext context, PeerDevice peer) {
    final scheme = Theme.of(context).colorScheme;
    final badgeColor = switch (peer.transport) {
      'wifi_direct' => const Color(0xFF8B5CF6),
      'manual' => const Color(0xFFF59E0B),
      _ => const Color(0xFF0EA5E9),
    };

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        onLongPress: () => _showPeerContextSheet(context, peer),
        leading: CircleAvatar(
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
            Flexible(
              child: Text(
                peer.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            if (peer.status == 'connected') ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF16A34A).withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  'Connected',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF16A34A),
                  ),
                ),
              ),
            ],
          ],
        ),
        subtitle: Obx(() {
          final typing = controller.isPeerTyping(peer.ip);
          return Text(
            typing
                ? 'typing...'
                : (peer.canSendDirectly
                    ? '${transportLabel(peer.transport)} · ${peer.ip}:${peer.port}'
                    : '${transportLabel(peer.transport)} · ${peer.status}'),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: typing ? scheme.primary : scheme.onSurfaceVariant,
                  fontWeight: typing ? FontWeight.w700 : null,
                ),
          );
        }),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (peer.transport == 'manual')
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Remove',
                onPressed: () => controller.removeManualPeer(peer.id),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            Obx(() {
              final unread = controller.unreadChatCountFor(peer.ip);
              final label = peer.canSendDirectly
                  ? (controller.stagedItems.isNotEmpty ? 'Send' : 'Chat')
                  : 'Connect';
              return Badge(
                isLabelVisible: unread > 0 && peer.canSendDirectly,
                label: Text('$unread'),
                child: FilledButton.tonal(
                  onPressed: () => _handlePeerTap(context, peer),
                  child: Text(label),
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  Future<void> _showPeerContextSheet(
    BuildContext context,
    PeerDevice peer,
  ) async {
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
              title: const Text('Delete chat'),
              subtitle: Text('Clear all messages with ${peer.name}'),
              onTap: () {
                Navigator.of(ctx).pop();
                controller.clearChat(peer.ip);
              },
            ),
            ListTile(
              leading: const Icon(Icons.folder_delete_outlined),
              title: const Text('Delete shared files'),
              subtitle: Text('Remove file history with ${peer.name}'),
              onTap: () {
                Navigator.of(ctx).pop();
                controller.deleteTransfersForPeer(peer.ip);
              },
            ),
            ListTile(
              leading: Icon(Icons.link_off_rounded, color: scheme.error),
              title: Text(
                'Remove connection',
                style: TextStyle(color: scheme.error),
              ),
              subtitle: Text('Disconnect and remove ${peer.name}'),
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

  Future<void> _handlePeerTap(BuildContext context, PeerDevice peer) async {
    if (!peer.canSendDirectly && peer.transport == 'wifi_direct') {
      await controller.connectWifiDirect(peer);
      return;
    }
    if (controller.stagedItems.isNotEmpty) {
      await controller.sendQueueToPeer(peer);
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => ChatScreen(peer: peer)),
      );
    }
  }

  Widget _copyInfoRow(BuildContext context, String label, String value) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Text(
            '$label: ',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Copy $label',
            icon: const Icon(Icons.copy_rounded, size: 16),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: value));
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('$label copied')),
              );
            },
          ),
        ],
      ),
    );
  }
}
