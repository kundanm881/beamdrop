import 'package:beamdrop/main.dart';
import 'package:beamdrop/models/models.dart';
import 'package:beamdrop/state/app_controller.dart';
import 'package:beamdrop/utils/formatters.dart';
import 'package:beamdrop/widgets/radar_widget.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel('com.beamdrop.share/native');

  Map<String, dynamic> mockDeviceInfo({
    String id = 'BD-A1B2-C3D4-E5F6',
    String name = 'Test Phone',
  }) =>
      {
        'id': id,
        'name': name,
        'profileBio': '',
        'profileAvatar': 'person',
        'profileColor': 0xFF0E7490,
        'port': 45454,
        'primaryIp': '192.168.1.10',
        'addresses': const [
          {'ip': '192.168.1.10', 'interface': 'wlan0', 'kind': 'wifi'},
        ],
        'connectionUri':
            'beamdrop://connect?ip=192.168.1.10&port=45454&name=Test+Phone&id=$id',
        'backgroundEnabled': true,
        'backgroundServiceRunning': true,
        'themeMode': 'system',
        'includeSystemApps': false,
        'model': 'Pixel',
        'manufacturer': 'Google',
        'androidVersion': '15',
        'sdkInt': 35,
        'wifiDirect': const {
          'supported': true,
          'enabled': true,
          'connected': false,
          'isGroupOwner': false,
        },
      };

  void installDefaultMockHandlers({
    Future<Object?>? Function(MethodCall call)? override,
  }) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (call) async {
      if (override != null) {
        final res = await override(call);
        if (res != null) return res;
      }
      switch (call.method) {
        case 'getDeviceInfo':
          return mockDeviceInfo();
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
          return <Map<String, dynamic>>[];
        case 'getHistory':
          return <Map<String, dynamic>>[];
        case 'getWifiDirectState':
          return {
            'supported': true,
            'enabled': true,
            'connected': false,
            'isGroupOwner': false,
          };
        case 'consumePendingSharedItems':
        case 'consumePendingChatMessages':
          return <dynamic>[];
        case 'consumePendingOpenChat':
          return null;
        case 'getStoredChats':
          return {'messages': <dynamic>[], 'unread': <String, int>{}, 'peers': <dynamic>[]};
        case 'getInstalledApps':
          return <dynamic>[];
        default:
          return true;
      }
    });
  }

  setUp(() {
    Get.reset();
    installDefaultMockHandlers();
  });

  tearDown(() {
    Get.reset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, null);
  });

  group('Formatters & validators', () {
    test('formatBytes, formatSpeed, and formatEta format cleanly', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(1024), '1.0 KB');
      expect(formatBytes(5 * 1024 * 1024), '5.0 MB');
      expect(formatSpeed(0), '0 B/s');
      expect(formatSpeed(10 * 1024 * 1024), '10.0 MB/s');
      expect(formatEta(0), '');
      expect(formatEta(45), '45s left');
      expect(formatEta(125), '2m 5s left');
    });

    test('isValidIpv4 and isInstallableApk validate accurately', () {
      expect(isValidIpv4('192.168.1.42'), isTrue);
      expect(isValidIpv4('256.1.1.1'), isFalse);
      expect(
        isInstallableApk('app', 'application/vnd.android.package-archive', 'a.apk'),
        isTrue,
      );
      expect(isInstallableApk('app', 'application/zip', 'a.apks'), isFalse);
    });

    test('parseConnectionCode parses BeamDrop QR URI with fixed device ID', () {
      final parsed = parseConnectionCode(
        'beamdrop://connect?ip=192.168.1.42&port=45455&name=Pixel+9&id=BD-1234-5678-ABCD',
      );
      expect(parsed, isNotNull);
      expect(parsed!.ip, '192.168.1.42');
      expect(parsed.port, 45455);
      expect(parsed.name, 'Pixel 9');
      expect(parsed.id, 'BD-1234-5678-ABCD');
      expect(parsed.hasIp, isTrue);

      final internetOnly = parseConnectionCode(
        'beamdrop://connect?id=bd12345678abcd&name=Remote+Phone&port=45454',
      );
      expect(internetOnly, isNotNull);
      expect(internetOnly!.hasIp, isFalse);
      expect(internetOnly.id, 'BD-1234-5678-ABCD');

      final rawId = parseConnectionCode('bd 5e27 402e d11a');
      expect(rawId, isNotNull);
      expect(rawId!.id, 'BD-5E27-402E-D11A');
      expect(normalizeDeviceId('5e27402ed11a'), 'BD-5E27-402E-D11A');
      expect(isValidDeviceId('BD-5E27-402E-D11A'), isTrue);
      expect(isValidDeviceId('BD-INVALID'), isFalse);

      expect(parseConnectionCode('https://example.com'), isNull);
    });
  });

  group('Models serialization', () {
    test('PeerDevice preserves fixed device ID and direct send readiness', () {
      final peer = PeerDevice.fromMap({
        'id': 'BD-1111-2222-3333',
        'name': 'Pixel 9',
        'ip': '192.168.1.42',
        'port': 45454,
        'transport': 'lan',
        'status': 'connected',
      });
      expect(peer.id, 'BD-1111-2222-3333');
      expect(peer.canSendDirectly, isTrue);
    });

    test('ChatMessage & CallEventMeta round-trip cleanly for SQLite', () {
      const event = CallEventMeta(
        callId: 'call_42',
        isVideo: true,
        direction: 'outgoing',
        outcome: 'answered',
        durationSeconds: 134,
      );
      expect(event.formattedDuration, '02:14');
      expect(event.summaryLabel, 'Video call · 02:14');

      final msg = ChatMessage(
        id: 'call_msg_1',
        peerId: 'BD-AAAA-BBBB-CCCC',
        peerIp: '192.168.1.42',
        peerName: 'Pixel 9',
        peerPort: 45454,
        text: event.summaryLabel,
        direction: 'sent',
        timestampMs: 1700000099000,
        status: 'received',
        messageType: 'call',
        callMeta: event,
      );
      final restored = ChatMessage.fromMap(msg.toMap());
      expect(restored.peerId, 'BD-AAAA-BBBB-CCCC');
      expect(restored.isCallEvent, isTrue);
      expect(restored.callMeta!.durationSeconds, 134);
    });
  });

  group('BeamDropApp UI smoke tests', () {
    testWidgets('renders 3 tabs, defaults to Chats, and shows fixed Device ID in Settings',
        (tester) async {
      final controller = AppController();
      await tester.pumpWidget(BeamDropApp(controller: controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Chats'), findsWidgets);
      expect(find.text('Nearby'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();

      expect(find.text('Permanent Device ID'), findsOneWidget);
      expect(find.text('BD-A1B2-C3D4-E5F6'), findsOneWidget);
      expect(find.text('Connect over Internet'), findsNothing);
    });

    testWidgets('QR sheet displays fixed Device ID and Scan button',
        (tester) async {
      final controller = AppController();
      await tester.pumpWidget(BeamDropApp(controller: controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(find.byTooltip('QR Connect'));
      await tester.pumpAndSettle();

      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.textContaining('BD-A1B2-C3D4-E5F6'), findsOneWidget);
      expect(find.text('Scan QR'), findsOneWidget);
    });

    testWidgets('radar center icon aligns with radar center and scan is off by default',
        (tester) async {
      final controller = AppController();
      await tester.pumpWidget(BeamDropApp(controller: controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(controller.lanDiscovering.value, isFalse);
      expect(controller.p2pDiscovering.value, isFalse);

      await tester.tap(find.text('Nearby'));
      await tester.pumpAndSettle();

      final radarRect = tester.getRect(find.byType(RadarWidget));
      final iconRect = tester.getRect(
        find.descendant(
          of: find.byType(RadarWidget),
          matching: find.byIcon(Icons.radar_rounded),
        ),
      );
      expect((radarRect.center.dx - iconRect.center.dx).abs(), lessThan(2.0));
      expect((radarRect.center.dy - iconRect.center.dy).abs(), lessThan(2.0));
    });

    testWidgets('opens local chat, sends message, shows call buttons and call bubble',
        (tester) async {
      installDefaultMockHandlers(
        override: (call) async {
          if (call.method == 'sendChatMessage') {
            return {
              'ok': true,
              'peerId': 'BD-1111-2222-3333',
              'status': 'received',
            };
          }
          return null;
        },
      );

      final controller = AppController();
      await tester.pumpWidget(BeamDropApp(controller: controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      const peer = PeerDevice(
        id: 'BD-1111-2222-3333',
        name: 'Pixel 9',
        ip: '192.168.1.42',
        port: 45454,
        transport: 'lan',
        status: 'connected',
      );
      controller.peers.add(peer);
      controller.knownPeersById[peer.id] = peer;
      controller.chatMessagesByPeer[peer.id] = [
        const ChatMessage(
          id: 'call_ev_1',
          peerId: 'BD-1111-2222-3333',
          peerIp: '192.168.1.42',
          peerName: 'Pixel 9',
          peerPort: 45454,
          text: 'Voice call · 01:05',
          direction: 'sent',
          timestampMs: 1700000015000,
          status: 'received',
          messageType: 'call',
          callMeta: CallEventMeta(
            callId: 'c1',
            isVideo: false,
            direction: 'outgoing',
            outcome: 'answered',
            durationSeconds: 65,
          ),
        ),
      ];
      await tester.pump();

      await tester.tap(find.text('Pixel 9'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Voice call'), findsOneWidget);
      expect(find.byTooltip('Video call'), findsOneWidget);
      expect(find.text('Voice call'), findsOneWidget);
      expect(find.textContaining('01:05'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Hello locally!');
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();

      expect(find.text('Hello locally!'), findsOneWidget);
    });
  });
}
