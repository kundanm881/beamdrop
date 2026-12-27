import 'package:beamdrop/main.dart';
import 'package:beamdrop/models/models.dart';
import 'package:beamdrop/utils/formatters.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Formatters & validators', () {
    test('formatBytes formats byte sizes cleanly', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(512), '512 B');
      expect(formatBytes(1024), '1.0 KB');
      expect(formatBytes(5 * 1024 * 1024), '5.0 MB');
      expect(formatBytes(250 * 1024 * 1024), '250 MB');
      expect(formatBytes(2 * 1024 * 1024 * 1024), '2.0 GB');
    });

    test('formatSpeed and formatEta produce expected labels', () {
      expect(formatSpeed(0), '0 B/s');
      expect(formatSpeed(10 * 1024 * 1024), '10.0 MB/s');
      expect(formatEta(0), '');
      expect(formatEta(45), '45s left');
      expect(formatEta(125), '2m 5s left');
    });

    test('isValidIpv4 validates addresses accurately', () {
      expect(isValidIpv4('192.168.1.42'), isTrue);
      expect(isValidIpv4('10.0.0.1'), isTrue);
      expect(isValidIpv4('255.255.255.255'), isTrue);
      expect(isValidIpv4('256.1.1.1'), isFalse);
      expect(isValidIpv4('192.168.1'), isFalse);
      expect(isValidIpv4('not-an-ip'), isFalse);
    });

    test('isInstallableApk detects single APKs vs split bundles', () {
      expect(
        isInstallableApk('app', 'application/vnd.android.package-archive', 'demo.apk'),
        isTrue,
      );
      expect(
        isInstallableApk('app', 'application/zip', 'demo.apks'),
        isFalse,
      );
      expect(
        isInstallableApk('file', 'application/pdf', 'guide.pdf'),
        isFalse,
      );
    });
  });

  group('Models serialization', () {
    test('InstalledApp converts cleanly to ShareItem map', () {
      const app = InstalledApp(
        packageName: 'com.example.notes',
        name: 'Notes',
        shareFileName: 'Notes_2.1.apk',
        versionName: '2.1',
        versionCode: 21,
        size: 123456,
        baseSize: 123456,
        sourceDir: '/data/app/notes/base.apk',
        splitCount: 0,
        isSplitApk: false,
        isSystem: false,
        lastUpdateTime: 1000,
      );
      final item = app.toShareItem();
      final map = item.toMap();
      expect(item.kind, 'app');
      expect(map['packageName'], 'com.example.notes');
      expect(map['name'], 'Notes_2.1.apk');
      expect(map['size'], 123456);
      expect(map['isSplitApk'], isFalse);
    });

    test('PeerDevice checks direct send readiness', () {
      final lan = PeerDevice.fromMap({
        'id': 'p1',
        'name': 'Pixel',
        'ip': '192.168.1.10',
        'port': 45454,
        'transport': 'lan',
      });
      final p2pPending = PeerDevice.fromMap({
        'id': 'p2',
        'name': 'Galaxy',
        'ip': '',
        'port': 45454,
        'transport': 'wifi_direct',
      });
      expect(lan.canSendDirectly, isTrue);
      expect(p2pPending.canSendDirectly, isFalse);
    });
  });

  group('BeamDropApp widget smoke test', () {
    const methodChannel = MethodChannel('com.beamdrop.share/native');
    const eventChannel = MethodChannel('com.beamdrop.share/events');

    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (call) async {
        switch (call.method) {
          case 'getDeviceInfo':
            return {
              'id': 'test-device',
              'name': 'Test Phone',
              'port': 45454,
              'primaryIp': '192.168.1.20',
              'addresses': [
                {'ip': '192.168.1.20', 'interface': 'wlan0', 'kind': 'wifi'},
              ],
              'connectionUri': 'beamdrop://connect?ip=192.168.1.20&port=45454',
              'autoAccept': false,
              'model': 'TestModel',
              'manufacturer': 'Google',
              'androidVersion': '15',
              'sdkInt': 35,
              'wifiDirect': {
                'supported': true,
                'enabled': true,
                'connected': false,
                'isGroupOwner': false,
              },
            };
          case 'getPermissions':
          case 'requestPermissions':
            return {
              'nearbyDevices': true,
              'storage': true,
              'notifications': true,
              'installPackages': true,
              'sdkInt': 35,
              'allCoreGranted': true,
            };
          case 'getPeers':
          case 'getHistory':
          case 'getInstalledApps':
          case 'consumePendingSharedItems':
            return <dynamic>[];
          case 'getWifiDirectState':
            return {
              'supported': true,
              'enabled': true,
              'connected': false,
              'isGroupOwner': false,
            };
          default:
            return true;
        }
      });

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(eventChannel, (call) async => null);
    });

    tearDown(() {
      Get.reset();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(eventChannel, null);
    });

    testWidgets('renders 4 navigation tabs and switches screens',
        (WidgetTester tester) async {
      await tester.pumpWidget(const BeamDropApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('BeamDrop'), findsOneWidget);
      expect(find.text('Nearby'), findsOneWidget);
      expect(find.text('Send'), findsOneWidget);
      expect(find.text('Transfers'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);

      await tester.tap(find.text('Send'));
      await tester.pump();
      expect(find.text('Send Files & Apps'), findsOneWidget);

      await tester.tap(find.text('Settings'));
      await tester.pump();
      expect(find.text('Device & Receiving'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Kotlin Connection Engine'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Kotlin Connection Engine'), findsOneWidget);
    });
  });
}
