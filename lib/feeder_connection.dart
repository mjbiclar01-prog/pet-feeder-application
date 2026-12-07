import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';

enum ConnectionMode { wifi, ble, automatic }

class FeederSettings {
  const FeederSettings({
    required this.deviceId,
    required this.mode,
    this.localAddress = 'http://192.168.4.1',
    this.localAccessKey = '',
    this.cameraUrl = '',
  });

  final String deviceId;
  final ConnectionMode mode;
  final String localAddress;
  final String localAccessKey;
  final String cameraUrl;

  Map<String, Object> toJson() => {
    'deviceId': deviceId,
    'mode': mode.name,
    'localAddress': localAddress,
    'localAccessKey': localAccessKey,
    'cameraUrl': cameraUrl,
  };

  factory FeederSettings.fromJson(Map<String, dynamic> json) {
    final mode = switch (json['mode']) {
      'wifi' || 'local' => ConnectionMode.wifi,
      'ble' || 'remote' => ConnectionMode.ble,
      'automatic' || 'both' => ConnectionMode.automatic,
      _ => ConnectionMode.automatic,
    };
    return FeederSettings(
      deviceId: json['deviceId'] as String,
      mode: mode,
      localAddress: json['localAddress'] as String? ?? 'http://192.168.4.1',
      localAccessKey: json['localAccessKey'] as String? ?? '',
      cameraUrl: json['cameraUrl'] as String? ?? '',
    );
  }

  void validate() {
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,16}$').hasMatch(deviceId.trim())) {
      throw const FeederConnectionException(
        'Device ID must be 1–16 letters, numbers, underscores, or hyphens.',
      );
    }

    if (mode != ConnectionMode.ble) {
      final localUri = Uri.tryParse(localAddress.trim());
      if (localUri == null ||
          !localUri.hasScheme ||
          (localUri.scheme != 'http' && localUri.scheme != 'https') ||
          localUri.host.isEmpty ||
          localUri.userInfo.isNotEmpty) {
        throw const FeederConnectionException(
          'Enter a local ESP32 address such as http://192.168.1.50.',
        );
      }
      if (localAccessKey.trim().length < 16) {
        throw const FeederConnectionException(
          'Local device key must be at least 16 characters.',
        );
      }
    }

    if (cameraUrl.trim().isNotEmpty) {
      final cameraUri = Uri.tryParse(cameraUrl.trim());
      if (cameraUri == null ||
          !cameraUri.hasScheme ||
          (cameraUri.scheme != 'http' && cameraUri.scheme != 'https') ||
          cameraUri.host.isEmpty) {
        throw const FeederConnectionException(
          'Camera URL must start with http:// or https://.',
        );
      }
    }
  }
}

class FeederState {
  const FeederState({
    required this.online,
    required this.foodLevel,
    required this.waterLevel,
    required this.foodDispensing,
    required this.waterDispensing,
    this.feedingTime = '',
    this.clockSynced = false,
    this.isBle = false,
  });

  final bool online;
  final double foodLevel;
  final double waterLevel;
  final bool foodDispensing;
  final bool waterDispensing;
  final String feedingTime;
  final bool clockSynced;
  final bool isBle;

  factory FeederState.fromJson(
    Map<String, dynamic> json, {
    bool isBle = false,
  }) {
    return FeederState(
      online: json['online'] == true,
      foodLevel: _safeLevel(json['foodLevel']),
      waterLevel: _safeLevel(json['waterLevel']),
      foodDispensing: json['foodDispensing'] == true,
      waterDispensing: json['waterDispensing'] == true,
      feedingTime: json['feedingTime']?.toString() ?? '',
      clockSynced: json['clockSynced'] == true,
      isBle: isBle,
    );
  }

  factory FeederState.fromBlePayload(List<int> bytes) {
    final fields = utf8.decode(bytes).trim().split(',');
    if ((fields.length != 5 && fields.length != 6 && fields.length != 7) ||
        fields.first != 'S') {
      throw const FeederConnectionException(
        'ESP32 returned invalid BLE state data.',
      );
    }
    final bleFeedingTime = fields.length >= 6 ? fields[5] : '';
    return FeederState(
      online: true,
      foodLevel: _safeLevel(fields[1]),
      waterLevel: _safeLevel(fields[2]),
      foodDispensing: fields[3] == '1',
      waterDispensing: fields[4] == '1',
      feedingTime: bleFeedingTime.length == 4
          ? '${bleFeedingTime.substring(0, 2)}:${bleFeedingTime.substring(2)}'
          : bleFeedingTime,
      clockSynced: fields.length == 7 && fields[6] == '1',
      isBle: true,
    );
  }

