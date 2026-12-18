import 'dart:async';
import 'dart:io';

import 'package:finamp/services/wake_on_lan_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WakeOnLanService MAC and packet helpers', () {
    test('normalizes valid MAC addresses across common formats and rejects invalid ones', () {
      expect(WakeOnLanService.normalizeMacAddress('aa:bb:cc:dd:ee:ff'), equals('AA:BB:CC:DD:EE:FF'));
      expect(WakeOnLanService.normalizeMacAddress('12-34-56-78-9a-bc'), equals('12:34:56:78:9A:BC'));
      expect(WakeOnLanService.normalizeMacAddress('0011.2233.4455'), equals('00:11:22:33:44:55'));
      expect(WakeOnLanService.normalizeMacAddress('  aabbccddeeff  '), equals('AA:BB:CC:DD:EE:FF'));

      expect(WakeOnLanService.normalizeMacAddress('AA:BB:CC:DD:EE'), isNull);
      expect(WakeOnLanService.normalizeMacAddress('GG:BB:CC:DD:EE:FF'), isNull);
      expect(WakeOnLanService.normalizeMacAddress(''), isNull);
    });

    test('builds a valid 102-byte Magic Packet', () {
      final packet = WakeOnLanService.buildMagicPacket('01:23:45:67:89:AB');
      expect(packet.length, equals(102));

      // First 6 bytes are 0xFF
      for (int i = 0; i < 6; i++) {
        expect(packet[i], equals(0xFF));
      }

      // Followed by 16 repetitions of the 6-byte MAC address
      const expectedMac = [0x01, 0x23, 0x45, 0x67, 0x89, 0xAB];
      for (int rep = 0; rep < 16; rep++) {
        for (int b = 0; b < 6; b++) {
          expect(packet[6 + rep * 6 + b], equals(expectedMac[b]));
        }
      }
    });

    test('derives /24 subnet broadcast from IPv4 addresses and URLs', () {
      expect(WakeOnLanService.deriveSubnetBroadcast('http://192.168.1.105:8096'), equals('192.168.1.255'));
      expect(WakeOnLanService.deriveSubnetBroadcast('10.0.5.42'), equals('10.0.5.255'));
      expect(WakeOnLanService.deriveSubnetBroadcast('127.0.0.1'), isNull);
      expect(WakeOnLanService.deriveSubnetBroadcast('https://media.example.com'), isNull);
      expect(WakeOnLanService.deriveSubnetBroadcast(''), isNull);
    });
  });

  group('WakeOnLanService persistence and UDP delivery', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('persists, reorders primary, and removes configured devices', () async {
      final service = WakeOnLanService();
      await service.initialize();
      expect(service.devices, isEmpty);

      await service.addOrUpdateDevice(const WolDevice(id: 'pc-1', name: 'Office PC', macAddress: 'aa-bb-cc-dd-ee-01'));
      await service.addOrUpdateDevice(
        const WolDevice(id: 'pc-2', name: 'Home PC', macAddress: 'aa:bb:cc:dd:ee:02', port: 7),
      );

      expect(service.devices.length, equals(2));
      expect(service.primaryDevice?.id, equals('pc-1'));
      expect(service.primaryDevice?.macAddress, equals('AA:BB:CC:DD:EE:01'));

      await service.setPrimaryDevice('pc-2');
      expect(service.primaryDevice?.id, equals('pc-2'));

      // Reload from SharedPreferences in a new instance
      final reloaded = WakeOnLanService();
      await reloaded.initialize();
      expect(reloaded.devices.length, equals(2));
      expect(reloaded.primaryDevice?.id, equals('pc-2'));
      expect(reloaded.primaryDevice?.port, equals(7));

      await reloaded.removeDevice('pc-2');
      expect(reloaded.devices.length, equals(1));
      expect(reloaded.primaryDevice?.id, equals('pc-1'));
    });

    test('transmits the exact 102-byte Magic Packet over UDP', () async {
      final receiver = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(receiver.close);

      final receivedCompleter = Completer<List<int>>();
      receiver.listen((event) {
        if (event == RawSocketEvent.read && !receivedCompleter.isCompleted) {
          final datagram = receiver.receive();
          if (datagram != null) {
            receivedCompleter.complete(datagram.data);
          }
        }
      });

      final service = WakeOnLanService();
      const device = WolDevice(
        id: 'loopback-pc',
        name: 'Test PC',
        macAddress: 'DE:AD:BE:EF:00:42',
        broadcastAddress: '127.0.0.1',
        checkServerAfterWake: false,
      );

      final result = await service.wakeDevice(
        device.copyWith(port: receiver.port),
        waitForServer: false,
        repeatCount: 1,
        repeatInterval: Duration.zero,
      );

      expect(result.success, isTrue);
      expect(result.targetsSent, equals(1));
      expect(service.status, equals(WolWakeStatus.sent));

      final payload = await receivedCompleter.future.timeout(const Duration(seconds: 3));
      expect(payload, equals(WakeOnLanService.buildMagicPacket('DE:AD:BE:EF:00:42')));
    });
  });
}
