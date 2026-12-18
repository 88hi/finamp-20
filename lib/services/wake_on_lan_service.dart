import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/network_manager.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _wolLogger = Logger("WakeOnLanService");

const String _wolDevicesPrefsKey = "finamp_wol_devices_v1";

final wakeOnLanServiceProvider = ChangeNotifierProvider<WakeOnLanService>((ref) {
  return GetIt.instance<WakeOnLanService>();
});

enum WolWakeStatus { idle, sending, waitingForOnline, online, sent, error }

class WolDevice {
  const WolDevice({
    required this.id,
    required this.name,
    required this.macAddress,
    this.broadcastAddress = "",
    this.port = 9,
    this.checkServerAfterWake = true,
  });

  final String id;
  final String name;
  final String macAddress;
  final String broadcastAddress;
  final int port;
  final bool checkServerAfterWake;

  WolDevice copyWith({
    String? id,
    String? name,
    String? macAddress,
    String? broadcastAddress,
    int? port,
    bool? checkServerAfterWake,
  }) {
    return WolDevice(
      id: id ?? this.id,
      name: name ?? this.name,
      macAddress: macAddress ?? this.macAddress,
      broadcastAddress: broadcastAddress ?? this.broadcastAddress,
      port: port ?? this.port,
      checkServerAfterWake: checkServerAfterWake ?? this.checkServerAfterWake,
    );
  }

  Map<String, dynamic> toJson() => {
    "id": id,
    "name": name,
    "macAddress": macAddress,
    "broadcastAddress": broadcastAddress,
    "port": port,
    "checkServerAfterWake": checkServerAfterWake,
  };

  factory WolDevice.fromJson(Map<String, dynamic> json) {
    final rawPort = (json["port"] as num?)?.toInt() ?? 9;
    return WolDevice(
      id: (json["id"] as String?) ?? DateTime.now().microsecondsSinceEpoch.toString(),
      name: (json["name"] as String?) ?? "PC",
      macAddress: (json["macAddress"] as String?) ?? "",
      broadcastAddress: (json["broadcastAddress"] as String?) ?? "",
      port: (rawPort >= 1 && rawPort <= 65535) ? rawPort : 9,
      checkServerAfterWake: (json["checkServerAfterWake"] as bool?) ?? true,
    );
  }
}

class WolWakeResult {
  const WolWakeResult({required this.success, required this.targetsSent, this.errorMessage});

  final bool success;
  final int targetsSent;
  final String? errorMessage;
}

class WakeOnLanService extends ChangeNotifier {
  WakeOnLanService() {
    unawaited(initialize());
  }

  bool _initialized = false;
  Future<void>? _initFuture;

  final List<WolDevice> _devices = [];
  List<WolDevice> get devices => List.unmodifiable(_devices);

  WolDevice? get primaryDevice => _devices.isEmpty ? null : _devices.first;

  WolWakeStatus _status = WolWakeStatus.idle;
  WolWakeStatus get status => _status;

  String? _activeDeviceId;
  String? get activeDeviceId => _activeDeviceId;

  String? _activeDeviceName;
  String? get activeDeviceName => _activeDeviceName;

  String? _lastError;
  String? get lastError => _lastError;

  int _waitSessionToken = 0;

  bool get isBusy => _status == WolWakeStatus.sending || _status == WolWakeStatus.waitingForOnline;

  Future<void> initialize() {
    if (_initialized) return Future.value();
    return _initFuture ??= _doInitialize();
  }

