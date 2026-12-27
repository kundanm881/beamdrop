import 'dart:typed_data';

import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';
import '../widgets/connect_sheet.dart';

class SendScreen extends StatefulWidget {
  const SendScreen({super.key});

  @override
  State<SendScreen> createState() => _SendScreenState();
}

class _SendScreenState extends State<SendScreen>
    with SingleTickerProviderStateMixin {
  final AppController controller = Get.find<AppController>();
  late final TabController _tabController;
  final TextEditingController _searchController = TextEditingController();
  final RxString _searchQuery = ''.obs;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _searchController.addListener(() {
      _searchQuery.value = _searchController.text.trim().toLowerCase();
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Container(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(14),
            ),
            child: TabBar(
              controller: _tabController,
              dividerColor: Colors.transparent,
              indicatorSize: TabBarIndicatorSize.tab,
              indicator: BoxDecoration(
                color: scheme.surface,
                borderRadius: BorderRadius.circular(12),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.06),
                    blurRadius: 4,
                  ),
                ],
              ),
              padding: const EdgeInsets.all(4),
              tabs: [
                const Tab(text: 'Apps'),
                const Tab(text: 'Files'),
                Tab(
                  child: Obx(
                    () => Text('Queue (${controller.stagedItems.length})'),
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              _buildAppsTab(context),
              _buildFilesTab(context),
              _buildQueueTab(context),
            ],
          ),
        ),
        Obx(
          () => controller.stagedItems.isNotEmpty
              ? _buildSendBar(context)
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _buildAppsTab(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchController,
                  decoration: InputDecoration(
                    hintText: 'Search installed apps...',
                    prefixIcon: const Icon(Icons.search_rounded),
                    isDense: true,
                    filled: true,
                    fillColor: scheme.surfaceContainerLow,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                    suffixIcon: Obx(
                      () => _searchQuery.value.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.close_rounded, size: 18),
                              onPressed: _searchController.clear,
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Obx(
                () => FilterChip(
                  label: const Text('System'),
                  selected: controller.includeSystemApps.value,
                  onSelected: (value) {
                    controller.loadInstalledApps(includeSystem: value);
                  },
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Obx(() {
            if (controller.loadingApps.value) {
              return const Center(child: CircularProgressIndicator());
            }
            final query = _searchQuery.value;
            final apps = controller.installedApps;
            final filtered = query.isEmpty
                ? apps
                : apps
                    .where(
                      (app) =>
                          app.name.toLowerCase().contains(query) ||
                          app.packageName.toLowerCase().contains(query),
                    )
                    .toList();

            if (filtered.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.apps_rounded,
                        size: 42,
                        color: scheme.outline,
                      ),
                      const SizedBox(height: 10),
                      const Text('No apps matched your filter'),
                      const SizedBox(height: 8),
                      TextButton.icon(
                        onPressed: () =>
                            controller.loadInstalledApps(forceRefresh: true),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Reload Apps'),
                      ),
                    ],
                  ),
                ),
              );
            }

            return RefreshIndicator(
              onRefresh: () =>
                  controller.loadInstalledApps(forceRefresh: true),
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                itemExtent: 76,
                scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                addAutomaticKeepAlives: false,
                itemCount: filtered.length,
                itemBuilder: (context, index) {
                  return _AppListRow(
                    key: ValueKey(filtered[index].packageName),
                    app: filtered[index],
                    controller: controller,
                  );
                },
              ),
            );
          }),
        ),
      ],
    );
  }

  Widget _buildFilesTab(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      children: [
        Text(
          'Pick from Device',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
        ),
        const SizedBox(height: 10),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.5,
          children: [
            _buildCategoryCard(
              context,
              title: 'Any File',
              subtitle: 'ZIP, APK, docs',
              icon: Icons.folder_open_rounded,
              color: scheme.primary,
              onTap: () => controller.pickFiles(mimeType: '*/*'),
            ),
            _buildCategoryCard(
              context,
              title: 'Photos',
              subtitle: 'JPG, PNG, HEIC',
              icon: Icons.photo_library_rounded,
              color: const Color(0xFF0EA5E9),
              onTap: () => controller.pickFiles(mimeType: 'image/*'),
            ),
            _buildCategoryCard(
              context,
              title: 'Videos',
              subtitle: 'MP4, MKV, MOV',
              icon: Icons.video_library_rounded,
              color: const Color(0xFF8B5CF6),
              onTap: () => controller.pickFiles(mimeType: 'video/*'),
            ),
            _buildCategoryCard(
              context,
              title: 'Audio',
              subtitle: 'MP3, WAV, FLAC',
              icon: Icons.library_music_rounded,
              color: const Color(0xFFEC4899),
              onTap: () => controller.pickFiles(mimeType: 'audio/*'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: () => controller.pickFiles(
            mimeType: '*/*',
            extraMimeTypes: [
              'application/pdf',
              'text/plain',
              'application/msword',
              'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
              'application/vnd.ms-excel',
              'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            ],
          ),
          icon: const Icon(Icons.description_rounded),
          label: const Text('Pick PDFs & Documents'),
        ),
        const SizedBox(height: 20),
        Obx(() {
          final fileItems =
              controller.stagedItems.where((i) => i.kind != 'app').toList();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Selected Files (${fileItems.length})',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 8),
              if (fileItems.isEmpty)
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    'Tap any category above to pick one or multiple files using Android\'s Storage Access Framework.',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                )
              else
                for (final item in fileItems) _buildQueueTile(context, item),
            ],
          );
        }),
      ],
    );
  }

  Widget _buildCategoryCard(
    BuildContext context, {
    required String title,
    required String subtitle,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: color.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: color.withValues(alpha: 0.28)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Icon(icon, color: color, size: 28),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    subtitle,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildQueueTab(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Obx(() {
      if (controller.stagedItems.isEmpty) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.outbox_rounded, size: 48, color: scheme.outline),
                const SizedBox(height: 12),
                Text(
                  'Your send queue is empty',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Select installed apps or pick files from the other tabs to beam them in a single batch.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ),
        );
      }

      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
        children: [
          Row(
            children: [
              Text(
                '${controller.stagedItems.length} item(s) · ${formatBytes(controller.totalStagedBytes)}',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: controller.clearStagedItems,
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('Clear'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final item in controller.stagedItems)
            _buildQueueTile(context, item),
        ],
      );
    });
  }

  Widget _buildQueueTile(BuildContext context, ShareItem item) {
    final scheme = Theme.of(context).colorScheme;
    final color = accentForItem(item.kind, item.mimeType, item.name, scheme);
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
            iconForItem(item.kind, item.mimeType, item.name),
            color: color,
          ),
        ),
        title: Text(
          item.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          item.kind == 'app'
              ? '${item.isSplitApk ? 'Split APK Bundle' : 'APK'} · ${formatBytes(item.size)}'
              : formatBytes(item.size),
        ),
        trailing: IconButton(
          icon: const Icon(Icons.close_rounded),
          onPressed: () => controller.removeStagedItem(item.id),
        ),
      ),
    );
  }

  Widget _buildSendBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Obx(
              () => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${controller.stagedItems.length} item${controller.stagedItems.length == 1 ? '' : 's'} ready',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    formatBytes(controller.totalStagedBytes),
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
            ),
          ),
          FilledButton.icon(
            onPressed: () async {
              final peer = await showPeerPickerSheet(context, controller);
              if (peer != null) {
                if (!peer.canSendDirectly && peer.transport == 'wifi_direct') {
                  await controller.connectWifiDirect(peer);
                } else {
                  await controller.sendQueueToPeer(peer);
                }
              }
            },
            icon: const Icon(Icons.send_rounded),
            label: const Text('Send Now'),
          ),
        ],
      ),
    );
  }
}