  static double _safeLevel(Object? value) {
    final parsed = double.tryParse(value?.toString() ?? '');
    if (parsed == null || !parsed.isFinite) return 0;
    return parsed.clamp(0, 100).toDouble();
  }
}

abstract interface class FeederConnection {
  Future<FeederSettings?> loadSettings();
  Future<void> saveSettings(FeederSettings settings);
  Future<FeederState> fetchState(FeederSettings settings);
  Future<void> sendCommand(
    FeederSettings settings, {
    required String action,
    required Object value,
  });
  Future<void> close();
}

class StandaloneFeederConnection implements FeederConnection {
  StandaloneFeederConnection({
    FlutterSecureStorage? storage,
    http.Client? httpClient,
    FlutterReactiveBle? ble,
  }) : _storage = storage ?? const FlutterSecureStorage(),
       _httpClient = httpClient ?? http.Client(),
       _ble = ble ?? FlutterReactiveBle();

  static const _settingsKey = 'standalone_feeder_settings';
  static final _bleServiceUuid = Uuid.parse(
    'e49e1f70-18a0-4b54-a931-0e426fcf7100',
  );
  static final _bleControlUuid = Uuid.parse(
    'e49e1f71-18a0-4b54-a931-0e426fcf7100',
  );
  final FlutterSecureStorage _storage;
  final http.Client _httpClient;
  final FlutterReactiveBle _ble;
  StreamSubscription<ConnectionStateUpdate>? _bleConnectionSubscription;
  StreamSubscription<List<int>>? _bleStateSubscription;
  String? _bleDeviceId;
  Completer<FeederState>? _bleStateCompleter;
  bool _bleConnected = false;

