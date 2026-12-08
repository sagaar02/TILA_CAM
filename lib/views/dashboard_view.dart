import 'package:flutter/material.dart';

import '../controllers/camera_controller.dart';
import '../models/camera_models.dart';
import '../widgets/stream_player.dart';

/// Primary dark technical dashboard for configuring, viewing, and controlling
/// an AI-Thinker ESP32-CAM over local Wi-Fi.
class DashboardView extends StatefulWidget {
  const DashboardView({
    super.key,
    required this.controller,
  });

  final CameraController controller;

  @override
  State<DashboardView> createState() => _DashboardViewState();
}

class _DashboardViewState extends State<DashboardView> {
  late final TextEditingController _hostController;
  late final TextEditingController _pathController;

  @override
  void initState() {
    super.initState();
    _hostController = TextEditingController(text: widget.controller.hostInput);
    _pathController = TextEditingController(text: widget.controller.pathInput);
  }

  @override
  void dispose() {
    _hostController.dispose();
    _pathController.dispose();
    super.dispose();
  }

  void _syncInputs() {
    widget.controller.updateEndpointInputs(
      host: _hostController.text,
      path: _pathController.text,
    );
  }

  Future<void> _handleToggleConnection() async {
    FocusScope.of(context).unfocus();
    await widget.controller.toggleConnection(
      host: _hostController.text,
      path: _pathController.text,
    );
  }

  Future<void> _handleToggleFlash() async {
    _syncInputs();
    try {
      await widget.controller.toggleFlash();
      if (!mounted) return;
      _showNotice(
        widget.controller.isFlashOn
            ? 'Flash LED ON (intensity: ${widget.controller.ledIntensity})'
            : 'Flash LED OFF',
      );
    } catch (error) {
      if (!mounted) return;
      _showNotice('Flash command failed: $error', isError: true);
    }
  }

  Future<void> _handleResolutionChange(CameraResolution? next) async {
    if (next == null) return;
    _syncInputs();
    try {
      await widget.controller.setResolution(next);
      if (!mounted) return;
      _showNotice('Resolution set to ${next.label} (${next.dimensions})');
    } catch (error) {
      if (!mounted) return;
      _showNotice('Resolution command failed: $error', isError: true);
    }
  }

  Future<void> _handleCaptureSnapshot() async {
    try {
      final result = await widget.controller.captureSnapshot();
      if (!mounted) return;
      final kb = (result.byteLength / 1024).toStringAsFixed(1);
      _showNotice('Snapshot saved ($kb KB): ${result.filePath}');
    } catch (error) {
      if (!mounted) return;
      _showNotice('Snapshot failed: $error', isError: true);
    }
  }

