import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../controllers/camera_controller.dart';
import '../models/camera_models.dart';

/// Central responsive MJPEG viewport with telemetry overlay and graceful
/// state placeholders for Idle, Connecting/Buffering, Reconnecting, and Error.
class StreamPlayer extends StatelessWidget {
  const StreamPlayer({
    super.key,
    required this.controller,
  });

  final CameraController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final state = controller.connectionState;
        final aspectRatio = controller.aspectRatio;

        return Container(
          decoration: BoxDecoration(
            color: const Color(0xFF0D1219),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _borderColorForState(state),
              width: 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ViewportHeader(controller: controller),
              const Divider(height: 1, thickness: 1, color: Color(0xFF1F2A37)),
              AspectRatio(
                aspectRatio: aspectRatio.ratio,
                child: ColoredBox(
                  color: const Color(0xFF070A0F),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _FrameLayer(
                        frameListenable: controller.currentFrame,
                        connectionState: state,
                      ),
                      _OverlayLayer(
                        controller: controller,
                        state: state,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static Color _borderColorForState(CameraConnectionState state) {
    switch (state) {
      case CameraConnectionState.streaming:
        return const Color(0xFF10B981).withValues(alpha: 0.45);
      case CameraConnectionState.error:
        return const Color(0xFFDC2626).withValues(alpha: 0.55);
      case CameraConnectionState.connecting:
      case CameraConnectionState.reconnecting:
        return const Color(0xFFF59E0B).withValues(alpha: 0.45);
      case CameraConnectionState.idle:
        return const Color(0xFF243040);
    }
  }
}

class _ViewportHeader extends StatelessWidget {
  const _ViewportHeader({required this.controller});

  final CameraController controller;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      child: Row(
        children: [
          const Icon(
            Icons.videocam_outlined,
            size: 16,
            color: Color(0xFF8B949E),
          ),
          const SizedBox(width: 8),
          ValueListenableBuilder<StreamMetrics>(
            valueListenable: controller.metrics,
            builder: (context, metrics, _) {
              final isLive =
                  controller.connectionState == CameraConnectionState.streaming;
              return Expanded(
                child: Text(
                  isLive
                      ? '${metrics.fps.toStringAsFixed(1)} FPS  •  '
                          '${metrics.kbps.toStringAsFixed(0)} kbps  •  '
                          '#${metrics.frameCount}'
                      : 'VIEWPORT  •  ${controller.resolution.label} (${controller.resolution.dimensions})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11.5,
                    color: Color(0xFF9FB0C3),
                    letterSpacing: 0.3,
                  ),
                ),
              );
            },
          ),
          const SizedBox(width: 8),
          _AspectRatioToggle(
            selected: controller.aspectRatio,
            onSelected: controller.setAspectRatio,
          ),
        ],
      ),
    );
  }
}

class _AspectRatioToggle extends StatelessWidget {
  const _AspectRatioToggle({
    required this.selected,
    required this.onSelected,
  });

  final ViewportAspectRatio selected;
  final ValueChanged<ViewportAspectRatio> onSelected;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF151D27),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: const Color(0xFF263241)),
      ),
      padding: const EdgeInsets.all(2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: ViewportAspectRatio.values.map((preset) {
          final isSelected = preset == selected;
          return GestureDetector(
            onTap: () => onSelected(preset),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: isSelected
                    ? const Color(0xFF253244)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                preset.label,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                  color: isSelected
                      ? const Color(0xFFE6EDF3)
                      : const Color(0xFF7D8A99),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

class _FrameLayer extends StatelessWidget {
  const _FrameLayer({
    required this.frameListenable,
    required this.connectionState,
  });

  final ValueNotifier<Uint8List?> frameListenable;
  final CameraConnectionState connectionState;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Uint8List?>(
      valueListenable: frameListenable,
      builder: (context, frameBytes, _) {
        if (frameBytes == null ||
            frameBytes.isEmpty ||
            connectionState == CameraConnectionState.idle) {
          return const SizedBox.shrink();
        }

        return Image.memory(
          frameBytes,
          fit: BoxFit.contain,
          gaplessPlayback: true,
          filterQuality: FilterQuality.low,
          errorBuilder: (context, error, stackTrace) {
            return const Center(
              child: Text(
                'Corrupted JPEG frame skipped',
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  color: Color(0xFFF59E0B),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _OverlayLayer extends StatelessWidget {
  const _OverlayLayer({
    required this.controller,
    required this.state,
  });

  final CameraController controller;
  final CameraConnectionState state;

  @override
  Widget build(BuildContext context) {
    switch (state) {
      case CameraConnectionState.idle:
        return _IdlePlaceholder(
          endpointPreview: _safePreview(controller),
        );

      case CameraConnectionState.connecting:
        return const _BufferingOverlay(
          title: 'CONNECTING TO STREAM',
          subtitle: 'Opening multipart/x-mixed-replace socket…',
        );

      case CameraConnectionState.reconnecting:
        return _BufferingOverlay(
          title: 'RECONNECTING',
          subtitle:
              'Attempt ${controller.reconnectAttempt}/${controller.maxReconnectAttempts} — restoring MJPEG feed…',
        );

      case CameraConnectionState.streaming:
        return ValueListenableBuilder<Uint8List?>(
          valueListenable: controller.currentFrame,
          builder: (context, frame, _) {
            if (frame == null) {
              return const _BufferingOverlay(
                title: 'BUFFERING FIRST FRAME',
                subtitle: 'Connected — waiting for JPEG payload…',
              );
            }
            return const SizedBox.shrink();
          },
        );

      case CameraConnectionState.error:
        return _ErrorOverlay(
          message: controller.errorMessage ?? 'Unknown stream failure.',
          onRetry: controller.retry,
        );
    }
  }

  static String _safePreview(CameraController controller) {
    try {
      return controller.currentEndpointConfig.buildStreamUri().toString();
    } catch (_) {
      return '${controller.hostInput}${controller.pathInput}';
    }
  }
}

class _IdlePlaceholder extends StatelessWidget {
  const _IdlePlaceholder({required this.endpointPreview});

  final String endpointPreview;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF111822),
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFF243040)),
              ),
              child: const Icon(
                Icons.sensors_off_rounded,
                size: 26,
                color: Color(0xFF6E7681),
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'STREAM DISCONNECTED',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.0,
                color: Color(0xFFC9D1D9),
              ),
            ),
            const SizedBox(height: 5),
            Text(
              endpointPreview,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 11.5,
                color: Color(0xFF7D8590),
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Tap Connect to initiate live MJPEG feed',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: Color(0xFF6E7681),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BufferingOverlay extends StatelessWidget {
  const _BufferingOverlay({
    required this.title,
    required this.subtitle,
  });

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xCC070A0F),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 30,
                height: 30,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: Color(0xFFF59E0B),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.9,
                  color: Color(0xFFFBBF24),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12,
                  color: Color(0xFF9FB0C3),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ErrorOverlay extends StatelessWidget {
  const _ErrorOverlay({
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xEB0B0F15),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  size: 28,
                  color: Color(0xFFEF4444),
                ),
                const SizedBox(height: 8),
                const Text(
                  'STREAM CONNECTION FAILED',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.9,
                    color: Color(0xFFFCA5A5),
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF161B22),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: const Color(0xFFDC2626).withValues(alpha: 0.4),
                    ),
                  ),
                  child: SelectableText(
                    message,
                    textAlign: TextAlign.center,
                    maxLines: 4,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                      color: Color(0xFFE6EDF3),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Retry Connection'),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFDC2626),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 10,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
