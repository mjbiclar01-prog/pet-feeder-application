import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'feeder_connection.dart';

const Color appBackground = Color(0xFF25292C);
const Color limeAccent = Color(0xFFD7ED45);
const Color foodColor = Color(0xFFFF9F20);
const Color waterColor = Color(0xFF0878FF);
const Color gaugeTrack = Color(0xFF3A3F43);
const Color labelColor = Color(0xFFAAB0B3);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const PetFeederApp());
}

class PetFeederApp extends StatelessWidget {
  const PetFeederApp({super.key, this.connection});

  final FeederConnection? connection;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Automatic Pet Feeder',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: appBackground,
        colorScheme: ColorScheme.fromSeed(
          seedColor: limeAccent,
          brightness: Brightness.dark,
        ).copyWith(primary: limeAccent, surface: appBackground),
        useMaterial3: true,
      ),
      home: FeederDashboard(connection: connection),
    );
  }
}

class FeederDashboard extends StatefulWidget {
  const FeederDashboard({super.key, this.connection});

  final FeederConnection? connection;

  @override
  State<FeederDashboard> createState() => _FeederDashboardState();
}

class _FeederDashboardState extends State<FeederDashboard> {
  late final FeederConnection _connection;
  FeederSettings? _settings;
  Timer? _refreshTimer;
  Timer? _clockTimer;
  double foodLevel = 0;
  double waterLevel = 0;
  bool foodDispensing = false;
  bool waterDispensing = false;
  String feedingTime = '';
  bool _clockSynced = false;
  bool notificationsEnabled = true;
  bool _isOnline = false;
  bool _isBleConnection = false;
  bool _isRefreshing = false;
  bool _isLoadingSettings = true;

  @override
  void initState() {
    super.initState();
    _connection = widget.connection ?? StandaloneFeederConnection();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    unawaited(_loadConnectionSettings());
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _clockTimer?.cancel();
    unawaited(_connection.close());
    super.dispose();
  }