  Future<void> _doInitialize() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_wolDevicesPrefsKey);
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _devices
            ..clear()
            ..addAll(
              decoded
                  .whereType<Map<dynamic, dynamic>>()
                  .map((e) => WolDevice.fromJson(Map<String, dynamic>.from(e)))
                  .where((d) => parseMacBytes(d.macAddress) != null),
            );
        }
      }
      _initialized = true;
      notifyListeners();
    } catch (e, st) {
      _wolLogger.warning("Failed to load Wake-on-LAN devices", e, st);
      _initialized = true;
    }
  }

  Future<void> _saveDevices() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode(_devices.map((d) => d.toJson()).toList());
      await prefs.setString(_wolDevicesPrefsKey, encoded);
    } catch (e, st) {
      _wolLogger.warning("Failed to save Wake-on-LAN devices", e, st);
    }
  }

  Future<void> addOrUpdateDevice(WolDevice device) async {
    await initialize();
    final normalizedMac = normalizeMacAddress(device.macAddress);
    if (normalizedMac == null) {
      throw ArgumentError("Invalid MAC address: ${device.macAddress}");
    }
    final cleaned = device.copyWith(
      name: device.name.trim().isEmpty ? normalizedMac : device.name.trim(),
      macAddress: normalizedMac,
      broadcastAddress: device.broadcastAddress.trim(),
      port: device.port.clamp(1, 65535),
    );
    final idx = _devices.indexWhere((d) => d.id == cleaned.id);
    if (idx >= 0) {
      _devices[idx] = cleaned;
    } else {
      _devices.add(cleaned);
    }
    await _saveDevices();
    notifyListeners();
  }

  Future<void> removeDevice(String id) async {
    await initialize();
    _devices.removeWhere((d) => d.id == id);
    if (_activeDeviceId == id) {
      cancelWaiting();
    }
    await _saveDevices();
    notifyListeners();
  }

  Future<void> setPrimaryDevice(String id) async {
    await initialize();
    final idx = _devices.indexWhere((d) => d.id == id);
    if (idx <= 0) return;
    final item = _devices.removeAt(idx);
    _devices.insert(0, item);
    await _saveDevices();
    notifyListeners();
  }

  void cancelWaiting() {
    _waitSessionToken++;
    if (_status == WolWakeStatus.waitingForOnline || _status == WolWakeStatus.sending) {
      _status = WolWakeStatus.idle;
      _activeDeviceId = null;
      _activeDeviceName = null;
      notifyListeners();
    }
  }

  /// Parses a MAC address string in any common format (`AA:BB:CC:DD:EE:FF`,
  /// `AA-BB-CC-DD-EE-FF`, `AABB.CCDD.EEFF`, `AABBCCDDEEFF`) into 6 bytes.
  static Uint8List? parseMacBytes(String input) {
    final hexOnly = input.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
    if (hexOnly.length != 12) return null;
    final bytes = Uint8List(6);
    for (int i = 0; i < 6; i++) {
      final parsed = int.tryParse(hexOnly.substring(i * 2, i * 2 + 2), radix: 16);
      if (parsed == null) return null;
      bytes[i] = parsed;
    }
    return bytes;
  }

  /// Formats a valid MAC address into uppercase colon-separated form (`AA:BB:CC:DD:EE:FF`).
  static String? normalizeMacAddress(String input) {
    final bytes = parseMacBytes(input);
    if (bytes == null) return null;
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join(':');
  }

  /// Builds a standard 102-byte Wake-on-LAN Magic Packet:
  /// 6 bytes of `0xFF` followed by 16 repetitions of the 6-byte MAC address.
  static Uint8List buildMagicPacket(String macAddress) {
    final macBytes = parseMacBytes(macAddress);
    if (macBytes == null) {
      throw ArgumentError("Invalid MAC address: $macAddress");
    }
    final packet = Uint8List(6 + 16 * 6);
    for (int i = 0; i < 6; i++) {
      packet[i] = 0xFF;
    }
    for (int i = 0; i < 16; i++) {
      packet.setRange(6 + i * 6, 6 + (i + 1) * 6, macBytes);
    }
    return packet;
  }

  /// Derives a `/24` directed broadcast IPv4 address (e.g. `192.168.1.255`) from an IPv4 string or URL.
  static String? deriveSubnetBroadcast(String? hostOrUrl) {
    if (hostOrUrl == null) return null;
    final trimmed = hostOrUrl.trim();
    if (trimmed.isEmpty) return null;

    String host = trimmed;
    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.host.isNotEmpty) {
      host = uri.host;
    }

    final addr = InternetAddress.tryParse(host);
    if (addr == null || addr.type != InternetAddressType.IPv4) return null;
    final raw = addr.rawAddress;
    if (raw.length != 4 || raw[0] == 127) return null;
    return "${raw[0]}.${raw[1]}.${raw[2]}.255";
  }

  /// Suggests a sensible default broadcast address based on the configured Jellyfin LAN address.
  String? suggestDefaultBroadcastAddress() {
    try {
      if (GetIt.instance.isRegistered<FinampUserHelper>()) {
        final user = GetIt.instance<FinampUserHelper>().currentUser;
        final fromLocal = deriveSubnetBroadcast(user?.localAddress);
        if (fromLocal != null) return fromLocal;
        final fromBase = deriveSubnetBroadcast(user?.baseURL);
        if (fromBase != null) return fromBase;
      }
    } catch (_) {}
    return null;
  }

  Future<List<InternetAddress>> _resolveTargetAddresses(String customAddress) async {
    final targets = <String, InternetAddress>{};
    final trimmed = customAddress.trim();

    if (trimmed.isNotEmpty && trimmed != "255.255.255.255") {
      // Strip scheme/port if user pasted a URL like http://192.168.1.10:8096
      String host = trimmed;
      final parsedUri = Uri.tryParse(trimmed);
      if (parsedUri != null && parsedUri.hasScheme && parsedUri.host.isNotEmpty) {
        host = parsedUri.host;
      }

      final parsedIp = InternetAddress.tryParse(host);
      if (parsedIp != null && parsedIp.type == InternetAddressType.IPv4) {
        targets[parsedIp.address] = parsedIp;
      } else {
        final lookedUp = await InternetAddress.lookup(
          host,
          type: InternetAddressType.IPv4,
        ).timeout(const Duration(seconds: 3));
        for (final ip in lookedUp) {
          targets[ip.address] = ip;
        }
      }
      return targets.values.toList();
    }

    // Default automatic LAN broadcast mode:
    // 1. Global limited broadcast
    final globalBroadcast = InternetAddress("255.255.255.255");
    targets[globalBroadcast.address] = globalBroadcast;

    // 2. Directed /24 broadcast for every active non-loopback IPv4 interface on the device
    try {
      final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final derived = deriveSubnetBroadcast(addr.address);
          if (derived != null) {
            final bcast = InternetAddress.tryParse(derived);
            if (bcast != null) targets[bcast.address] = bcast;
          }
        }
      }
    } catch (e) {
      _wolLogger.fine("Could not enumerate network interfaces for directed WoL broadcast: $e");
    }

    // 3. Directed /24 broadcast from Jellyfin localAddress / baseURL (if private IPv4)
    final jellyfinSubnet = suggestDefaultBroadcastAddress();
    if (jellyfinSubnet != null) {
      final bcast = InternetAddress.tryParse(jellyfinSubnet);
      if (bcast != null) targets[bcast.address] = bcast;
    }

    return targets.values.toList();
  }

  /// Sends the Wake-on-LAN magic packet for [device] and optionally polls until the server wakes up.
  Future<WolWakeResult> wakeDevice(
    WolDevice device, {
    bool waitForServer = true,
    int repeatCount = 3,
    Duration repeatInterval = const Duration(milliseconds: 120),
  }) async {
    await initialize();
    final session = ++_waitSessionToken;
    _status = WolWakeStatus.sending;
    _activeDeviceId = device.id;
    _activeDeviceName = device.name;
    _lastError = null;
    notifyListeners();

    RawDatagramSocket? socket;
    try {
      final packet = buildMagicPacket(device.macAddress);
      final targets = await _resolveTargetAddresses(device.broadcastAddress);
      if (targets.isEmpty) {
        throw const SocketException("No target IPv4 address resolved");
      }

      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;

      final ports = <int>{device.port};
      if (device.port == 9 &&
          (device.broadcastAddress.trim().isEmpty || device.broadcastAddress.trim() == "255.255.255.255")) {
        // Some older NICs listen on UDP port 7 in addition to port 9.
        ports.add(7);
      }

      int totalSent = 0;
      for (int attempt = 0; attempt < repeatCount; attempt++) {
        for (final target in targets) {
          for (final port in ports) {
            try {
              final bytesSent = socket.send(packet, target, port);
              if (bytesSent > 0) totalSent++;
            } catch (e) {
              _wolLogger.fine("WoL packet send failed for ${target.address}:$port: $e");
            }
          }
        }
        if (attempt + 1 < repeatCount && repeatInterval > Duration.zero) {
          await Future<void>.delayed(repeatInterval);
        }
      }

      if (totalSent == 0) {
        throw const SocketException("Unable to transmit Wake-on-LAN packet on current network");
      }

      _wolLogger.info(
        "Sent Wake-on-LAN magic packet to ${device.name} (${device.macAddress}) "
        "via ${targets.map((t) => t.address).join(', ')} (packets=$totalSent)",
      );

      final shouldWait =
          waitForServer &&
          device.checkServerAfterWake &&
          GetIt.instance.isRegistered<JellyfinApiHelper>() &&
          GetIt.instance.isRegistered<FinampUserHelper>() &&
          GetIt.instance<FinampUserHelper>().currentUser != null;

      if (shouldWait) {
        _status = WolWakeStatus.waitingForOnline;
        notifyListeners();
        unawaited(_pollForServerOnline(session, device));
      } else {
        _status = WolWakeStatus.sent;
        notifyListeners();
      }

      return WolWakeResult(success: true, targetsSent: totalSent);
    } catch (e, st) {
      _wolLogger.warning("Wake-on-LAN failed for ${device.name}", e, st);
      if (session == _waitSessionToken) {
        _status = WolWakeStatus.error;
        _lastError = e.toString();
        notifyListeners();
      }
      return WolWakeResult(success: false, targetsSent: 0, errorMessage: e.toString());
    } finally {
      socket?.close();
    }
  }

  Future<void> _pollForServerOnline(int session, WolDevice device) async {
    final apiHelper = GetIt.instance<JellyfinApiHelper>();
    final userHelper = GetIt.instance<FinampUserHelper>();
    const maxAttempts = 15; // ~30 seconds

    for (int i = 0; i < maxAttempts; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (session != _waitSessionToken) return;

      final user = userHelper.currentUser;
      if (user == null) break;

      bool online = false;
      try {
        if (user.localAddress.trim().isNotEmpty) {
          online = await apiHelper.pingLocalServer();
        }
        if (!online) {
          online = await apiHelper.pingActiveServer();
        }
      } catch (_) {
        online = false;
      }

      if (session != _waitSessionToken) return;

      if (online) {
        _wolLogger.info("Server came online after waking ${device.name}; refreshing network state");
        _status = WolWakeStatus.online;
        notifyListeners();
        unawaited(refreshNetworkStatus(recheckTransport: true, minInterval: Duration.zero));
        return;
      }
    }

    if (session == _waitSessionToken) {
      _status = WolWakeStatus.sent;
      notifyListeners();
    }
  }
}