  @override
  Future<FeederSettings?> loadSettings() async {
    final encoded = await _storage.read(key: _settingsKey);
    if (encoded == null) return null;
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Stored configuration is not an object.');
      }
      final settings = FeederSettings.fromJson(decoded);
      settings.validate();
      return settings;
    } on FormatException catch (error) {
      throw FeederConnectionException(
        'Saved connection settings are invalid: ${error.message}',
      );
    } on TypeError {
      throw const FeederConnectionException(
        'Saved connection settings are invalid. Please configure them again.',
      );
    }
  }

  @override
  Future<void> saveSettings(FeederSettings settings) async {
    settings.validate();
    await close();
    await _storage.write(
      key: _settingsKey,
      value: jsonEncode(settings.toJson()),
    );
  }

  @override
  Future<FeederState> fetchState(FeederSettings settings) async {
    settings.validate();
    FeederConnectionException? bleFailure;
    if (settings.mode != ConnectionMode.wifi) {
      try {
        return await _fetchBleState(settings);
      } on FeederConnectionException catch (error) {
        if (settings.mode == ConnectionMode.ble) rethrow;
        bleFailure = error;
        await _closeBle();
      }
    }
    try {
      return await _fetchLocalState(settings);
    } on FeederConnectionException catch (error) {
      if (bleFailure != null) {
        throw FeederConnectionException(
          '${bleFailure.message} Wi-Fi fallback also failed: ${error.message}',
        );
      }
      rethrow;
    }
  }

  Future<FeederState> _fetchLocalState(FeederSettings settings) async {
    final baseUri = Uri.parse(settings.localAddress.trim());
    final uri = baseUri.replace(
      path: '${baseUri.path.replaceFirst(RegExp(r'/$'), '')}/api/state',
      query: null,
      fragment: null,
    );
    try {
      final response = await _httpClient
          .get(uri, headers: {'X-Device-Key': settings.localAccessKey})
          .timeout(const Duration(seconds: 4));
      if (response.statusCode != 200) {
        throw FeederConnectionException(
          'ESP32 local API returned HTTP ${response.statusCode}.',
        );
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        throw const FeederConnectionException(
          'ESP32 returned an invalid state response.',
        );
      }
      return FeederState.fromJson(decoded);
    } on FeederConnectionException {
      rethrow;
    } on FormatException {
      throw const FeederConnectionException(
        'ESP32 returned malformed state data.',
      );
    } on Exception {
      throw const FeederConnectionException(
        'Could not reach the ESP32 on local Wi-Fi. Check the IP address and device key.',
      );
    }
  }

  Future<void> _ensureBlePermissions() async {
    final statuses = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();
    final modernPermissionsGranted =
        statuses[Permission.bluetoothScan]?.isGranted == true &&
        statuses[Permission.bluetoothConnect]?.isGranted == true;
    final legacyLocationGranted =
        statuses[Permission.locationWhenInUse]?.isGranted == true;
    if (!modernPermissionsGranted && !legacyLocationGranted) {
      throw const FeederConnectionException(
        'Allow Bluetooth/Nearby Devices permission to find the ESP32.',
      );
    }
  }

  Future<FeederState> _fetchBleState(FeederSettings settings) async {
    await _ensureBleConnected(settings);
    final completer = Completer<FeederState>();
    _bleStateCompleter = completer;
    try {
      await _writeBleCommand('Q');
      return await completer.future.timeout(
        const Duration(seconds: 4),
        onTimeout: () => throw const FeederConnectionException(
          'BLE connected, but the ESP32 did not return its state.',
        ),
      );
    } finally {
      if (identical(_bleStateCompleter, completer)) {
        _bleStateCompleter = null;
      }
    }
  }

  Future<void> _ensureBleConnected(FeederSettings settings) async {
    if (_bleConnected && _bleDeviceId != null) return;
    await _closeBle();

    try {
      await _ensureBlePermissions();
      final status = await _ble.statusStream
          .firstWhere((status) => status != BleStatus.unknown)
          .timeout(const Duration(seconds: 5));
      if (status != BleStatus.ready) {
        throw FeederConnectionException(
          status == BleStatus.poweredOff
              ? 'Turn on Bluetooth to connect to the ESP32.'
              : 'Bluetooth is unavailable. Check Bluetooth and app permissions.',
        );
      }

      final deviceCompleter = Completer<DiscoveredDevice>();
      final scanSubscription = _ble
          .scanForDevices(
            withServices: [_bleServiceUuid],
            scanMode: ScanMode.lowLatency,
            requireLocationServicesEnabled: false,
          )
          .listen(
            (device) {
              if (!deviceCompleter.isCompleted &&
                  device.name == 'Feeder-${settings.deviceId}') {
                deviceCompleter.complete(device);
              }
            },
            onError: (Object error) {
              if (!deviceCompleter.isCompleted) {
                deviceCompleter.completeError(error);
              }
            },
          );
      late final DiscoveredDevice device;
      try {
        device = await deviceCompleter.future.timeout(
          const Duration(seconds: 6),
          onTimeout: () => throw const FeederConnectionException(
            'No matching feeder found nearby. Turn it on and try again.',
          ),
        );
      } finally {
        await scanSubscription.cancel();
      }

      final connectionCompleter = Completer<void>();
      _bleConnectionSubscription = _ble
          .connectToAdvertisingDevice(
            id: device.id,
            withServices: [_bleServiceUuid],
            prescanDuration: const Duration(seconds: 2),
            servicesWithCharacteristicsToDiscover: {
              _bleServiceUuid: [_bleControlUuid],
            },
            connectionTimeout: const Duration(seconds: 10),
          )
          .listen(
            (update) {
              if (update.connectionState == DeviceConnectionState.connected) {
                _bleConnected = true;
                if (!connectionCompleter.isCompleted) {
                  connectionCompleter.complete();
                }
              } else if (update.connectionState ==
                  DeviceConnectionState.disconnected) {
                _bleConnected = false;
                if (!connectionCompleter.isCompleted) {
                  connectionCompleter.completeError(
                    const FeederConnectionException(
                      'Could not establish a BLE connection to the ESP32.',
                    ),
                  );
                }
              }
            },
            onError: (Object error) {
              if (!connectionCompleter.isCompleted) {
                connectionCompleter.completeError(error);
              }
            },
          );
      await connectionCompleter.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () => throw const FeederConnectionException(
          'Timed out connecting to the ESP32 over BLE.',
        ),
      );

      _bleDeviceId = device.id;
      _bleStateSubscription = _ble
          .subscribeToCharacteristic(_bleCharacteristic(device.id))
          .listen(
            _handleBleState,
            onError: (Object error) {
              final completer = _bleStateCompleter;
              if (completer != null && !completer.isCompleted) {
                completer.completeError(
                  const FeederConnectionException(
                    'Lost the BLE state notification from the ESP32.',
                  ),
                );
              }
            },
          );
    } on FeederConnectionException {
      await _closeBle();
      rethrow;
    } on Exception {
      await _closeBle();
      throw const FeederConnectionException(
        'Could not connect over BLE. Check Bluetooth permission and ESP32 power.',
      );
    }
  }

  QualifiedCharacteristic _bleCharacteristic(String deviceId) {
    return QualifiedCharacteristic(
      serviceId: _bleServiceUuid,
      characteristicId: _bleControlUuid,
      deviceId: deviceId,
    );
  }

  void _handleBleState(List<int> payload) {
    final completer = _bleStateCompleter;
    if (completer == null || completer.isCompleted) return;
    try {
      completer.complete(FeederState.fromBlePayload(payload));
    } on FeederConnectionException catch (error) {
      completer.completeError(error);
    } on FormatException {
      completer.completeError(
        const FeederConnectionException(
          'ESP32 returned malformed BLE state data.',
        ),
      );
    }
  }

  Future<void> _writeBleCommand(String command) async {
    final deviceId = _bleDeviceId;
    if (!_bleConnected || deviceId == null) {
      throw const FeederConnectionException('BLE connection is not available.');
    }
    try {
      await _ble.writeCharacteristicWithResponse(
        _bleCharacteristic(deviceId),
        value: utf8.encode(command),
      );
    } on Exception {
      throw const FeederConnectionException(
        'Could not send a command to the ESP32 over BLE.',
      );
    }
  }

  Future<void> _sendLocalCommand(
    FeederSettings settings, {
    required String action,
    required Object value,
  }) async {
    final baseUri = Uri.parse(settings.localAddress.trim());
    final uri = baseUri.replace(
      path: '${baseUri.path.replaceFirst(RegExp(r'/$'), '')}/api/command',
      query: null,
      fragment: null,
    );
    try {
      final response = await _httpClient
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'X-Device-Key': settings.localAccessKey,
            },
            body: jsonEncode({'action': action, 'value': value}),
          )
          .timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) {
        throw FeederConnectionException(
          'ESP32 local command returned HTTP ${response.statusCode}.',
        );
      }
    } on FeederConnectionException {
      rethrow;
    } on Exception {
      throw const FeederConnectionException(
        'Could not send a command to the ESP32 on local Wi-Fi.',
      );
    }
  }

  String _encodeBleCommand(String action, Object value) {
    if (action == 'feedingTime') {
      if (value is! String ||
          (value.isNotEmpty &&
              !RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(value))) {
        throw const FeederConnectionException(
          'Feeding time must use HH:mm format.',
        );
      }
      return value.isEmpty ? 'T-' : 'T$value';
    }
    if (value is! bool) {
      throw const FeederConnectionException(
        'BLE food and water commands require a true/false value.',
      );
    }
    return switch (action) {
      'food' => value ? 'F1' : 'F0',
      'water' => value ? 'W1' : 'W0',
      _ => throw const FeederConnectionException(
        'This command is not supported over BLE.',
      ),
    };
  }

  Future<void> _sendBleCommand(
    FeederSettings settings, {
    required String action,
    required Object value,
  }) async {
    await _ensureBleConnected(settings);
    await _writeBleCommand(_encodeBleCommand(action, value));
  }

  @override
  Future<void> sendCommand(
    FeederSettings settings, {
    required String action,
    required Object value,
  }) async {
    settings.validate();
    if (action == 'cameraUrl') {
      if (settings.mode == ConnectionMode.ble) {
        throw const FeederConnectionException(
          'Camera settings are not supported over BLE yet.',
        );
      }
      await _sendLocalCommand(settings, action: action, value: value);
      return;
    }
    if (!const {'food', 'water', 'feedingTime'}.contains(action)) {
      throw const FeederConnectionException('Unsupported feeder command.');
    }
    FeederConnectionException? bleFailure;
    if (settings.mode != ConnectionMode.wifi) {
      try {
        await _sendBleCommand(settings, action: action, value: value);
        return;
      } on FeederConnectionException catch (error) {
        if (settings.mode == ConnectionMode.ble) rethrow;
        bleFailure = error;
        await _closeBle();
      }
    }
    try {
      await _sendLocalCommand(settings, action: action, value: value);
    } on FeederConnectionException catch (error) {
      if (bleFailure != null) {
        throw FeederConnectionException(
          '${bleFailure.message} Wi-Fi fallback also failed: ${error.message}',
        );
      }
      rethrow;
    }
  }

  @override
  Future<void> close() async {
    await _closeBle();
  }

  Future<void> _closeBle() async {
    final completer = _bleStateCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(
        const FeederConnectionException('BLE connection was closed.'),
      );
    }
    _bleStateCompleter = null;
    await _bleStateSubscription?.cancel();
    _bleStateSubscription = null;
    await _bleConnectionSubscription?.cancel();
    _bleConnectionSubscription = null;
    _bleDeviceId = null;
    _bleConnected = false;
  }
}

class FeederConnectionException implements Exception {
  const FeederConnectionException(this.message);

  final String message;

  @override
  String toString() => message;
}
