import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../state/app_controller.dart';

class SettingsScreen extends GetView<AppController> {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        _sectionTitle(context, 'Device & Receiving'),
        Card(
          elevation: 0,
          color: scheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
          ),
          child: Column(
            children: [
              Obx(
                () => ListTile(
                  leading: const Icon(Icons.smartphone_rounded),
                  title: const Text('Device Name'),
                  subtitle: Text(
                    controller.deviceInfo.value?.name ?? 'BeamDrop Device',
                  ),
                  trailing: const Icon(Icons.edit_rounded, size: 18),
                  onTap: () => _showRenameDialog(context),
                ),
              ),
              const Divider(height: 1),
              Obx(
                () => SwitchListTile(
                  secondary: const Icon(Icons.download_done_rounded),
                  title: const Text('Auto-accept incoming transfers'),
                  subtitle: const Text('Skip prompt for all devices (connected peers auto-accept)'),
                  value: controller.autoAccept.value,
                  onChanged: controller.setAutoAccept,
                ),
              ),
              const Divider(height: 1),
              Obx(
                () => SwitchListTile(
                  secondary: const Icon(Icons.sync_rounded),
                  title: const Text('Run in background'),
                  subtitle: Text(
                    controller.backgroundEnabled.value
                        ? 'Keep listening for files & chat when app is closed'
                        : 'Stop server & discovery when app closes',
                  ),
                  value: controller.backgroundEnabled.value,
                  onChanged: controller.setBackgroundService,
                ),
              ),
              const Divider(height: 1),
              const ListTile(
                leading: Icon(Icons.folder_rounded),
                title: Text('Save Location'),
                subtitle: Text('Internal Storage / Download / BeamDrop'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        _sectionTitle(context, 'Appearance'),
        Card(
          elevation: 0,
          color: scheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Obx(
              () => SegmentedButton<ThemeMode>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: ThemeMode.system,
                    icon: Icon(Icons.brightness_auto_rounded, size: 18),
                    label: Text('System'),
                  ),
                  ButtonSegment(
                    value: ThemeMode.light,
                    icon: Icon(Icons.light_mode_rounded, size: 18),
                    label: Text('Light'),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    icon: Icon(Icons.dark_mode_rounded, size: 18),
                    label: Text('Dark'),
                  ),
                ],
                selected: {controller.themeMode.value},
                onSelectionChanged: (sel) => controller.setThemeMode(sel.first),
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),
        _sectionTitle(context, 'Permissions'),
        Card(
          elevation: 0,
          color: scheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
          ),
          child: Obx(() {
            final perms = controller.permissions.value;
            return Column(
              children: [
                _permissionTile(
                  context,
                  title: 'Nearby Wi-Fi / Location',
                  subtitle: 'Required for Wi-Fi Direct & peer scanning',
                  granted: perms.nearbyDevices,
                  onTap: controller.requestPermissions,
                ),
                const Divider(height: 1),
                _permissionTile(
                  context,
                  title: 'Storage & Media',
                  subtitle: 'Access files, photos, videos, and audio',
                  granted: perms.storage,
                  onTap: controller.requestPermissions,
                ),
                const Divider(height: 1),
                _permissionTile(
                  context,
                  title: 'Install Received APKs',
                  subtitle: 'Allow installing shared Android apps',
                  granted: perms.installPackages,
                  onTap: controller.openInstallSettings,
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.settings_applications_rounded),
                  title: const Text('System App Settings'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: controller.openAppSettings,
                ),
              ],
            );
          }),
        ),
        const SizedBox(height: 18),
        _sectionTitle(context, 'Kotlin Connection Engine'),
        Card(
          elevation: 0,
          color: scheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
          ),
          child: Obx(() {
            final info = controller.deviceInfo.value;
            final p2p = controller.wifiDirect.value;
            return Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.router_rounded),
                  title: const Text('Primary IP & TCP Port'),
                  subtitle: Text(
                    '${info?.primaryIp ?? '0.0.0.0'}:${info?.port ?? 45454}',
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: controller.refreshDeviceInfo,
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.wifi_tethering_rounded),
                  title: const Text('Wi-Fi Direct'),
                  subtitle: Text(
                    p2p.supported
                        ? (p2p.enabled
                            ? 'Supported & enabled'
                            : 'Supported (turn on Wi-Fi to use)')
                        : 'Unavailable on this device',
                  ),
                ),
                const Divider(height: 1),
                const ListTile(
                  leading: Icon(Icons.verified_user_rounded),
                  title: Text('Transfer Protocol'),
                  subtitle: Text(
                    'Framed TCP · 64 KB chunks · NSD mDNS · SHA-256 checksum',
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.info_outline_rounded),
                  title: const Text('Platform'),
                  subtitle: Text(
                    '${info?.manufacturer ?? ''} ${info?.model ?? 'Android'} '
                    '· Android ${info?.androidVersion ?? ''} (SDK ${info?.sdkInt ?? '-'})',
                  ),
                ),
              ],
            );
          }),
        ),
      ],
    );
  }

  Widget _sectionTitle(BuildContext context, String label) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        label,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: Theme.of(context).colorScheme.primary,
            ),
      ),
    );
  }

  Widget _permissionTile(
    BuildContext context, {
    required String title,
    required String subtitle,
    required bool granted,
    required VoidCallback onTap,
  }) {
    return ListTile(
      leading: Icon(
        granted ? Icons.check_circle_rounded : Icons.error_outline_rounded,
        color: granted
            ? const Color(0xFF16A34A)
            : Theme.of(context).colorScheme.error,
      ),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: granted
          ? const Text(
              'Granted',
              style: TextStyle(
                color: Color(0xFF16A34A),
                fontWeight: FontWeight.w600,
              ),
            )
          : FilledButton.tonal(
              onPressed: onTap,
              child: const Text('Allow'),
            ),
    );
  }

  Future<void> _showRenameDialog(BuildContext context) async {
    final textController = TextEditingController(
      text: controller.deviceInfo.value?.name ?? '',
    );
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename Device'),
        content: TextField(
          controller: textController,
          autofocus: true,
          maxLength: 36,
          decoration: const InputDecoration(
            labelText: 'Visible name',
            hintText: 'e.g. Rohan\'s Phone',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(textController.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (updated != null && updated.isNotEmpty) {
      await controller.updateDeviceName(updated);
    }
  }
}
