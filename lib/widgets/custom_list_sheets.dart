import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../utils/formatters.dart';

const List<int> kCustomListColors = <int>[
  0xFF0E7490,
  0xFF4F46E5,
  0xFF16A34A,
  0xFFEC4899,
  0xFFF59E0B,
  0xFF8B5CF6,
  0xFFEF4444,
  0xFF0EA5E9,
];

Future<CustomChatList?> showCreateOrEditCustomListSheet(
  BuildContext context,
  AppController controller, {
  CustomChatList? existing,
  String? preselectKey,
}) async {
  final nameCtrl = TextEditingController(text: existing?.name ?? '');
  final selectedKeys = <String>{
    ...?existing?.memberKeys,
    if (preselectKey != null && preselectKey.isNotEmpty) preselectKey,
  };
  var selectedColor = existing?.colorValue ?? kCustomListColors.first;
  String? errorText;

  final result = await showModalBottomSheet<CustomChatList>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) {
        final scheme = Theme.of(ctx).colorScheme;
        final bottomInset = MediaQuery.of(ctx).viewInsets.bottom;
        final groups = controller.sortedGroups;
        final peers = controller.chatThreadPeers;

        return SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, 4, 20, bottomInset + 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        existing == null ? 'New Custom List' : 'Edit List',
                        style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ),
                    if (existing != null)
                      IconButton(
                        tooltip: 'Delete list',
                        onPressed: () {
                          controller.deleteCustomChatList(existing.id);
                          Navigator.of(ctx).pop();
                        },
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          color: scheme.error,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  maxLength: 24,
                  textCapitalization: TextCapitalization.words,
                  decoration: InputDecoration(
                    labelText: 'List name',
                    hintText: 'e.g. Work, Family, Friends',
                    errorText: errorText,
                    prefixIcon: const Icon(Icons.label_outline_rounded),
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    for (final c in kCustomListColors)
                      InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => setSheetState(() => selectedColor = c),
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: Color(c),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: selectedColor == c
                                  ? scheme.onSurface
                                  : Colors.transparent,
                              width: 2.5,
                            ),
                          ),
                          child: selectedColor == c
                              ? const Icon(
                                  Icons.check_rounded,
                                  color: Colors.white,
                                  size: 16,
                                )
                              : null,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  'Include chats (${selectedKeys.length})',
                  style: Theme.of(ctx).textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 6),
                if (groups.isEmpty && peers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Text(
                      'No chats available yet. You can still create this list and add chats later.',
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final g in groups)
                          CheckboxListTile(
                            dense: true,
                            value: selectedKeys.contains(g.threadKey),
                            onChanged: (_) => setSheetState(() {
                              if (selectedKeys.contains(g.threadKey)) {
                                selectedKeys.remove(g.threadKey);
                              } else {
                                selectedKeys.add(g.threadKey);
                              }
                            }),
                            secondary: Icon(
                              Icons.groups_rounded,
                              color: scheme.secondary,
                            ),
                            title: Text(g.name, maxLines: 1),
                            subtitle: Text('${g.members.length} member(s)'),
                          ),
                        for (final p in peers)
                          CheckboxListTile(
                            dense: true,
                            value: selectedKeys.contains(p.ip),
                            onChanged: (_) => setSheetState(() {
                              if (selectedKeys.contains(p.ip)) {
                                selectedKeys.remove(p.ip);
                              } else {
                                selectedKeys.add(p.ip);
                              }
                            }),
                            secondary: Icon(
                              p.transport == 'internet'
                                  ? Icons.public_rounded
                                  : Icons.wifi_rounded,
                              color: scheme.primary,
                            ),
                            title: Text(p.name, maxLines: 1),
                            subtitle: Text(connectionTypeLabel(p.transport)),
                          ),
                      ],
                    ),
                  ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () {
                    final trimmed = nameCtrl.text.trim();
                    if (trimmed.isEmpty) {
                      setSheetState(() => errorText = 'Enter a list name');
                      return;
                    }
                    if (existing == null) {
                      final created = controller.createCustomChatList(
                        name: trimmed,
                        memberKeys: selectedKeys.toList(),
                        colorValue: selectedColor,
                      );
                      Navigator.of(ctx).pop(created);
                    } else {
                      controller.updateCustomChatList(
                        existing.id,
                        name: trimmed,
                        memberKeys: selectedKeys.toList(),
                        colorValue: selectedColor,
                      );
                      Navigator.of(ctx).pop(
                        existing.copyWith(
                          name: trimmed,
                          memberKeys: selectedKeys.toList(),
                          colorValue: selectedColor,
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.check_rounded),
                  label: Text(existing == null ? 'Create List' : 'Save Changes'),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
  nameCtrl.dispose();
  return result;
}

Future<void> showManageChatListsSheet(
  BuildContext context,
  AppController controller, {
  required String chatKey,
  required String chatName,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
        child: Obx(() {
          final scheme = Theme.of(ctx).colorScheme;
          final lists = controller.customChatLists;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Add $chatName to lists',
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 8),
              if (lists.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    'No custom lists yet. Create one to organize your chats.',
                    textAlign: TextAlign.center,
                    style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: lists.length,
                    itemBuilder: (_, i) {
                      final list = lists[i];
                      final checked =
                          controller.isChatInList(list.id, chatKey);
                      return CheckboxListTile(
                        dense: true,
                        value: checked,
                        onChanged: (_) =>
                            controller.toggleChatInList(list.id, chatKey),
                        secondary: Container(
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            color: Color(list.colorValue),
                            shape: BoxShape.circle,
                          ),
                        ),
                        title: Text(
                          list.name,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          '${list.memberKeys.length} chat(s)',
                          style: Theme.of(ctx).textTheme.labelSmall,
                        ),
                      );
                    },
                  ),
                ),
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  showCreateOrEditCustomListSheet(
                    context,
                    controller,
                    preselectKey: chatKey,
                  );
                },
                icon: const Icon(Icons.add_rounded),
                label: const Text('New custom list'),
              ),
            ],
          );
        }),
      ),
    ),
  );
}