  void _showNotice(String message, {bool isError = false}) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: const TextStyle(
            fontFamily: 'monospace',
            fontSize: 12,
            color: Color(0xFFE6EDF3),
          ),
        ),
        backgroundColor:
            isError ? const Color(0xFF7F1D1D) : const Color(0xFF1A2433),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(
            color: isError
                ? const Color(0xFFEF4444)
                : const Color(0xFF2B394B),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0E14),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final scrollableMainContent = Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 920),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _ConfigurationCard(
                        hostController: _hostController,
                        pathController: _pathController,
                        connectionState: widget.controller.connectionState,
                        isActiveSession: widget.controller.isActiveSession,
                        onHostChanged: (value) => widget.controller
                            .updateEndpointInputs(host: value),
                        onPathChanged: (value) => widget.controller
                            .updateEndpointInputs(path: value),
                        onToggleConnection: _handleToggleConnection,
                      ),
                      const SizedBox(height: 14),
                      StreamPlayer(controller: widget.controller),
                    ],
                  ),
                ),
              ),
            );

            final controlPanel = _HardwareControlPanel(
              controller: widget.controller,
              onToggleFlash: _handleToggleFlash,
              onResolutionChanged: _handleResolutionChange,
              onCaptureSnapshot: _handleCaptureSnapshot,
            );

            return LayoutBuilder(
              builder: (context, constraints) {
                // Keep the bottom bar pinned on normal viewports, and fold
                // everything into one scroll container on short/landscape or
                // keyboard-constrained screens to prevent bottom overflows.
                if (constraints.maxHeight < 480) {
                  return SingleChildScrollView(
                    physics: const ClampingScrollPhysics(),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        scrollableMainContent,
                        controlPanel,
                      ],
                    ),
                  );
                }

                return Column(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        physics: const ClampingScrollPhysics(),
                        child: scrollableMainContent,
                      ),
                    ),
                    controlPanel,
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class _ConfigurationCard extends StatelessWidget {
  const _ConfigurationCard({
    required this.hostController,
    required this.pathController,
    required this.connectionState,
    required this.isActiveSession,
    required this.onHostChanged,
    required this.onPathChanged,
    required this.onToggleConnection,
  });

  final TextEditingController hostController;
  final TextEditingController pathController;
  final CameraConnectionState connectionState;
  final bool isActiveSession;
  final ValueChanged<String> onHostChanged;
  final ValueChanged<String> onPathChanged;
  final VoidCallback onToggleConnection;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF111720),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF222D3B)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: const Color(0xFF17212E),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFF283546)),
                ),
                child: const Icon(
                  Icons.memory_rounded,
                  size: 18,
                  color: Color(0xFF60A5FA),
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'ESP32-CAM MONITOR',
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.8,
                        color: Color(0xFFE6EDF3),
                      ),
                    ),
                    Text(
                      'AI-Thinker OV2640 • MJPEG Telemetry',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Color(0xFF8B949E),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _ConnectionStatusChip(state: connectionState),
            ],
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth >= 600;
              final hostField = TextField(
                controller: hostController,
                enabled: !isActiveSession,
                onChanged: onHostChanged,
                keyboardType: TextInputType.url,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 13,
                  color: Color(0xFFE6EDF3),
                ),
                decoration: _inputDecoration(
                  label: 'ESP32 / Host IP',
                  hint: '10.0.2.2:8081',
                  icon: Icons.lan_outlined,
                ),
              );

              final pathField = TextField(
                controller: pathController,
                enabled: !isActiveSession,
                onChanged: onPathChanged,
                keyboardType: TextInputType.url,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 13,
                  color: Color(0xFFE6EDF3),
                ),
                decoration: _inputDecoration(
                  label: 'Port & Path',
                  hint: '/stream',
                  icon: Icons.route_outlined,
                ),
              );

              final toggleButton = SizedBox(
                height: 48,
                child: FilledButton.icon(
                  onPressed: onToggleConnection,
                  icon: Icon(
                    isActiveSession
                        ? Icons.stop_circle_outlined
                        : Icons.play_arrow_rounded,
                    size: 19,
                  ),
                  label: Text(
                    isActiveSession ? 'Disconnect' : 'Connect',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: isActiveSession
                        ? const Color(0xFF283241)
                        : const Color(0xFF2563EB),
                    foregroundColor: const Color(0xFFF8FAFC),
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: isActiveSession
                          ? const BorderSide(color: Color(0xFF3E4C60))
                          : BorderSide.none,
                    ),
                  ),
                ),
              );

              if (isWide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 5, child: hostField),
                    const SizedBox(width: 10),
                    Expanded(flex: 4, child: pathField),
                    const SizedBox(width: 10),
                    toggleButton,
                  ],
                );
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(flex: 3, child: hostField),
                      const SizedBox(width: 10),
                      Expanded(flex: 2, child: pathField),
                    ],
                  ),
                  const SizedBox(height: 10),
                  toggleButton,
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  static InputDecoration _inputDecoration({
    required String label,
    required String hint,
    required IconData icon,
  }) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      isDense: true,
      filled: true,
      fillColor: const Color(0xFF161E29),
      prefixIcon: Icon(icon, size: 17, color: const Color(0xFF7D8A99)),
      labelStyle: const TextStyle(fontSize: 12, color: Color(0xFF8B949E)),
      hintStyle: const TextStyle(
        fontFamily: 'monospace',
        fontSize: 12.5,
        color: Color(0xFF4D5764),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: Color(0xFF263242)),
      ),
      disabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: Color(0xFF1D2633)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: Color(0xFF3B82F6), width: 1.4),
      ),
    );
  }
}

