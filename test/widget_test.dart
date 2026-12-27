import 'package:beamdrop/main.dart';
import 'package:beamdrop/models/models.dart';
import 'package:beamdrop/services/internet_p2p_service.dart';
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

    test('parseConnectionCode parses BeamDrop URIs and IP strings', () {
      final fromUri = parseConnectionCode(
        'beamdrop://connect?ip=192.168.1.42&port=45455&name=Pixel+9&id=abc-123',
      );
      expect(fromUri, isNotNull);
      expect(fromUri!.ip, '192.168.1.42');
      expect(fromUri.port, 45455);
      expect(fromUri.name, 'Pixel 9');
      expect(fromUri.id, 'abc-123');

      final fromHostPort = parseConnectionCode('192.168.1.42:50000');
      expect(fromHostPort, isNotNull);
      expect(fromHostPort!.ip, '192.168.1.42');
      expect(fromHostPort.port, 50000);
      expect(fromHostPort.name, '192.168.1.42');

      final fromIp = parseConnectionCode('10.0.0.8');
      expect(fromIp, isNotNull);
      expect(fromIp!.ip, '10.0.0.8');
      expect(fromIp.port, 45454);

      expect(parseConnectionCode(''), isNull);
      expect(parseConnectionCode('https://example.com'), isNull);
      expect(
        parseConnectionCode('beamdrop://connect?ip=0.0.0.0&port=45454'),
        isNull,
      );
      expect(parseConnectionCode('192.168.1.42:99999'), isNull);
    });

    test('serverless WebRTC compact BD2 codes round-trip cleanly', () {
      expect(normalizePairCode(' ab-12 cd '), 'AB12CD');
      expect(isValidPairCode('AB12CD'), isTrue);
      expect(isValidPairCode('ab'), isFalse);
      expect(transportLabel('internet'), 'Internet (WebRTC)');

      const realisticSdp =
          'v=0\r\n'
          'o=- 4123456789012345 2 IN IP4 127.0.0.1\r\n'
          's=-\r\n'
          't=0 0\r\n'
          'a=group:BUNDLE 0\r\n'
          'a=extmap-allow-mixed\r\n'
          'a=msid-semantic: WMS\r\n'
          'm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n'
          'c=IN IP4 0.0.0.0\r\n'
          'a=ice-ufrag:Ab12\r\n'
          'a=ice-pwd:0123456789abcdefghijklmn\r\n'
          'a=ice-options:trickle\r\n'
          'a=fingerprint:sha-256 01:23:45:67:89:AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89:AB:CD:EF\r\n'
          'a=setup:actpass\r\n'
          'a=mid:0\r\n'
          'a=sctp-port:5000\r\n'
          'a=max-message-size:262144\r\n'
          'a=candidate:1 1 udp 2122260223 192.168.1.42 54321 typ host\r\n'
          'a=candidate:2 1 udp 1686052607 203.0.113.5 54321 typ srflx raddr 192.168.1.42 rport 54321\r\n';

      const offer = WebRtcSignalPacket(
        kind: 'offer',
        code: 'AB12CD',
        name: 'Pixel 9',
        sdp: realisticSdp,
        type: 'offer',
      );
      final encodedOffer = offer.encode();
      expect(encodedOffer.startsWith('BD2O:'), isTrue);
      expect(encodedOffer.length, lessThan(160));
      expect(isWebRtcInviteCode(encodedOffer), isTrue);

      final decodedOffer = WebRtcSignalPacket.decode(encodedOffer);
      expect(decodedOffer, isNotNull);
      expect(decodedOffer!.kind, 'offer');
      expect(decodedOffer.code, 'AB12CD');
      expect(decodedOffer.name, 'Pixel 9');
      expect(decodedOffer.sdp, contains('a=ice-ufrag:Ab12'));
      expect(decodedOffer.sdp, contains('a=ice-pwd:0123456789abcdefghijklmn'));
      expect(decodedOffer.sdp, contains('203.0.113.5 54321 typ srflx'));
      expect(decodedOffer.sdp, contains('192.168.1.42 54321 typ host'));

      const answer = WebRtcSignalPacket(
        kind: 'answer',
        code: 'XY98ZW',
        name: 'Galaxy',
        sdp: realisticSdp,
        type: 'answer',
      );
      final encodedAnswer = answer.encode();
      expect(encodedAnswer.startsWith('BD2A:'), isTrue);
      expect(encodedAnswer.length, lessThan(160));
      expect(isWebRtcAnswerCode(encodedAnswer), isTrue);

      final decodedAnswer = WebRtcSignalPacket.decode(encodedAnswer);
      expect(decodedAnswer, isNotNull);
      expect(decodedAnswer!.kind, 'answer');
      expect(decodedAnswer.code, 'XY98ZW');
      expect(decodedAnswer.sdp, contains('a=setup:active'));

      expect(WebRtcSignalPacket.decode('invalid'), isNull);
    });

    test('numeric 7-10 digit connect codes and hashed topics work', () {
      expect(normalizeNumericCode('4829 1730'), '48291730');
      expect(isValidNumericConnectCode('1234567'), isTrue);
      expect(isValidNumericConnectCode('4829 1730'), isTrue);
      expect(isValidNumericConnectCode('1234567890'), isTrue);
      expect(isValidNumericConnectCode('123456'), isFalse);
      expect(isValidNumericConnectCode('12345678901'), isFalse);
      expect(formatNumericCode('48291730'), '4829 1730');

      final generated = InternetP2PService.generateNumericCode();
      expect(generated.length, 8);
      expect(isValidNumericConnectCode(generated), isTrue);

      final offerTopic = InternetP2PService.topicForCode('4829 1730', 'offer');
      final answerTopic = InternetP2PService.topicForCode('48291730', 'answer');
      expect(offerTopic, startsWith('bd-'));
      expect(answerTopic, startsWith('bd-'));
      expect(offerTopic, isNot(equals(answerTopic)));
      expect(
        offerTopic,
        equals(InternetP2PService.topicForCode('48291730', 'offer')),
      );
      expect(InternetP2PService.reconnectBackoffSeconds(0), 4);
      expect(InternetP2PService.reconnectBackoffSeconds(1), 8);
      expect(InternetP2PService.reconnectBackoffSeconds(2), 15);
      expect(InternetP2PService.reconnectBackoffSeconds(5), 30);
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

    test('ChatMessage parses maps and updates status via copyWith', () {
      final msg = ChatMessage.fromMap({
        'id': 'm1',
        'peerIp': '192.168.1.10',
        'peerName': 'Pixel',
        'peerPort': 45454,
        'text': 'Hello!',
        'direction': 'sent',
        'timestampMs': 1700000000000,
        'status': 'sending',
      });
      expect(msg.isSent, isTrue);
      expect(msg.status, 'sending');
      final sent = msg.copyWith(status: 'sent');
      expect(sent.status, 'sent');
      expect(sent.text, 'Hello!');
    });

    test('NetworkState and PairedPeer serialize cleanly', () {
      final offline = NetworkState.fromMap({
        'hasNetwork': false,
        'hasInternet': false,
        'hasWifi': false,
        'hasCellular': false,
        'validated': false,
        'localIp': '0.0.0.0',
        'transport': 'none',
        'signature': 'none|0.0.0.0|false|false',
      });
      expect(offline.isOffline, isTrue);
      expect(offline.bannerMessage, contains('No network'));

      final localOnly = NetworkState.fromMap({
        'hasNetwork': true,
        'hasInternet': false,
        'hasWifi': true,
        'hasCellular': false,
        'validated': false,
        'localIp': '192.168.1.10',
        'transport': 'wifi',
        'signature': 'wifi|192.168.1.10|false|false',
      });
      expect(localOnly.isLocalOnly, isTrue);
      expect(localOnly.bannerMessage, contains('Local Wi-Fi'));

      final paired = PairedPeer.fromMap({
        'key': 'webrtc:12345678',
        'name': 'Pixel',
        'deviceId': 'dev-1',
        'localIp': '192.168.1.25',
        'localPort': 45454,
        'internetCode': '12345678',
        'activeRoute': 'local',
        'isHost': true,
        'lastSeenMs': 1000,
      });
      expect(paired.hasLocalEndpoint, isTrue);
      expect(paired.hasInternetEndpoint, isTrue);
      expect(paired.toMap()['activeRoute'], 'local');
    });

    test('WebRtcSignalPacket exact format preserves local endpoint metadata', () {
      const offer = WebRtcSignalPacket(
        kind: 'offer',
        code: '12345678',
        name: 'Host Phone',
        sdp: 'v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n',
        type: 'offer',
        deviceId: 'host-uuid-1',
        localIp: '192.168.1.44',
        localPort: 45454,
        internetCode: '12345678',
      );
      final encoded = offer.encodeExact();
      final decoded = WebRtcSignalPacket.decode(encoded);
      expect(decoded, isNotNull);
      expect(decoded!.deviceId, 'host-uuid-1');
      expect(decoded.localIp, '192.168.1.44');
      expect(decoded.localPort, 45454);
      expect(decoded.internetCode, '12345678');
    });

    test('ChatMessage and GroupChat toMap round-trip for SQLite storage', () {
      const member = GroupMember(ip: 'webrtc:12345678', name: 'Peer A', port: 0);
      const group = GroupChat(
        id: 'grp_1',
        name: 'Team',
        members: [member],
        createdAtMs: 1700000000000,
      );
      final restoredGroup = GroupChat.fromMap(group.toMap());
      expect(restoredGroup.id, 'grp_1');
      expect(restoredGroup.name, 'Team');
      expect(restoredGroup.members.single.ip, 'webrtc:12345678');

      const msg = ChatMessage(
        id: 'msg_1',
        peerIp: 'webrtc:12345678',
        peerName: 'Peer A',
        peerPort: 0,
        text: 'Stored locally',
        direction: 'sent',
        timestampMs: 1700000001000,
        status: 'read',
        groupId: 'grp_1',
        groupName: 'Team',
        groupMembers: [member],
      );
      final restoredMsg = ChatMessage.fromMap(msg.toMap());
      expect(restoredMsg.id, 'msg_1');
      expect(restoredMsg.text, 'Stored locally');
      expect(restoredMsg.status, 'read');
      expect(restoredMsg.groupId, 'grp_1');
      expect(restoredMsg.groupMembers.single.name, 'Peer A');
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
          case 'getNetworkState':
            return {
              'hasNetwork': true,
              'hasInternet': true,
              'hasWifi': true,
              'hasCellular': false,
              'validated': true,
              'localIp': '192.168.1.20',
              'transport': 'wifi',
              'signature': 'wifi|192.168.1.20|true|true',
            };
          case 'getPairedPeers':
            return '[]';
          case 'getStoredChats':
            return {'messages': <dynamic>[], 'groups': <dynamic>[], 'unread': <String, int>{}};
          case 'probeTcpPeer':
            return false;
          case 'sendPeerInfo':
            return {'ok': false, 'peer': null};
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

    testWidgets('renders 3 navigation tabs and switches screens',
        (WidgetTester tester) async {
      await tester.pumpWidget(const BeamDropApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Opens on Chats tab by default
      expect(find.text('No chats yet'), findsOneWidget);
      expect(find.byTooltip('New group chat'), findsOneWidget);
      expect(find.text('Nearby'), findsOneWidget);
      expect(find.text('Chats'), findsNWidgets(2));
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Send'), findsNothing);
      expect(find.text('Transfers'), findsNothing);
      expect(find.byType(SegmentedButton<String>), findsNothing);

      await tester.tap(find.text('Nearby'));
      await tester.pump();
      expect(find.text('BeamDrop'), findsOneWidget);

      await tester.tap(find.text('Settings'));
      await tester.pump();
      expect(find.text('Device & Receiving'), findsOneWidget);
      expect(find.text('Run in background'), findsOneWidget);
      expect(find.text('Internet P2P (No Server)'), findsOneWidget);
      expect(find.text('Connect over Internet'), findsOneWidget);
      expect(find.text('Signaling Server URL'), findsNothing);
      expect(find.text('Edit'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Kotlin Connection Engine'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Kotlin Connection Engine'), findsOneWidget);
    });

    testWidgets('tapping QR icon shows connection QR code and scan button',
        (WidgetTester tester) async {
      await tester.pumpWidget(const BeamDropApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(find.text('Nearby'));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.qr_code_2_rounded));
      await tester.pumpAndSettle();

      expect(find.text('Connect via QR'), findsOneWidget);
      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.text('192.168.1.20:45454'), findsOneWidget);
      expect(find.text('Scan QR to Connect'), findsOneWidget);
    });

    testWidgets('radar center icon aligns with radar center',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RadarWidget(
              deviceName: 'My Android Phone',
              peers: const [],
              isScanning: false,
              onPeerTap: (_) {},
            ),
          ),
        ),
      );

      final radarCenter = tester.getCenter(find.byType(RadarWidget));
      final iconCenter = tester.getCenter(find.byIcon(Icons.radar_rounded));
      expect(iconCenter.dx, closeTo(radarCenter.dx, 0.5));
      expect(iconCenter.dy, closeTo(radarCenter.dy, 0.5));
    });

    testWidgets('radar discovery is off by default until user taps scan',
        (WidgetTester tester) async {
      var startDiscoveryCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (call) async {
        switch (call.method) {
          case 'startDiscovery':
            startDiscoveryCalls++;
            return true;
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
          case 'consumePendingChatMessages':
            return <dynamic>[];
          case 'consumePendingOpenChat':
            return null;
          case 'getWifiDirectState':
            return {
              'supported': true,
              'enabled': true,
              'connected': false,
              'isGroupOwner': false,
            };
          case 'getNetworkState':
            return {
              'hasNetwork': true,
              'hasInternet': true,
              'hasWifi': true,
              'hasCellular': false,
              'validated': true,
              'localIp': '192.168.1.20',
              'transport': 'wifi',
              'signature': 'wifi|192.168.1.20|true|true',
            };
          case 'getPairedPeers':
            return '[]';
          case 'getStoredChats':
            return {'messages': <dynamic>[], 'groups': <dynamic>[], 'unread': <String, int>{}};
          case 'probeTcpPeer':
            return false;
          case 'sendPeerInfo':
            return {'ok': false, 'peer': null};
          default:
            return true;
        }
      });

      await tester.pumpWidget(const BeamDropApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(startDiscoveryCalls, 0);
      await tester.tap(find.text('Nearby'));
      await tester.pump();
      await tester.tap(find.byTooltip('Scan for new devices'));
      await tester.pump();
      expect(startDiscoveryCalls, 1);
    });

    testWidgets('opens chat from peer card and sends a message',
        (WidgetTester tester) async {
      final sentCalls = <Map<dynamic, dynamic>>[];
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
            return [
              {
                'id': 'p1',
                'name': 'Pixel 9',
                'ip': '192.168.1.42',
                'port': 45454,
                'transport': 'lan',
                'status': 'connected',
              },
            ];
          case 'sendChatMessage':
            sentCalls.add(Map<dynamic, dynamic>.from(call.arguments as Map));
            return {'ok': true, 'status': 'received', 'error': null};
          case 'sendChatRead':
          case 'sendChatTyping':
          case 'setActiveChatPeer':
            return true;
          case 'consumePendingOpenChat':
            return null;
          case 'consumePendingChatMessages':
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
          case 'getNetworkState':
            return {
              'hasNetwork': true,
              'hasInternet': true,
              'hasWifi': true,
              'hasCellular': false,
              'validated': true,
              'localIp': '192.168.1.20',
              'transport': 'wifi',
              'signature': 'wifi|192.168.1.20|true|true',
            };
          case 'getPairedPeers':
            return '[]';
          case 'getStoredChats':
            return {'messages': <dynamic>[], 'groups': <dynamic>[], 'unread': <String, int>{}};
          case 'probeTcpPeer':
            return false;
          case 'sendPeerInfo':
            return {'ok': false, 'peer': null};
          default:
            return true;
        }
      });

      await tester.pumpWidget(const BeamDropApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(find.text('Nearby'));
      await tester.pump();
      await tester.scrollUntilVisible(
        find.text('Chat'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();

      expect(find.text('Chat'), findsOneWidget);
      await tester.tap(find.text('Chat'));
      await tester.pumpAndSettle();

      expect(find.text('Start chatting with Pixel 9'), findsOneWidget);
      expect(find.byTooltip('Attach files or apps'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Hey there!');
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();

      expect(find.text('Hey there!'), findsOneWidget);
      expect(find.byIcon(Icons.done_all_rounded), findsOneWidget);
      expect(find.textContaining('Received'), findsOneWidget);
      expect(sentCalls, hasLength(1));
      expect(sentCalls.first['targetIp'], '192.168.1.42');
      expect(sentCalls.first['text'], 'Hey there!');
    });

    testWidgets('shows read receipt and typing indicator in chat',
        (WidgetTester tester) async {
      final controller = AppController();
      await tester.pumpWidget(BeamDropApp(controller: controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      const peer = PeerDevice(
        id: 'p1',
        name: 'Pixel 9',
        ip: '192.168.1.42',
        port: 45454,
        transport: 'lan',
        status: 'connected',
      );
      controller.peers.add(peer);
      controller.chatMessagesByPeer[peer.ip] = [
        const ChatMessage(
          id: 'm1',
          peerIp: '192.168.1.42',
          peerName: 'Pixel 9',
          peerPort: 45454,
          text: 'Did you get this?',
          direction: 'sent',
          timestampMs: 1700000000000,
          status: 'read',
        ),
      ];
      controller.typingByPeer[peer.ip] = true;

      await tester.tap(find.text('Nearby'));
      await tester.pump();
      await tester.scrollUntilVisible(
        find.text('Chat'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      await tester.tap(find.text('Chat'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.textContaining('Read'), findsOneWidget);
      expect(find.text('typing...'), findsOneWidget);
      expect(find.text('Pixel 9 is typing...'), findsOneWidget);
      controller.typingByPeer[peer.ip] = false;
      await tester.pump();
    });

    testWidgets('shows file and APK bubbles inline in chat and attach grid',
        (WidgetTester tester) async {
      final controller = AppController();
      await tester.pumpWidget(BeamDropApp(controller: controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      const peer = PeerDevice(
        id: 'p1',
        name: 'Pixel 9',
        ip: '192.168.1.42',
        port: 45454,
        transport: 'lan',
        status: 'connected',
      );
      controller.peers.add(peer);
      controller.history.add(
        const TransferRecord(
          id: 'r1',
          batchId: 'b1',
          direction: 'received',
          peerName: 'Pixel 9',
          peerIp: '192.168.1.42',
          itemName: 'Notes_2.1.apk',
          kind: 'app',
          size: 4 * 1024 * 1024,
          mimeType: 'application/vnd.android.package-archive',
          savedPath: '/storage/emulated/0/Download/BeamDrop/Notes_2.1.apk',
          status: 'completed',
          sha256: 'abc',
          verified: true,
          timestampMs: 1700000005000,
        ),
      );

      await tester.tap(find.text('Nearby'));
      await tester.pump();
      await tester.scrollUntilVisible(
        find.text('Chat'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      await tester.tap(find.text('Chat'));
      await tester.pumpAndSettle();

      expect(find.text('Notes_2.1.apk'), findsOneWidget);
      expect(find.text('Install'), findsOneWidget);

      await tester.tap(find.byTooltip('Attach files or apps'));
      await tester.pumpAndSettle();
      expect(find.text('Document'), findsOneWidget);
      expect(find.text('Gallery'), findsOneWidget);
      expect(find.text('Audio'), findsOneWidget);
      expect(find.text('Apps'), findsOneWidget);
    });

    testWidgets('opens Edit Profile sheet in Settings and saves updates',
        (WidgetTester tester) async {
      Map<dynamic, dynamic>? savedArgs;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (call) async {
        switch (call.method) {
          case 'getDeviceInfo':
            return {
              'id': 'test-device',
              'name': 'Test Phone',
              'profileBio': 'Ready to drop',
              'profileAvatar': 'person',
              'profileColor': 0xFF0E7490,
              'port': 45454,
              'primaryIp': '192.168.1.20',
              'addresses': [
                {'ip': '192.168.1.20', 'interface': 'wlan0', 'kind': 'wifi'},
              ],
              'connectionUri': 'beamdrop://connect?ip=192.168.1.20&port=45454',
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
          case 'updateProfile':
            savedArgs = Map<dynamic, dynamic>.from(call.arguments as Map);
            return {
              'id': 'test-device',
              'name': savedArgs!['name'],
              'profileBio': savedArgs!['bio'],
              'profileAvatar': savedArgs!['avatar'],
              'profileColor': savedArgs!['color'],
              'port': 45454,
              'primaryIp': '192.168.1.20',
              'addresses': [
                {'ip': '192.168.1.20', 'interface': 'wlan0', 'kind': 'wifi'},
              ],
              'connectionUri': 'beamdrop://connect?ip=192.168.1.20&port=45454',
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
          case 'consumePendingChatMessages':
            return <dynamic>[];
          case 'consumePendingOpenChat':
            return null;
          case 'getWifiDirectState':
            return {
              'supported': true,
              'enabled': true,
              'connected': false,
              'isGroupOwner': false,
            };
          case 'getNetworkState':
            return {
              'hasNetwork': true,
              'hasInternet': true,
              'hasWifi': true,
              'hasCellular': false,
              'validated': true,
              'localIp': '192.168.1.20',
              'transport': 'wifi',
              'signature': 'wifi|192.168.1.20|true|true',
            };
          case 'getPairedPeers':
            return '[]';
          case 'getStoredChats':
            return {'messages': <dynamic>[], 'groups': <dynamic>[], 'unread': <String, int>{}};
          case 'probeTcpPeer':
            return false;
          case 'sendPeerInfo':
            return {'ok': false, 'peer': null};
          default:
            return true;
        }
      });

      await tester.pumpWidget(const BeamDropApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(find.text('Settings'));
      await tester.pump();

      expect(find.text('Test Phone'), findsOneWidget);
      expect(find.text('Ready to drop'), findsOneWidget);

      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      expect(find.text('Edit Profile'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Display name'),
        'Kundan Phone',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Status / Bio (optional)'),
        'At my desk',
      );
      await tester.tap(find.text('Save Profile'));
      await tester.pumpAndSettle();

      expect(savedArgs, isNotNull);
      expect(savedArgs!['name'], 'Kundan Phone');
      expect(savedArgs!['bio'], 'At my desk');
      expect(find.text('Kundan Phone'), findsOneWidget);
      expect(find.text('At my desk'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    });

    testWidgets('long-press chat card shows delete options and creates group',
        (WidgetTester tester) async {
      final controller = AppController();
      await tester.pumpWidget(BeamDropApp(controller: controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      controller.peers.add(
        const PeerDevice(
          id: 'p1',
          name: 'Pixel 9',
          ip: '192.168.1.42',
          port: 45454,
          transport: 'lan',
          status: 'connected',
        ),
      );
      await tester.pump();

      // Long-press conversation card in default Chats tab
      await tester.longPress(find.text('Pixel 9'));
      await tester.pumpAndSettle();
      expect(find.text('Delete chat & files'), findsOneWidget);
      expect(find.text('Remove connection'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Create group chat from Chats AppBar action
      await tester.tap(find.byTooltip('New group chat'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Group name'),
        'Team Share',
      );
      await tester.tap(find.text('Pixel 9').last);
      await tester.pump();
      await tester.tap(find.text('Create Group'));
      await tester.pumpAndSettle();
      expect(find.text('Team Share created'), findsOneWidget);
    });

    testWidgets('shows image preview bubble in chat and opens fullscreen viewer',
        (WidgetTester tester) async {
      // Valid 1x1 transparent PNG
      final pngBytes = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
      ]);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (call) async {
        switch (call.method) {
          case 'getMediaThumbnail':
            return pngBytes;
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
          case 'consumePendingChatMessages':
            return <dynamic>[];
          case 'consumePendingOpenChat':
            return null;
          case 'getWifiDirectState':
            return {
              'supported': true,
              'enabled': true,
              'connected': false,
              'isGroupOwner': false,
            };
          case 'getNetworkState':
            return {
              'hasNetwork': true,
              'hasInternet': true,
              'hasWifi': true,
              'hasCellular': false,
              'validated': true,
              'localIp': '192.168.1.20',
              'transport': 'wifi',
              'signature': 'wifi|192.168.1.20|true|true',
            };
          case 'getPairedPeers':
            return '[]';
          case 'getStoredChats':
            return {'messages': <dynamic>[], 'groups': <dynamic>[], 'unread': <String, int>{}};
          case 'probeTcpPeer':
            return false;
          case 'sendPeerInfo':
            return {'ok': false, 'peer': null};
          default:
            return true;
        }
      });

      final controller = AppController();
      await tester.pumpWidget(BeamDropApp(controller: controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      controller.peers.add(
        const PeerDevice(
          id: 'p1',
          name: 'Pixel 9',
          ip: '192.168.1.42',
          port: 45454,
          transport: 'lan',
          status: 'connected',
        ),
      );
      controller.history.add(
        const TransferRecord(
          id: 'img1',
          batchId: 'b1',
          direction: 'received',
          peerName: 'Pixel 9',
          peerIp: '192.168.1.42',
          itemName: 'sunset.jpg',
          kind: 'file',
          size: 204800,
          mimeType: 'image/jpeg',
          savedPath: 'content://media/external/downloads/12',
          status: 'completed',
          sha256: 'abc',
          verified: true,
          timestampMs: 1700000010000,
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Pixel 9'));
      await tester.pumpAndSettle();

      expect(find.byType(Image), findsOneWidget);
      await tester.tap(find.byType(Image));
      await tester.pumpAndSettle();

      expect(find.text('sunset.jpg'), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);
    });

    test('CallEventMeta serializes cleanly inside ChatMessage for SQLite', () {
      const event = CallEventMeta(
        callId: 'call_42',
        isVideo: true,
        direction: 'outgoing',
        outcome: 'answered',
        durationSeconds: 134,
      );
      expect(event.formattedDuration, '02:14');
      expect(event.summaryLabel, 'Video call · 02:14');

      const missed = CallEventMeta(
        callId: 'call_43',
        isVideo: false,
        direction: 'incoming',
        outcome: 'missed',
      );
      expect(missed.isMissedOrFailed, isTrue);
      expect(missed.summaryLabel, 'Missed voice call');

      final msg = ChatMessage(
        id: 'call_msg_1',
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
      expect(restored.isCallEvent, isTrue);
      expect(restored.callMeta!.callId, 'call_42');
      expect(restored.callMeta!.isVideo, isTrue);
      expect(restored.callMeta!.durationSeconds, 134);
    });

    testWidgets('shows voice/video call buttons and call event bubble in chat',
        (tester) async {
      final controller = AppController();
      await tester.pumpWidget(BeamDropApp(controller: controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      controller.peers.add(
        const PeerDevice(
          id: 'p1',
          name: 'Pixel 9',
          ip: '192.168.1.42',
          port: 45454,
          transport: 'lan',
          status: 'connected',
        ),
      );
      controller.chatMessagesByPeer['192.168.1.42'] = [
        const ChatMessage(
          id: 'call_ev_1',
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
    });

    testWidgets('supports custom chat lists on ChatsScreen and ChatScreen',
        (tester) async {
      final controller = AppController();
      await tester.pumpWidget(BeamDropApp(controller: controller));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      controller.peers.addAll(const [
        PeerDevice(
          id: 'p1',
          name: 'Pixel 9',
          ip: '192.168.1.42',
          port: 45454,
          transport: 'lan',
          status: 'connected',
        ),
        PeerDevice(
          id: 'p2',
          name: 'Galaxy S24',
          ip: '192.168.1.99',
          port: 45454,
          transport: 'lan',
          status: 'connected',
        ),
      ]);
      controller.createCustomChatList(
        name: 'Work',
        memberKeys: ['192.168.1.42'],
      );
      await tester.pump();

      expect(find.text('Work'), findsOneWidget);
      expect(find.text('Pixel 9'), findsOneWidget);
      expect(find.text('Galaxy S24'), findsOneWidget);

      await tester.tap(find.text('Work'));
      await tester.pumpAndSettle();

      expect(find.text('Pixel 9'), findsOneWidget);
      expect(find.text('Galaxy S24'), findsNothing);

      await tester.tap(find.text('Pixel 9'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Add to list'), findsOneWidget);
      expect(find.text('Work'), findsOneWidget);
    });
  });
}
