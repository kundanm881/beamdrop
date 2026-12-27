import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';
import 'qr_scanner_screen.dart';

Future<void> showInternetConnectDialog(
  BuildContext context,
  AppController controller,
) async {
  var mode = 'share'; // 'share' or 'enter'
  var busy = false;
  String? generatedCode = controller.currentPersistentInternetCode;
  String? statusText = controller.internetPeeringStatus.value.isNotEmpty
      ? controller.internetPeeringStatus.value
      : null;
  String? errorText;
  final codeInput = TextEditingController();
  var sheetOpen = true;

  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) {
        final scheme = Theme.of(ctx).colorScheme;
        final bottomInset = MediaQuery.of(ctx).viewInsets.bottom;

        void safeUpdate(VoidCallback fn) {
          if (sheetOpen && ctx.mounted) {
            setSheetState(fn);
          }
        }

        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(20, 4, 20, bottomInset + 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.public_rounded, color: scheme.primary),
                    const SizedBox(width: 8),
                    Text(
                      'Connect over Internet',
                      style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Share or enter an 8-digit code. Chats and files go directly peer-to-peer over encrypted WebRTC.',
                  textAlign: TextAlign.center,
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 14),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'share', label: Text('Share Code')),
                    ButtonSegment(value: 'enter', label: Text('Enter Code')),
                  ],
                  selected: {mode},
                  onSelectionChanged: (sel) {
                    safeUpdate(() {
                      mode = sel.first;
                      errorText = null;
                      statusText = null;
                    });
                  },
                ),
                const SizedBox(height: 18),
                if (mode == 'share') ...[
                  if (generatedCode == null)
                    FilledButton.icon(
                      onPressed: busy
                          ? null
                          : () async {
                              safeUpdate(() {
                                busy = true;
                                errorText = null;
                                statusText = 'Generating code...';
                              });
                              try {
                                final digits = await controller
                                    .startInternetNumericInvite(
                                  onStatus: (s) =>
                                      safeUpdate(() => statusText = s),
                                  onConnected: (peerName) {
                                    controller.setTab(1);
                                    if (sheetOpen && ctx.mounted) {
                                      Navigator.of(ctx).pop();
                                    }
                                  },
                                  onError: (err) => safeUpdate(() {
                                    errorText = err;
                                    statusText = null;
                                    busy = false;
                                  }),
                                );
                                safeUpdate(() {
                                  generatedCode = digits;
                                  busy = false;
                                });
                              } catch (e) {
                                safeUpdate(() {
                                  errorText = e
                                      .toString()
                                      .replaceFirst('Exception: ', '');
                                  statusText = null;
                                  busy = false;
                                });
                              }
                            },
                      icon: busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.dialpad_rounded),
                      label: Text(
                        busy ? 'Creating code...' : 'Generate 8-Digit Code',
                      ),
                    )
                  else ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 18,
                        horizontal: 16,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: scheme.primary.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Column(
                        children: [
                          Text(
                            'Your Connection Code',
                            style: Theme.of(ctx).textTheme.labelMedium?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                          const SizedBox(height: 8),
                          SelectableText(
                            formatNumericCode(generatedCode!),
                            style: Theme.of(ctx)
                                .textTheme
                                .headlineMedium
                                ?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 3,
                                  color: scheme.primary,
                                ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              OutlinedButton.icon(
                                onPressed: () {
                                  Clipboard.setData(
                                    ClipboardData(
                                      text: formatNumericCode(generatedCode!),
                                    ),
                                  );
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'Copied ${formatNumericCode(generatedCode!)}',
                                      ),
                                    ),
                                  );
                                },
                                icon: const Icon(Icons.copy_rounded, size: 18),
                                label: const Text('Copy'),
                              ),
                              const SizedBox(width: 8),
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () async {
                                        await controller
                                            .cancelInternetNumericInvite();
                                        final fresh = await controller
                                            .regenerateInternetCode();
                                        safeUpdate(() {
                                          generatedCode = fresh;
                                          statusText = null;
                                          errorText = null;
                                        });
                                      },
                                child: const Text('New Code'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          FilledButton.tonalIcon(
                            onPressed: busy
                                ? null
                                : () async {
                                    safeUpdate(() {
                                      busy = true;
                                      errorText = null;
                                      statusText = 'Publishing invite...';
                                    });
                                    try {
                                      await controller
                                          .startInternetNumericInvite(
                                        onStatus: (s) =>
                                            safeUpdate(() => statusText = s),
                                        onConnected: (peerName) {
                                          controller.setTab(1);
                                          if (sheetOpen && ctx.mounted) {
                                            Navigator.of(ctx).pop();
                                          }
                                        },
                                        onError: (err) => safeUpdate(() {
                                          errorText = err;
                                          statusText = null;
                                          busy = false;
                                        }),
                                      );
                                      safeUpdate(() => busy = false);
                                    } catch (e) {
                                      safeUpdate(() {
                                        errorText = e
                                            .toString()
                                            .replaceFirst('Exception: ', '');
                                        statusText = null;
                                        busy = false;
                                      });
                                    }
                                  },
                            icon: Icon(
                              controller.internetPeeringStatus.value.isNotEmpty
                                  ? Icons.refresh_rounded
                                  : Icons.play_arrow_rounded,
                              size: 18,
                            ),
                            label: Text(
                              controller.internetPeeringStatus.value.isNotEmpty
                                  ? 'Refresh Connection'
                                  : 'Start Waiting for Peer',
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (statusText != null) ...[
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              statusText!,
                              style: Theme.of(ctx)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ] else ...[
                  TextField(
                    controller: codeInput,
                    keyboardType: TextInputType.number,
                    maxLength: 12,
                    textAlign: TextAlign.center,
                    style: Theme.of(ctx).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          letterSpacing: 2.5,
                        ),
                    decoration: InputDecoration(
                      labelText: '7–10 digit code',
                      hintText: '4829 1730',
                      errorText: errorText,
                      prefixIcon: const Icon(Icons.dialpad_rounded),
                    ),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: busy
                        ? null
                        : () async {
                            final digits = normalizeNumericCode(codeInput.text);
                            if (!isValidNumericConnectCode(digits)) {
                              safeUpdate(
                                () => errorText = 'Enter a 7 to 10 digit code',
                              );
                              return;
                            }
                            safeUpdate(() {
                              busy = true;
                              errorText = null;
                              statusText = 'Connecting...';
                            });
                            try {
                              await controller.joinInternetNumericCode(
                                rawCode: digits,
                                onStatus: (s) =>
                                    safeUpdate(() => statusText = s),
                              );
                              controller.setTab(1);
                              if (sheetOpen && ctx.mounted) {
                                Navigator.of(ctx).pop();
                              }
                            } catch (e) {
                              safeUpdate(() {
                                errorText = e
                                    .toString()
                                    .replaceFirst('Exception: ', '');
                                statusText = null;
                                busy = false;
                              });
                            }
                          },
                    icon: busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.link_rounded),
                    label: Text(busy ? 'Connecting...' : 'Connect'),
                  ),
                  if (statusText != null && busy) ...[
                    const SizedBox(height: 10),
                    Text(
                      statusText!,
                      textAlign: TextAlign.center,
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                    ),
                  ],
                ],
                if (errorText != null && mode == 'share') ...[
                  const SizedBox(height: 10),
                  Text(
                    errorText!,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: scheme.error, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    ),
  );
  sheetOpen = false;
}

Future<PeerDevice?> showManualConnectDialog(
  BuildContext context,
  AppController controller,
) async {
  final ipController = TextEditingController();
  final portController = TextEditingController(
    text: (controller.deviceInfo.value?.port ?? 45454).toString(),
  );
  final nameController = TextEditingController();
  String? errorText;

  return showDialog<PeerDevice>(
    context: context,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setState) {
          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.lan_rounded),
                SizedBox(width: 8),
                Text('Connect by IP'),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Enter the IP address and port shown on the other device running BeamDrop.',
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: ipController,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Device IP address',
                    hintText: '192.168.1.42',
                    errorText: errorText,
                    prefixIcon: const Icon(Icons.dns_rounded),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: nameController,
                        decoration: const InputDecoration(
                          labelText: 'Label (optional)',
                          hintText: 'Pixel 9',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: portController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Port',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () async {
                  final ip = ipController.text.trim();
                  if (!isValidIpv4(ip)) {
                    setState(() => errorText = 'Enter a valid IPv4 address');
                    return;
                  }
                  final port = int.tryParse(portController.text.trim()) ?? 45454;
                  final peer = await controller.addManualPeer(
                    name: nameController.text.trim().isEmpty
                        ? ip
                        : nameController.text.trim(),
                    ip: ip,
                    port: port,
                  );
                  if (ctx.mounted) Navigator.of(ctx).pop(peer);
                },
                child: const Text('Add Device'),
              ),
            ],
          );
        },
      );
    },
  );
}