class _ConnectionStatusChip extends StatelessWidget {
  const _ConnectionStatusChip({required this.state});

  final CameraConnectionState state;

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (state) {
      CameraConnectionState.idle => ('Disconnected', const Color(0xFF8B949E)),
      CameraConnectionState.connecting => ('Connecting', const Color(0xFFF59E0B)),
      CameraConnectionState.reconnecting =>
        ('Reconnecting', const Color(0xFFF59E0B)),
      CameraConnectionState.streaming => ('Live', const Color(0xFF10B981)),
      CameraConnectionState.error => ('Error', const Color(0xFFDC2626)),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _HardwareControlPanel extends StatelessWidget {
  const _HardwareControlPanel({
    required this.controller,
    required this.onToggleFlash,
    required this.onResolutionChanged,
    required this.onCaptureSnapshot,
  });

  final CameraController controller;
  final VoidCallback onToggleFlash;
  final ValueChanged<CameraResolution?> onResolutionChanged;
  final VoidCallback onCaptureSnapshot;

  @override
  Widget build(BuildContext context) {
    final isFlashOn = controller.isFlashOn;
    final isSending = controller.isSendingCommand;

    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: Color(0xFF111720),
        border: Border(
          top: BorderSide(color: Color(0xFF222D3B)),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Flash LED toggle
              OutlinedButton.icon(
                onPressed: isSending ? null : onToggleFlash,
                icon: Icon(
                  isFlashOn
                      ? Icons.flashlight_on_rounded
                      : Icons.flashlight_off_rounded,
                  size: 18,
                  color: isFlashOn
                      ? const Color(0xFFFBBF24)
                      : const Color(0xFF9FB0C3),
                ),
                label: Text(
                  isFlashOn ? 'Flash ON' : 'Flash OFF',
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: isFlashOn
                        ? const Color(0xFFFDE68A)
                        : const Color(0xFFD0D7DE),
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  backgroundColor: isFlashOn
                      ? const Color(0xFFF59E0B).withValues(alpha: 0.14)
                      : const Color(0xFF161E29),
                  side: BorderSide(
                    color: isFlashOn
                        ? const Color(0xFFF59E0B).withValues(alpha: 0.6)
                        : const Color(0xFF283444),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),

              // Resolution dropdown selector
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: const Color(0xFF161E29),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF283444)),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<CameraResolution>(
                    value: controller.resolution,
                    dropdownColor: const Color(0xFF161E29),
                    icon: const Icon(
                      Icons.expand_more_rounded,
                      color: Color(0xFF8B949E),
                      size: 18,
                    ),
                    onChanged: isSending ? null : onResolutionChanged,
                    items: CameraResolution.values.map((res) {
                      return DropdownMenuItem<CameraResolution>(
                        value: res,
                        child: Text(
                          '${res.label} (${res.dimensions})',
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12.5,
                            color: Color(0xFFE6EDF3),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),

              // Single-frame snapshot button
              ValueListenableBuilder(
                valueListenable: controller.currentFrame,
                builder: (context, frame, _) {
                  final hasFrame = frame != null && frame.isNotEmpty;
                  return FilledButton.icon(
                    onPressed: hasFrame ? onCaptureSnapshot : null,
                    icon: const Icon(Icons.camera_alt_outlined, size: 18),
                    label: const Text(
                      'Snapshot',
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF10B981),
                      disabledBackgroundColor: const Color(0xFF1A222D),
                      foregroundColor: const Color(0xFF04130D),
                      disabledForegroundColor: const Color(0xFF546070),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
