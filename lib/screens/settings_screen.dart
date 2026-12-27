import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../state/app_controller.dart';
import '../widgets/connect_sheet.dart';

class SettingsScreen extends GetView<AppController> {
  const SettingsScreen({super.key});

  static const _avatarIcons = <String, IconData>{
    'person': Icons.person_rounded,
    'smartphone': Icons.smartphone_rounded,
    'bolt': Icons.bolt_rounded,
    'rocket': Icons.rocket_launch_rounded,
    'laptop': Icons.laptop_mac_rounded,
    'headphones': Icons.headphones_rounded,
    'games': Icons.sports_esports_rounded,
    'star': Icons.star_rounded,
  };

  static const _avatarColors = <int>[
    0xFF0E7490,
    0xFF4F46E5,
    0xFF0EA5E9,
    0xFF16A34A,
    0xFF8B5CF6,
    0xFFEC4899,
    0xFFF59E0B,
    0xFFEF4444,
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        _buildProfileCard(context),
        const SizedBox(height: 18),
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
        _sectionTitle(context, 'Internet P2P (No Server)'),
        Card(
          elevation: 0,
          color: scheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
          ),
          child: Obx(() {
            final count = controller.internetPeers.length;
            return ListTile(
              leading: Icon(
                Icons.public_rounded,
                color: count > 0 ? const Color(0xFF16A34A) : null,
              ),
              title: const Text('Connect over Internet'),
              subtitle: Text(
                count > 0
                    ? '$count peer(s) connected via WebRTC'
                    : 'Pair with an 8-digit code — no server setup needed',
              ),
              trailing: FilledButton.tonal(
                onPressed: () => showInternetConnectDialog(context, controller),
                child: const Text('Connect'),
              ),
            );
          }),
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

  Widget _buildProfileCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: scheme.primaryContainer.withValues(alpha: 0.42),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => _showEditProfileSheet(context),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Obx(() {
            final info = controller.deviceInfo.value;
            final name = info?.name ?? 'BeamDrop Device';
            final bio = info?.profileBio ?? '';
            final avatarKey = info?.profileAvatar ?? 'person';
            final avatarColor = Color(info?.profileColor ?? 0xFF0E7490);
            final iconData = _avatarIcons[avatarKey] ?? Icons.person_rounded;

            return Row(
              children: [
                CircleAvatar(
                  radius: 28,
                  backgroundColor: avatarColor,
                  child: Icon(iconData, color: Colors.white, size: 28),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        bio.isNotEmpty
                            ? bio
                            : 'Tap to customize your profile & status',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: () => _showEditProfileSheet(context),
                  icon: const Icon(Icons.edit_rounded, size: 16),
                  label: const Text('Edit'),
                ),
              ],
            );
          }),
        ),
      ),
    );
  }

  Future<void> _showEditProfileSheet(BuildContext context) async {
    final info = controller.deviceInfo.value;
    final nameController = TextEditingController(text: info?.name ?? '');
    final bioController = TextEditingController(text: info?.profileBio ?? '');
    var selectedAvatar = _avatarIcons.containsKey(info?.profileAvatar)
        ? info!.profileAvatar
        : 'person';
    var selectedColor = info?.profileColor ?? _avatarColors.first;
    String? nameError;

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final scheme = Theme.of(ctx).colorScheme;
            final bottomInset = MediaQuery.of(ctx).viewInsets.bottom;
            return SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(20, 4, 20, bottomInset + 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Edit Profile',
                      textAlign: TextAlign.center,
                      style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                    const SizedBox(height: 16),
                    Center(
                      child: CircleAvatar(
                        radius: 38,
                        backgroundColor: Color(selectedColor),
                        child: Icon(
                          _avatarIcons[selectedAvatar] ?? Icons.person_rounded,
                          color: Colors.white,
                          size: 38,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Avatar Icon',
                      style: Theme.of(ctx).textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurfaceVariant,
                          ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        for (final entry in _avatarIcons.entries)
                          ChoiceChip(
                            showCheckmark: false,
                            selected: selectedAvatar == entry.key,
                            onSelected: (_) {
                              setSheetState(() => selectedAvatar = entry.key);
                            },
                            label: Icon(
                              entry.value,
                              size: 20,
                              color: selectedAvatar == entry.key
                                  ? Color(selectedColor)
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'Color',
                      style: Theme.of(ctx).textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurfaceVariant,
                          ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      alignment: WrapAlignment.center,
                      children: [
                        for (final colorVal in _avatarColors)
                          InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () {
                              setSheetState(() => selectedColor = colorVal);
                            },
                            child: Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: Color(colorVal),
                                shape: BoxShape.circle,
                                border: selectedColor == colorVal
                                    ? Border.all(
                                        color: scheme.onSurface,
                                        width: 2.5,
                                      )
                                    : null,
                              ),
                              child: selectedColor == colorVal
                                  ? const Icon(
                                      Icons.check_rounded,
                                      color: Colors.white,
                                      size: 18,
                                    )
                                  : null,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: nameController,
                      maxLength: 36,
                      textCapitalization: TextCapitalization.words,
                      decoration: InputDecoration(
                        labelText: 'Display name',
                        hintText: 'e.g. Rohan\'s Phone',
                        errorText: nameError,
                        prefixIcon: const Icon(Icons.badge_outlined),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: bioController,
                      maxLength: 60,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(
                        labelText: 'Status / Bio (optional)',
                        hintText: 'e.g. Available to share',
                        prefixIcon: Icon(Icons.notes_rounded),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.of(ctx).pop(),
                            child: const Text('Cancel'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: FilledButton.icon(
                            onPressed: () async {
                              final trimmedName = nameController.text.trim();
                              if (trimmedName.isEmpty) {
                                setSheetState(
                                  () => nameError = 'Enter a display name',
                                );
                                return;
                              }
                              Navigator.of(ctx).pop();
                              await controller.updateProfile(
                                name: trimmedName,
                                bio: bioController.text.trim(),
                                avatar: selectedAvatar,
                                color: selectedColor,
                              );
                            },
                            icon: const Icon(Icons.check_rounded),
                            label: const Text('Save Profile'),
                          ),
                        ),
                      ],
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
}
