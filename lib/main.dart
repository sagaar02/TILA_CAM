import 'package:flutter/material.dart';

import 'controllers/camera_controller.dart';
import 'views/dashboard_view.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const Esp32CamMonitorApp());
}

/// Root application widget configuring the dark technical theme and managing
/// the lifetime of [CameraController].
class Esp32CamMonitorApp extends StatefulWidget {
  const Esp32CamMonitorApp({
    super.key,
    this.controller,
  });

  /// Optional controller injection for widget/integration testing.
  final CameraController? controller;

  @override
  State<Esp32CamMonitorApp> createState() => _Esp32CamMonitorAppState();
}

class _Esp32CamMonitorAppState extends State<Esp32CamMonitorApp> {
  late final CameraController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? CameraController();
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ESP32-CAM Monitor',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0A0E14),
        colorScheme: const ColorScheme.dark(
          surface: Color(0xFF111720),
          primary: Color(0xFF3B82F6),
          secondary: Color(0xFF10B981),
          error: Color(0xFFDC2626),
        ),
      ),
      home: DashboardView(controller: _controller),
    );
  }
}
