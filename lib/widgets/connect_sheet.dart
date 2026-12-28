import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';
import 'qr_scanner_screen.dart';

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
                  'Enter the local IP address and port shown on the other device running BeamDrop.',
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
                  final port =
                      int.tryParse(portController.text.trim()) ?? 45454;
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
  if (isSelfId || isSelfEndpoint) return;

  final peer = await controller.addManualPeer(
    name: scanned.name,
    ip: scanned.ip,
    port: scanned.port,
    knownId: scanned.id,
  );
  if (peer != null) {
    if (controller.stagedItems.isNotEmpty) {
      await controller.sendQueueToPeer(peer);
    } else {
      controller.setTab(1);
    }
  }
}

Future<void> showDeviceReceiveSheet(
  BuildContext context,
  AppController controller,
) async {
  await controller.refreshDeviceInfo();
  if (!context.mounted) return;

  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Obx(() {
            final info = controller.deviceInfo.value;
            final qrPayload = _buildQrPayload(info);
            final ipText = info != null && info.primaryIp != '0.0.0.0'
                ? '${info.primaryIp}:${info.port}'
                : 'No local Wi-Fi / hotspot IP';

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Local Connection QR',
                  textAlign: TextAlign.center,
                  style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Scan this QR from another device on the same Wi-Fi, hotspot, or Wi-Fi Direct.',
                  textAlign: TextAlign.center,
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 16),
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: scheme.outlineVariant.withValues(alpha: 0.4),
                      ),
                    ),
                    child: qrPayload.isNotEmpty
                        ? QrImageView(
                            data: qrPayload,
                            version: QrVersions.auto,
                            size: 196,
                            backgroundColor: Colors.white,
                          )
                        : SizedBox(
                            width: 196,
                            height: 196,
                            child: Center(
                              child: Text(
                                'Connect to Wi-Fi or\nturn on Hotspot first',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: scheme.onSurfaceVariant),
                              ),
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 14),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.fingerprint_rounded,
                            size: 18,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'ID: ${info?.id ?? '—'}',
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: 'Copy Device ID',
                            onPressed: info == null
                                ? null
                                : () => Clipboard.setData(
                                      ClipboardData(text: info.id),
                                    ),
                            icon: const Icon(Icons.copy_rounded, size: 17),
                          ),
                        ],
                      ),
                      const Divider(height: 10),
                      Row(
                        children: [
                          Icon(
                            Icons.wifi_rounded,
                            size: 18,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              ipText,
                              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () async {
                          Navigator.of(ctx).pop();
                          final raw = await Navigator.of(context).push<String>(
                            MaterialPageRoute(
                              builder: (_) => const QrScannerScreen(),
                            ),
                          );
                          if (raw == null || !context.mounted) return;
                          final parsed = parseConnectionCode(raw);
                          if (parsed != null) {
                            await _connectFromQr(context, controller, parsed);
                          }
                        },
                        icon: const Icon(Icons.qr_code_scanner_rounded),
                        label: const Text('Scan QR'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          showManualConnectDialog(context, controller);
                        },
                        icon: const Icon(Icons.add_link_rounded),
                        label: const Text('Enter IP'),
                      ),
                    ),
                  ],
                ),
              ],
            );
          }),
        ),
      );
    },
  );
}