String _buildQrPayload(DeviceInfo? info) {
  if (info == null) return '';
  final uri = info.connectionUri.trim();
  if (uri.isNotEmpty && info.primaryIp != '0.0.0.0') return uri;
  if (info.primaryIp.isEmpty || info.primaryIp == '0.0.0.0') return '';
  final encodedName = Uri.encodeQueryComponent(info.name);
  return 'beamdrop://connect?ip=${info.primaryIp}&port=${info.port}&name=$encodedName&id=${info.id}';
}

Future<void> _connectFromQr(
  BuildContext context,
  AppController controller,
  ParsedConnectionInfo scanned,
) async {
  final current = controller.deviceInfo.value;
  final isSelfId =
      current != null && scanned.id != null && scanned.id == current.id;
  final isSelfEndpoint = current != null &&
      scanned.ip == current.primaryIp &&
      scanned.port == current.port;
  if (isSelfId || isSelfEndpoint) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text("That is this device's QR code")),
    );
    return;
  }

  final peer = await controller.addManualPeer(
    name: scanned.name,
    ip: scanned.ip,
    port: scanned.port,
  );
  if (peer != null) {
    if (controller.stagedItems.isNotEmpty) {
      await controller.sendQueueToPeer(peer);
    } else {
      controller.setTab(0);
    }
  }
}

