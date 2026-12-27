import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';

class TransfersScreen extends StatefulWidget {
  const TransfersScreen({super.key});

  @override
  State<TransfersScreen> createState() => _TransfersScreenState();
}

class _TransfersScreenState extends State<TransfersScreen> {
  final AppController controller = Get.find<AppController>();
  final RxString _filter = 'all'.obs; // 'all', 'sent', 'received'

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Obx(() {
          final activeList = controller.activeTransfers.values.toList()
            ..sort((a, b) {
              if (a.isFinished == b.isFinished) return 0;
              return a.isFinished ? 1 : -1;
            });
          if (activeList.isEmpty) return const SizedBox.shrink();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Active & Recent Sessions',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 8),
              for (final transfer in activeList)
                _buildActiveCard(context, transfer),
              const SizedBox(height: 16),
            ],
          );
        }),
        Row(
          children: [
            Text(
              'History',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const Spacer(),
            Obx(
              () => controller.history.isNotEmpty
                  ? TextButton.icon(
                      onPressed: () => _confirmClearHistory(context),
                      icon: const Icon(Icons.delete_sweep_rounded, size: 18),
                      label: const Text('Clear'),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Obx(
          () => SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'all', label: Text('All')),
              ButtonSegment(value: 'received', label: Text('Received')),
              ButtonSegment(value: 'sent', label: Text('Sent')),
            ],
            selected: {_filter.value},
            onSelectionChanged: (selection) {
              _filter.value = selection.first;
            },
          ),
        ),
        const SizedBox(height: 12),
        Obx(() {
          final filter = _filter.value;
          final filteredHistory = controller.history.where((record) {
            if (filter == 'all') return true;
            return record.direction == filter;
          }).toList();

          if (filteredHistory.isEmpty) {
            return Container(
              padding: const EdgeInsets.symmetric(vertical: 38, horizontal: 24),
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
                    Icons.swap_horiz_rounded,
                    size: 42,
                    color: scheme.outline,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'No transfers yet',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Sent and received files and APKs appear here with SHA-256 verification status.',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
            );
          }

          return Column(
            children: [
              for (final record in filteredHistory)
                _buildHistoryCard(context, record),
            ],
          );
        }),
      ],
    );
  }

  Widget _buildActiveCard(BuildContext context, TransferProgress transfer) {
    final scheme = Theme.of(context).colorScheme;
    final statusColor = switch (transfer.status) {
      'completed' => const Color(0xFF16A34A),
      'failed' || 'declined' => scheme.error,
      'cancelled' => scheme.outline,
      _ => scheme.primary,
    };

    final statusLabel = switch (transfer.status) {
      'preparing' => 'Preparing files...',
      'connecting' => 'Connecting...',
      'waiting_approval' => 'Waiting for approval...',
      'transferring' => transfer.direction == 'send' ? 'Sending' : 'Receiving',
      'completed' => 'Completed',
      'failed' => 'Failed',
      'declined' => 'Declined',
      'cancelled' => 'Cancelled',
      _ => transfer.status,
    };

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: statusColor.withValues(alpha: 0.35)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: statusColor.withValues(alpha: 0.14),
                  child: Icon(
                    transfer.direction == 'send'
                        ? Icons.upload_rounded
                        : Icons.download_rounded,
                    color: statusColor,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        transfer.peerName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        '$statusLabel · ${transfer.itemName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                      ),
                    ],
                  ),
                ),
                if (!transfer.isFinished)
                  IconButton(
                    tooltip: 'Cancel',
                    onPressed: () => controller.cancelTransfer(transfer.batchId),
                    icon: const Icon(Icons.close_rounded),
                  )
                else
                  IconButton(
                    tooltip: 'Dismiss',
                    onPressed: () =>
                        controller.dismissFinishedTransfer(transfer.batchId),
                    icon: const Icon(Icons.check_rounded),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: (transfer.status == 'transferring' ||
                      transfer.status == 'completed')
                  ? transfer.progress
                  : null,
              color: statusColor,
              borderRadius: BorderRadius.circular(6),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  transfer.totalBytes > 0
                      ? '${formatBytes(transfer.bytesTransferred)} / ${formatBytes(transfer.totalBytes)}'
                      : '${transfer.itemIndex}/${transfer.itemCount} item(s)',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
                const Spacer(),
                if (transfer.speedBps > 0)
                  Text(
                    '${formatSpeed(transfer.speedBps)}'
                    '${transfer.etaSeconds > 0 && !transfer.isFinished ? ' · ${formatEta(transfer.etaSeconds)}' : ''}',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: statusColor,
                        ),
                  ),
              ],
            ),
            if (transfer.error != null && transfer.error!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                transfer.error!,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: scheme.error,
                    ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHistoryCard(BuildContext context, TransferRecord record) {
    final scheme = Theme.of(context).colorScheme;
    final color =
        accentForItem(record.kind, record.mimeType, record.itemName, scheme);
    final isApk =
        isInstallableApk(record.kind, record.mimeType, record.itemName);
    final canOpen = record.direction == 'received' &&
        record.status == 'completed' &&
        (record.savedPath?.isNotEmpty ?? false);

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.35)),
      ),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.14),
          child: Icon(
            iconForItem(record.kind, record.mimeType, record.itemName),
            color: color,
          ),
        ),
        title: Text(
          record.itemName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Wrap(
          spacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '${record.direction == 'sent' ? 'To' : 'From'} ${record.peerName} · ${formatBytes(record.size)}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
            ),
            Text(
              formatTimestamp(record.timestampMs),
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: scheme.outline,
                  ),
            ),
            if (record.verified)
              const Icon(
                Icons.verified_rounded,
                size: 14,
                color: Color(0xFF16A34A),
              ),
          ],
        ),
        trailing: canOpen
            ? FilledButton.tonal(
                onPressed: () => controller.openHistoryRecord(record),
                child: Text(isApk ? 'Install' : 'Open'),
              )
            : Text(
                record.status == 'completed'
                    ? (record.direction == 'sent' ? 'Sent' : 'Saved')
                    : record.status,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: record.status == 'completed'
                          ? const Color(0xFF16A34A)
                          : scheme.error,
                      fontWeight: FontWeight.w600,
                    ),
              ),
      ),
    );
  }

  Future<void> _confirmClearHistory(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear transfer history?'),
        content: const Text(
          'This removes the history log from BeamDrop. Saved files in Downloads/BeamDrop will not be deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await controller.clearHistory();
    }
  }
}