  Future<void> _loadConnectionSettings() async {
    try {
      final settings = await _connection.loadSettings();
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _isLoadingSettings = false;
      });
      if (settings != null) {
        await _refreshDevice(showErrors: false);
        _startRefreshTimer();
      }
    } on FeederConnectionException catch (error) {
      if (!mounted) return;
      setState(() => _isLoadingSettings = false);
      _showMessage(error.message);
    } on Exception {
      if (!mounted) return;
      setState(() => _isLoadingSettings = false);
      _showMessage('Hindi mabasa ang naka-save na connection settings.');
    }
  }

  void _startRefreshTimer() {
    _refreshTimer?.cancel();
    _refreshTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => unawaited(_refreshDevice(showErrors: false)),
    );
  }

  Future<void> _refreshDevice({required bool showErrors}) async {
    if (_settings == null || _isRefreshing) return;
    _isRefreshing = true;
    try {
      final state = await _connection.fetchState(_settings!);
      if (!mounted) return;
      setState(() {
        _isOnline = state.online;
        _isBleConnection = state.isBle;
        foodLevel = state.foodLevel;
        waterLevel = state.waterLevel;
        foodDispensing = state.foodDispensing;
        waterDispensing = state.waterDispensing;
        feedingTime = state.feedingTime;
        _clockSynced = state.clockSynced;
      });
      if (showErrors && !state.online) {
        _showMessage('Hindi online ang ESP32. Suriin ang koneksyon.');
      }
    } on FeederConnectionException catch (error) {
      if (!mounted) return;
      setState(() => _isOnline = false);
      if (showErrors) _showMessage(error.message);
    } on Exception {
      if (!mounted) return;
      setState(() => _isOnline = false);
      if (showErrors) _showMessage('Hindi mabasa ang feeder data.');
    } finally {
      _isRefreshing = false;
    }
  }

  String get _formattedCurrentTime {
    final now = DateTime.now();
    final hour = now.hour % 12 == 0 ? 12 : now.hour % 12;
    final minute = now.minute.toString().padLeft(2, '0');
    final period = now.hour < 12 ? 'AM' : 'PM';
    return '${hour.toString().padLeft(2, '0')}:$minute$period';
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  Future<void> _showSettings() async {
    final settings = await showDialog<FeederSettings>(
      context: context,
      builder: (context) => FeederSetupDialog(initialSettings: _settings),
    );
    if (settings == null) return;

    try {
      settings.validate();
      await _connection.saveSettings(settings);
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _isOnline = false;
      });
      _startRefreshTimer();
      await _refreshDevice(showErrors: true);
      if (mounted && _isOnline) {
        _showMessage(
          _isBleConnection
              ? 'Nakakonekta sa ESP32 gamit ang Bluetooth.'
              : 'Nakakonekta sa ESP32 sa local Wi-Fi.',
        );
      }
    } on FeederConnectionException catch (error) {
      if (mounted) _showMessage(error.message);
    } on Exception {
      if (mounted) _showMessage('Hindi na-save ang connection settings.');
    }
  }

  Future<void> _showInformation() {
    return showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF2B3033),
        title: const Text('Automatic Pet Feeder'),
        content: const Text(
          'Ikonekta ang ESP32 gamit ang Bluetooth o local Wi-Fi. '
          'Kailangan munang i-configure ang firmware at hardware.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Got it'),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleDispensing({required bool food}) async {
    final settings = _settings;
    if (settings == null) {
      _showMessage('I-setup muna ang ESP32 connection sa Settings.');
      return;
    }
    if (!_isOnline) {
      _showMessage('ESP32 is offline. Check its power and Wi-Fi.');
      return;
    }

    final currentState = food ? foodDispensing : waterDispensing;
    try {
      await _connection.sendCommand(
        settings,
        action: food ? 'food' : 'water',
        value: !currentState,
      );
      if (!mounted) return;
      setState(() {
        if (food) {
          foodDispensing = !currentState;
        } else {
          waterDispensing = !currentState;
        }
      });
      _showMessage(
        '${food ? 'Food' : 'Water'} dispensing '
        '${currentState ? 'stopped' : 'started'}',
      );
    } on FeederConnectionException catch (error) {
      if (mounted) _showMessage(error.message);
    } on Exception {
      if (mounted) _showMessage('Could not send the command to the ESP32.');
    }
  }

  Future<void> _scheduleFeeding() async {
    final settings = _settings;
    if (settings == null) {
      _showMessage('I-setup muna ang ESP32 connection sa Settings.');
      return;
    }
    if (!_isOnline) {
      _showMessage('ESP32 is offline. Check its power and connection.');
      return;
    }

    final savedParts = feedingTime.split(':');
    final hasValidSavedTime =
        RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(feedingTime);
    final initialTime = hasValidSavedTime
        ? TimeOfDay(
            hour: int.parse(savedParts[0]),
            minute: int.parse(savedParts[1]),
          )
        : const TimeOfDay(hour: 8, minute: 0);
    final selectedTime = await showTimePicker(
      context: context,
      initialTime: initialTime,
    );
    if (selectedTime == null || !mounted) return;

    final value =
        '${selectedTime.hour.toString().padLeft(2, '0')}:'
        '${selectedTime.minute.toString().padLeft(2, '0')}';
    try {
      await _connection.sendCommand(
        settings,
        action: 'feedingTime',
        value: value,
      );
      if (!mounted) return;
      setState(() => feedingTime = value);
      _showMessage('Naka-set ang daily food dispensing sa $value.');
    } on FeederConnectionException catch (error) {
      if (mounted) _showMessage(error.message);
    } on Exception {
      if (mounted) _showMessage('Hindi na-save ang feeding schedule.');
    }
  }

  String get _formattedFeedingTime {
    if (!RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(feedingTime)) {
      return '';
    }
    final parts = feedingTime.split(':');
    final hour24 = int.parse(parts[0]);
    final minute = int.parse(parts[1]);
    final hour12 = hour24 % 12 == 0 ? 12 : hour24 % 12;
    final period = hour24 < 12 ? 'AM' : 'PM';
    return '${hour12.toString().padLeft(2, '0')}:'
        '${minute.toString().padLeft(2, '0')} $period';
  }

  void _goBack() {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      _showMessage('You are on the feeder dashboard');
    }
  }

  Widget _headerIcon({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    bool highlighted = false,
  }) {
    return SizedBox(
      width: 32,
      height: 32,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        style: IconButton.styleFrom(
          foregroundColor: highlighted
              ? const Color(0xFF30352D)
              : const Color(0xFFBDC2C6),
          backgroundColor: highlighted ? limeAccent : Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
        ),
        icon: Icon(icon, size: 20),
      ),
    );
  }

  Widget _buildGauge({
    required String label,
    required double value,
    required Color color,
  }) {
    return Expanded(
      child: Column(
        children: [
          Text(label, style: const TextStyle(color: labelColor, fontSize: 8)),
          const SizedBox(height: 8),
          SizedBox(
            height: 128,
            child: LayoutBuilder(
              builder: (context, constraints) => Stack(
                alignment: Alignment.topCenter,
                children: [
                  CustomPaint(
                    size: Size(constraints.maxWidth, 128),
                    painter: _GaugePainter(value: value, color: color),
                  ),
                  Positioned(
                    top: 72,
                    child: Text(
                      '${value.round()}%',
                      style: TextStyle(color: color, fontSize: 20),
                    ),
                  ),
                  Positioned(
                    left: 8,
                    right: 8,
                    bottom: 1,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: const [
                        Text(
                          '0',
                          style: TextStyle(color: labelColor, fontSize: 9),
                        ),
                        Text(
                          '100',
                          style: TextStyle(color: labelColor, fontSize: 9),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDispenser({
    required String label,
    required bool isOn,
    required VoidCallback onPressed,
  }) {
    return Expanded(
      child: Column(
        children: [
          Text(label, style: const TextStyle(color: labelColor, fontSize: 8)),
          const SizedBox(height: 4),
          SizedBox(
            width: double.infinity,
            height: 61,
            child: FilledButton(
              onPressed: onPressed,
              style: FilledButton.styleFrom(
                backgroundColor: isOn
                    ? const Color(0xFF259D5C)
                    : const Color(0xFFFF352C),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(7),
                ),
              ),
              child: Text(
                isOn ? 'ON' : 'OFF',
                style: const TextStyle(fontSize: 15),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        top: false,
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 390),
            child: Container(
              color: appBackground,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 28, 16, 40),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        _headerIcon(
                          icon: Icons.arrow_back,
                          tooltip: 'Go back',
                          onPressed: _goBack,
                        ),
                        Row(
                          children: [
                            _headerIcon(
                              icon: Icons.build_outlined,
                              tooltip: 'Settings',
                              highlighted: true,
                              onPressed: _showSettings,
                            ),
                            const SizedBox(width: 8),
                            _headerIcon(
                              icon: notificationsEnabled
                                  ? Icons.notifications_none
                                  : Icons.notifications_off_outlined,
                              tooltip: 'Toggle notifications',
                              onPressed: () {
                                setState(() {
                                  notificationsEnabled = !notificationsEnabled;
                                });
                                _showMessage(
                                  'Notifications ${notificationsEnabled ? 'enabled' : 'muted'}',
                                );
                              },
                            ),
                            const SizedBox(width: 8),
                            _headerIcon(
                              icon: Icons.info_outline,
                              tooltip: 'About this feeder',
                              onPressed: _showInformation,
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 13),
                    Row(
                      children: [
                        const Text(
                          'Automatic Pet Feeder',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 7),
                        Container(
                          width: 6,
                          height: 6,
                          decoration: const BoxDecoration(
                            color: Color(0xFFE8EEEE),
                            shape: BoxShape.circle,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _buildConnectionStatus(),
                    const SizedBox(height: 88),
                    Padding(
                      padding: const EdgeInsets.only(left: 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'CURRENT TIME',
                            style: TextStyle(color: labelColor, fontSize: 8),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            _formattedCurrentTime,
                            style: const TextStyle(fontSize: 18),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    _buildScheduleCard(),
                    const SizedBox(height: 28),
                    Row(
                      children: [
                        _buildGauge(
                          label: 'FOOD LEVEL',
                          value: foodLevel,
                          color: foodColor,
                        ),
                        const SizedBox(width: 18),
                        _buildGauge(
                          label: 'WATER LEVEL',
                          value: waterLevel,
                          color: waterColor,
                        ),
                      ],
                    ),
                    const SizedBox(height: 48),
                    Row(
                      children: [
                        _buildDispenser(
                          label: 'DISPENSE FOOD',
                          isOn: foodDispensing,
                          onPressed: () => _toggleDispensing(food: true),
                        ),
                        const SizedBox(width: 30),
                        _buildDispenser(
                          label: 'DISPENSE WATER',
                          isOn: waterDispensing,
                          onPressed: () => _toggleDispensing(food: false),
                        ),
                      ],
                    ),
                    const SizedBox(height: 22),
                    _buildCameraCard(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildConnectionStatus() {
    final title = _isLoadingSettings
        ? 'Naglo-load ng settings'
        : _settings == null
        ? 'Hindi pa naka-setup'
        : _isOnline
        ? _isBleConnection
              ? 'ESP32 online — Bluetooth BLE'
              : 'ESP32 online — local Wi-Fi'
        : 'ESP32 offline';
    final color = _isOnline ? const Color(0xFF39C879) : labelColor;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: const Color(0xFF2D3235),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            !_isOnline
                ? Icons.cloud_off_outlined
                : _isBleConnection
                ? Icons.bluetooth_connected
                : Icons.wifi,
            size: 18,
            color: _isOnline ? color : labelColor,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(title, style: TextStyle(color: color, fontSize: 12)),
          ),
          if (_settings != null)
            IconButton(
              tooltip: 'Refresh device status',
              visualDensity: VisualDensity.compact,
              onPressed: () => _refreshDevice(showErrors: true),
              icon: const Icon(Icons.refresh, size: 18),
            ),
          TextButton(
            onPressed: _showSettings,
            child: Text(
              _settings == null ? 'SETUP' : 'EDIT',
              style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildScheduleCard() {
    final hasSchedule = _formattedFeedingTime.isNotEmpty;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF2D3235),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.schedule, color: limeAccent, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'DAILY FEEDING SCHEDULE',
                  style: TextStyle(color: labelColor, fontSize: 9),
                ),
                const SizedBox(height: 4),
                Text(
                  hasSchedule
                      ? 'Every day at $_formattedFeedingTime'
                      : 'Walang naka-set na oras',
                  style: const TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 3),
                Text(
                  _clockSynced
                      ? 'ESP32 clock synced'
                      : 'Kailangan ng ESP32 Wi-Fi/internet para ma-sync ang oras.',
                  style: const TextStyle(color: labelColor, fontSize: 9),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: _scheduleFeeding,
            child: Text(
              hasSchedule ? 'CHANGE' : 'SET TIME',
              style: const TextStyle(fontSize: 9),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCameraCard() {
    final cameraUrl = _settings?.cameraUrl.trim() ?? '';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF2D3235),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.videocam_outlined, color: labelColor, size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'CAMERA (READY FOR FUTURE)',
                  style: TextStyle(fontSize: 11),
                ),
                const SizedBox(height: 4),
                Text(
                  cameraUrl.isEmpty
                      ? 'Hindi pa konektado. I-configure kapag may camera hardware na.'
                      : 'Camera URL saved. Kailangan pa ng compatible camera stream para sa live preview.',
                  style: const TextStyle(color: labelColor, fontSize: 10),
                ),
                if (cameraUrl.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    cameraUrl,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white70, fontSize: 10),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class FeederSetupDialog extends StatefulWidget {
  const FeederSetupDialog({super.key, this.initialSettings});

  final FeederSettings? initialSettings;

  @override
  State<FeederSetupDialog> createState() => _FeederSetupDialogState();
}

class _FeederSetupDialogState extends State<FeederSetupDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _deviceIdController;
  late final TextEditingController _localAddressController;
  late final TextEditingController _localKeyController;
  late final TextEditingController _cameraUrlController;
  late ConnectionMode _mode;
  String? _formError;

  @override
  void initState() {
    super.initState();
    final settings = widget.initialSettings;
    _mode = settings?.mode ?? ConnectionMode.automatic;
    _deviceIdController = TextEditingController(
      text: settings?.deviceId ?? 'pet-feeder-1',
    );
    _localAddressController = TextEditingController(
      text: settings?.localAddress ?? 'http://192.168.1.50',
    );
    _localKeyController = TextEditingController(
      text: settings?.localAccessKey ?? '',
    );
    _cameraUrlController = TextEditingController(
      text: settings?.cameraUrl ?? '',
    );
  }

  @override
  void dispose() {
    _deviceIdController.dispose();
    _localAddressController.dispose();
    _localKeyController.dispose();
    _cameraUrlController.dispose();
    super.dispose();
  }

  void _save() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final settings = FeederSettings(
      deviceId: _deviceIdController.text.trim(),
      mode: _mode,
      localAddress: _localAddressController.text.trim(),
      localAccessKey: _localKeyController.text.trim(),
      cameraUrl: _cameraUrlController.text.trim(),
    );
    try {
      settings.validate();
      Navigator.of(context).pop(settings);
    } on FeederConnectionException catch (error) {
      setState(() => _formError = error.message);
    }
  }

  String? _required(String? value) =>
      value == null || value.trim().isEmpty ? 'Required' : null;

  Widget _field({
    required TextEditingController controller,
    required String label,
    String? hint,
    bool secret = false,
    TextInputType keyboardType = TextInputType.text,
    String? Function(String?)? validator,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: TextFormField(
        controller: controller,
        obscureText: secret,
        autocorrect: !secret,
        enableSuggestions: !secret,
        keyboardType: keyboardType,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          isDense: true,
        ),
        validator: validator,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final needsWifi = _mode != ConnectionMode.ble;

    return AlertDialog(
      backgroundColor: const Color(0xFF2B3033),
      title: const Text('Standalone connection'),
      content: SizedBox(
        width: 440,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Automatic mode tries Bluetooth first, then local Wi-Fi. '
                  'BLE works without internet or a router. Wi-Fi fallback needs the ESP32 IP and shared key.',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
                _field(
                  controller: _deviceIdController,
                  label: 'Device ID',
                  hint: 'pet-feeder-1',
                  validator: _required,
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<ConnectionMode>(
                  initialValue: _mode,
                  decoration: const InputDecoration(
                    labelText: 'Connection mode',
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: ConnectionMode.wifi,
                      child: Text('Local Wi-Fi only'),
                    ),
                    DropdownMenuItem(
                      value: ConnectionMode.ble,
                      child: Text('Bluetooth BLE only'),
                    ),
                    DropdownMenuItem(
                      value: ConnectionMode.automatic,
                      child: Text('Automatic: BLE first, Wi-Fi fallback'),
                    ),
                  ],
                  onChanged: (mode) {
                    if (mode == null) return;
                    setState(() {
                      _mode = mode;
                      _formError = null;
                    });
                  },
                ),
                if (needsWifi) ...[
                  const SizedBox(height: 18),
                  Text(
                    _mode == ConnectionMode.automatic
                        ? 'LOCAL WI-FI FALLBACK'
                        : 'LOCAL WI-FI',
                  ),
                  _field(
                    controller: _localAddressController,
                    label: 'ESP32 address',
                    hint: 'http://192.168.1.50',
                    keyboardType: TextInputType.url,
                    validator: _required,
                  ),
                  _field(
                    controller: _localKeyController,
                    label: 'Shared device key',
                    secret: true,
                    validator: (value) =>
                        value == null || value.trim().length < 16
                        ? 'Use at least 16 characters'
                        : null,
                  ),
                ],
                const SizedBox(height: 18),
                const Text('CAMERA — OPTIONAL FUTURE SETUP'),
                _field(
                  controller: _cameraUrlController,
                  label: 'Camera stream URL',
                  hint: 'https://camera.example/stream',
                  keyboardType: TextInputType.url,
                ),
                if (_formError != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _formError!,
                    style: const TextStyle(
                      color: Color(0xFFFF8A80),
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save connection')),
      ],
    );
  }
}

class _GaugePainter extends CustomPainter {
  const _GaugePainter({required this.value, required this.color});

  final double value;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = math.min((size.width - 18) / 2, 68.0).toDouble();
    final center = Offset(size.width / 2, radius + 5);
    final rect = Rect.fromCircle(center: center, radius: radius);
    final trackPaint = Paint()
      ..color = gaugeTrack
      ..style = PaintingStyle.stroke
      ..strokeWidth = 9
      ..strokeCap = StrokeCap.round;
    final progressPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 9
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(rect, math.pi, math.pi, false, trackPaint);
    if (value > 0) {
      canvas.drawArc(
        rect,
        math.pi,
        math.pi * value / 100,
        false,
        progressPaint,
      );
    }

    final angle = math.pi + math.pi * value / 100;
    final indicator = Offset(
      center.dx + radius * math.cos(angle),
      center.dy + radius * math.sin(angle),
    );
    canvas.drawCircle(indicator, 4.5, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _GaugePainter oldDelegate) {
    return oldDelegate.value != value || oldDelegate.color != color;
  }
}