Future<void> showDeviceReceiveSheet(
  BuildContext context,
  AppController controller,
) async {
  await controller.refreshDeviceInfo();
  if (!context.mounted) return;
  final info = controller.deviceInfo.value;
  final scheme = Theme.of(context).colorScheme;
  final qrPayload = _buildQrPayload(info);
  final endpoint = '${info?.primaryIp ?? '0.0.0.0'}:${info?.port ?? 45454}';

  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Connect via QR',
                style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              Text(
                info?.name ?? 'BeamDrop Device',
                textAlign: TextAlign.center,
                style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          controller.serverRunning.value
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_off_rounded,
                          size: 16,
                          color: controller.serverRunning.value
                              ? const Color(0xFF16A34A)
                              : scheme.error,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          controller.serverRunning.value
                              ? 'TCP listener active on port ${info?.port ?? 45454}'
                              : 'Receiver stopped',
                          style: Theme.of(ctx).textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (qrPayload.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(18),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.08),
                              blurRadius: 12,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: QrImageView(
                          data: qrPayload,
                          version: QrVersions.auto,
                          size: 204,
                          backgroundColor: Colors.white,
                          eyeStyle: const QrEyeStyle(
                            eyeShape: QrEyeShape.square,
                            color: Color(0xFF0F172A),
                          ),
                          dataModuleStyle: const QrDataModuleStyle(
                            dataModuleShape: QrDataModuleShape.square,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                      )
                    else
                      Container(
                        width: 228,
                        height: 228,
                        alignment: Alignment.center,
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: scheme.surface,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: scheme.outlineVariant.withValues(alpha: 0.6),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.wifi_off_rounded,
                              size: 40,
                              color: scheme.outline,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Connect to Wi-Fi, hotspot, or Wi-Fi Direct to generate a QR code.',
                              textAlign: TextAlign.center,
                              style: Theme.of(ctx)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 12),
                    SelectableText(
                      endpoint,
                      style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.4,
                          ),
                    ),
                    if ((info?.addresses.length ?? 0) > 1) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        alignment: WrapAlignment.center,
                        children: [
                          for (final addr in info!.addresses)
                            Chip(
                              visualDensity: VisualDensity.compact,
                              label: Text(
                                '${addr.kind.toUpperCase()}: ${addr.ip}',
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () async {
                  Navigator.of(ctx).pop();
                  final scanned =
                      await Navigator.of(context).push<ParsedConnectionInfo>(
                    MaterialPageRoute(
                      builder: (_) => const QrScannerScreen(),
                    ),
                  );
                  if (scanned == null || !context.mounted) return;
                  await _connectFromQr(context, controller, scanned);
                },
                icon: const Icon(Icons.qr_code_scanner_rounded),
                label: const Text('Scan QR to Connect'),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: endpoint));
                        Navigator.of(ctx).pop();
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Copied $endpoint')),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded),
                      label: const Text('Copy IP:Port'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        final uri = qrPayload;
                        if (uri.isNotEmpty) {
                          Clipboard.setData(ClipboardData(text: uri));
                        }
                        Navigator.of(ctx).pop();
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              uri.isNotEmpty
                                  ? 'Connection link copied'
                                  : 'No active connection link yet',
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.link_rounded),
                      label: const Text('Copy Link'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Scan the QR code from another phone running BeamDrop to connect directly on the same Wi-Fi, hotspot, or Wi-Fi Direct group.',
                textAlign: TextAlign.center,
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

Future<PeerDevice?> showPeerPickerSheet(
  BuildContext context,
  AppController controller,
) async {
  return showModalBottomSheet<PeerDevice>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      return Obx(
        () {
          final peers = controller.peers.toList();
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Choose Recipient',
                          style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          Navigator.of(ctx).pop();
                          final added =
                              await showManualConnectDialog(context, controller);
                          if (added != null) {
                            await controller.sendQueueToPeer(added);
                          }
                        },
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('Add IP'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (peers.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Column(
                        children: [
                          Icon(
                            Icons.devices_other_rounded,
                            size: 40,
                            color: Theme.of(ctx).colorScheme.outline,
                          ),
                          const SizedBox(height: 10),
                          const Text('No nearby devices found yet'),
                          const SizedBox(height: 6),
                          Text(
                            'Make sure BeamDrop is open on the other Android device, or add its IP address manually.',
                            textAlign: TextAlign.center,
                            style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                                  color: Theme.of(ctx)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                        ],
                      ),
                    )
                  else
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 320),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: peers.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 6),
                        itemBuilder: (ctx, i) {
                          final peer = peers[i];
                          return ListTile(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            tileColor: Theme.of(ctx)
                                .colorScheme
                                .surfaceContainerHighest
                                .withValues(alpha: 0.5),
                            leading: CircleAvatar(
                              child: Icon(
                                peer.transport == 'wifi_direct'
                                    ? Icons.phonelink_ring_rounded
                                    : Icons.smartphone_rounded,
                              ),
                            ),
                            title: Text(
                              peer.name,
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: Text(
                              peer.canSendDirectly
                                  ? '${transportLabel(peer.transport)} · ${peer.ip}:${peer.port}'
                                  : '${transportLabel(peer.transport)} · Tap Connect first',
                            ),
                            trailing: peer.canSendDirectly
                                ? const Icon(Icons.send_rounded)
                                : const Icon(Icons.link_rounded),
                            onTap: () => Navigator.of(ctx).pop(peer),
                          );
                        },
                      ),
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