/// Isolated row widget so selecting an app or resolving its icon NEVER rebuilds
/// the surrounding ListView or other visible rows.
class _AppListRow extends StatelessWidget {
  const _AppListRow({
    super.key,
    required this.app,
    required this.controller,
  });

  final InstalledApp app;
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final iconRx = controller.iconObservableFor(app.packageName);

    return Obx(() {
      final selected = controller.isAppSelected(app.packageName);
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: selected
              ? scheme.primaryContainer.withValues(alpha: 0.45)
              : scheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: selected
                  ? scheme.primary
                  : scheme.outlineVariant.withValues(alpha: 0.35),
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => controller.toggleAppSelection(app),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  _AppIconTile(iconRx: iconRx),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          app.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                'v${app.versionName} · ${formatBytes(app.size)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ),
                            if (app.isSplitApk) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF59E0B)
                                      .withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: const Text(
                                  'APKS',
                                  style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFFB45309),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                  Checkbox(
                    value: selected,
                    onChanged: (_) => controller.toggleAppSelection(app),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }
}

class _AppIconTile extends StatelessWidget {
  const _AppIconTile({required this.iconRx});

  final Rxn<Uint8List> iconRx;

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final bytes = iconRx.value;
      if (bytes == null) {
        return Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: const Color(0xFF16A34A).withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Icon(
            Icons.android_rounded,
            color: Color(0xFF16A34A),
          ),
        );
      }
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Image.memory(
          bytes,
          width: 42,
          height: 42,
          cacheWidth: 84,
          cacheHeight: 84,
          fit: BoxFit.cover,
          gaplessPlayback: true,
        ),
      );
    });
  }
}
