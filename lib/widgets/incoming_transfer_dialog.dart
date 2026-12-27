import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../utils/formatters.dart';

class IncomingTransferDialog extends StatelessWidget {
  const IncomingTransferDialog({
    super.key,
    required this.request,
    required this.onAccept,
    required this.onDecline,
  });

  final IncomingRequest request;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final appCount = request.items.where((i) => i.kind == 'app').length;
    final fileCount = request.items.length - appCount;

    final summaryParts = <String>[
      if (fileCount > 0) '$fileCount file${fileCount == 1 ? '' : 's'}',
      if (appCount > 0) '$appCount app${appCount == 1 ? '' : 's'}',
    ];

    return AlertDialog(
      icon: CircleAvatar(
        radius: 26,
        backgroundColor: scheme.primaryContainer,
        child: Icon(
          Icons.download_rounded,
          color: scheme.onPrimaryContainer,
          size: 28,
        ),
      ),
      title: Text(
        'Incoming from ${request.senderName}',
        textAlign: TextAlign.center,
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${summaryParts.join(' & ')} · ${formatBytes(request.totalBytes)}',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
            ),
            if (request.senderIp.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                request.senderIp,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: scheme.outline,
                    ),
              ),
            ],
            const SizedBox(height: 14),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: request.items.length,
                separatorBuilder: (_, _) => const SizedBox(height: 6),
                itemBuilder: (context, index) {
                  final item = request.items[index];
                  final color =
                      accentForItem(item.kind, item.mimeType, item.name, scheme);
                  return Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          iconForItem(item.kind, item.mimeType, item.name),
                          color: color,
                          size: 22,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(fontWeight: FontWeight.w600),
                              ),
                              Text(
                                item.kind == 'app'
                                    ? '${item.isSplitApk ? 'Split APK Bundle' : 'Android App'} · ${formatBytes(item.size)}'
                                    : formatBytes(item.size),
                                style: Theme.of(context)
                                    .textTheme
                                    .labelSmall
                                    ?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.verified_user_outlined, size: 14, color: scheme.primary),
                const SizedBox(width: 4),
                Text(
                  'Saved to Downloads/BeamDrop · SHA-256 verified',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ],
        ),
      ),
      actionsAlignment: MainAxisAlignment.spaceEvenly,
      actions: [
        OutlinedButton.icon(
          onPressed: onDecline,
          icon: const Icon(Icons.close_rounded),
          label: const Text('Decline'),
        ),
        FilledButton.icon(
          onPressed: onAccept,
          icon: const Icon(Icons.check_rounded),
          label: const Text('Accept'),
        ),
      ],
    );
  }
}
