import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

import 'screens/nearby_screen.dart';
import 'screens/send_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/transfers_screen.dart';
import 'state/app_controller.dart';
import 'widgets/connect_sheet.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BeamDropApp());
}

class BeamDropApp extends StatelessWidget {
  const BeamDropApp({super.key, this.controller});

  final AppController? controller;

  ThemeData _buildTheme(Brightness brightness) {
    const seed = Color(0xFF0E7490);
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      secondary: const Color(0xFF4F46E5),
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: scheme.surface,
        titleTextStyle: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.4,
          color: scheme.onSurface,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        indicatorColor: scheme.primaryContainer,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          return TextStyle(
            fontSize: 12,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
          );
        }),
      ),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final appController = controller != null
        ? (Get.isRegistered<AppController>()
            ? Get.find<AppController>()
            : Get.put<AppController>(controller!, permanent: true))
        : (Get.isRegistered<AppController>()
            ? Get.find<AppController>()
            : Get.put<AppController>(AppController(), permanent: true));

    return Obx(
      () => MaterialApp(
        title: 'BeamDrop',
        navigatorKey: Get.key,
        debugShowCheckedModeBanner: false,
        themeMode: appController.themeMode.value,
        theme: _buildTheme(Brightness.light),
        darkTheme: _buildTheme(Brightness.dark),
        home: const HomeShell(),
      ),
    );
  }
}

class HomeShell extends GetView<AppController> {
  const HomeShell({super.key});

  @override
  Widget build(BuildContext context) {
    const titles = ['BeamDrop', 'Send Files & Apps', 'Transfers', 'Settings'];

    return Scaffold(
      appBar: AppBar(
        title: Obx(() {
          final tab = controller.currentTabIndex.value;
          return Row(
            children: [
              if (tab == 0) ...[
                Icon(
                  Icons.bolt_rounded,
                  color: Theme.of(context).colorScheme.primary,
                  size: 26,
                ),
                const SizedBox(width: 6),
              ],
              Text(titles[tab]),
            ],
          );
        }),
        actions: [
          Obx(
            () => controller.currentTabIndex.value == 0
                ? IconButton(
                    tooltip: 'Receive info',
                    onPressed: () => showDeviceReceiveSheet(context, controller),
                    icon: const Icon(Icons.info_outline_rounded),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
      body: Obx(
        () => IndexedStack(
          index: controller.currentTabIndex.value,
          children: const [
            NearbyScreen(),
            SendScreen(),
            TransfersScreen(),
            SettingsScreen(),
          ],
        ),
      ),
      bottomNavigationBar: Obx(
        () => NavigationBar(
          selectedIndex: controller.currentTabIndex.value,
          onDestinationSelected: controller.setTab,
          destinations: [
            NavigationDestination(
              icon: Badge(
                isLabelVisible: controller.peers.isNotEmpty,
                label: Text('${controller.peers.length}'),
                child: const Icon(Icons.radar_rounded),
              ),
              label: 'Nearby',
            ),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: controller.stagedItems.isNotEmpty,
                label: Text('${controller.stagedItems.length}'),
                child: const Icon(Icons.send_rounded),
              ),
              label: 'Send',
            ),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: controller.activeTransferCount > 0,
                label: Text('${controller.activeTransferCount}'),
                child: const Icon(Icons.swap_vert_rounded),
              ),
              label: 'Transfers',
            ),
            const NavigationDestination(
              icon: Icon(Icons.tune_rounded),
              label: 'Settings',
            ),
          ],
        ),
      ),
    );
  }
}
