import 'package:material_ui/material_ui.dart' show Text;
import 'package:flutter_test/flutter_test.dart';
import 'package:pet_feeder_app/feeder_connection.dart';
import 'package:pet_feeder_app/main.dart';

void main() {
  testWidgets('dashboard starts with empty levels and no device configured', (
    tester,
  ) async {
    await tester.pumpWidget(PetFeederApp(connection: FakeFeederConnection()));
    await tester.pumpAndSettle();

    expect(find.text('0%'), findsNWidgets(2));
    expect(find.text('OFF'), findsNWidgets(2));
    expect(find.text('Hindi pa naka-setup'), findsOneWidget);
  });

  testWidgets('dashboard shows the phone current time instead of a schedule', (
    tester,
  ) async {
    await tester.pumpWidget(PetFeederApp(connection: FakeFeederConnection()));
    await tester.pumpAndSettle();

    expect(find.text('CURRENT TIME'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            RegExp(r'^\d{2}:\d{2}(AM|PM)$').hasMatch(widget.data ?? ''),
      ),
      findsOneWidget,
    );
    expect(find.text('Every day'), findsNothing);
  });

  testWidgets('online food control sends a standalone device command', (
    tester,
  ) async {
    final connection = FakeFeederConnection(
      settings: const FeederSettings(
        deviceId: 'pet-feeder-1',
        mode: ConnectionMode.wifi,
        localAccessKey: '0123456789abcdef',
      ),
      online: true,
    );
    await tester.pumpWidget(PetFeederApp(connection: connection));
    await tester.pumpAndSettle();

    final foodButton = find.text('OFF').first;
    await tester.ensureVisible(foodButton);
    await tester.tap(foodButton);
    await tester.pump();

    expect(find.text('ON'), findsOneWidget);
    expect(connection.commands, [('food', true)]);
  });

  test('Wi-Fi setup requires a private-network key', () {
    const settings = FeederSettings(
      deviceId: 'pet-feeder-1',
      mode: ConnectionMode.wifi,
      localAccessKey: 'short',
    );

    expect(
      () => settings.validate(),
      throwsA(isA<FeederConnectionException>()),
    );
  });

  test('BLE setup does not require Wi-Fi credentials', () {
    const settings = FeederSettings(
      deviceId: 'pet-feeder-1',
      mode: ConnectionMode.ble,
    );

    expect(settings.validate, returnsNormally);
  });

  test('old connection modes migrate to BLE-first automatic settings', () {
    final oldBothSettings = FeederSettings.fromJson({
      'deviceId': 'pet-feeder-1',
      'mode': 'both',
      'localAddress': 'http://192.168.1.50',
      'localAccessKey': '0123456789abcdef',
    });
    final oldRemoteSettings = FeederSettings.fromJson({
      'deviceId': 'pet-feeder-1',
      'mode': 'remote',
    });

    expect(oldBothSettings.mode, ConnectionMode.automatic);
    expect(() => oldBothSettings.validate(), returnsNormally);
    expect(oldRemoteSettings.mode, ConnectionMode.ble);
    expect(() => oldRemoteSettings.validate(), returnsNormally);
  });

  test('BLE state payload is parsed and bounded', () {
    final state = FeederState.fromBlePayload([
      83,
      44,
      49,
      50,
      48,
      48,
      44,
      45,
      50,
      44,
      49,
      44,
      48,
    ]);

    expect(state.online, isTrue);
    expect(state.isBle, isTrue);
    expect(state.foodLevel, 100);
    expect(state.waterLevel, 0);
    expect(state.foodDispensing, isTrue);
    expect(state.waterDispensing, isFalse);
  });

  test('malformed BLE state payload is rejected', () {
    expect(
      () => FeederState.fromBlePayload([83, 44, 50, 48]),
      throwsA(isA<FeederConnectionException>()),
    );
  });
}

class FakeFeederConnection implements FeederConnection {
  FakeFeederConnection({this.settings, this.online = false});

  FeederSettings? settings;
  final bool online;
  final List<(String, Object)> commands = [];

  @override
  Future<FeederSettings?> loadSettings() async => settings;

  @override
  Future<void> saveSettings(FeederSettings settings) async {
    this.settings = settings;
  }

  @override
  Future<FeederState> fetchState(FeederSettings settings) async {
    return FeederState(
      online: online,
      foodLevel: 0,
      waterLevel: 0,
      foodDispensing: false,
      waterDispensing: false,
    );
  }

  @override
  Future<void> sendCommand(
    FeederSettings settings, {
    required String action,
    required Object value,
  }) async {
    commands.add((action, value));
  }

  @override
  Future<void> close() async {}
}
