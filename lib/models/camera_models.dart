import 'dart:typed_data';

/// Connection lifecycle states for the ESP32-CAM MJPEG stream.
enum CameraConnectionState {
  idle,
  connecting,
  streaming,
  error,
  reconnecting,
}

/// Supported OV2640 sensor resolutions matching ESP32 CameraWebServer
/// `framesize_t` enum values in `esp_camera.h` / `sensor.h`.
enum CameraResolution {
  qvga(id: 5, label: 'QVGA', dimensions: '320×240'),
  vga(id: 8, label: 'VGA', dimensions: '640×480'),
  svga(id: 9, label: 'SVGA', dimensions: '800×600');

  const CameraResolution({
    required this.id,
    required this.label,
    required this.dimensions,
  });

  /// Numeric `framesize` value expected by `/control?var=framesize&val=<id>`.
  final int id;

  /// Short human-readable label.
  final String label;

  /// Pixel dimensions for display in the control panel.
  final String dimensions;
}

/// Viewport aspect ratio presets for the central live stream container.
enum ViewportAspectRatio {
  fourByThree(ratio: 4 / 3, label: '4:3'),
  sixteenByNine(ratio: 16 / 9, label: '16:9');

  const ViewportAspectRatio({
    required this.ratio,
    required this.label,
  });

  final double ratio;
  final String label;
}

/// Real-time telemetry metrics emitted by the MJPEG stream consumer.
class StreamMetrics {
  const StreamMetrics({
    this.fps = 0.0,
    this.frameCount = 0,
    this.kbps = 0.0,
    this.lastFrameTimestamp,
  });

  final double fps;
  final int frameCount;
  final double kbps;
  final DateTime? lastFrameTimestamp;

  static const empty = StreamMetrics();

  StreamMetrics copyWith({
    double? fps,
    int? frameCount,
    double? kbps,
    DateTime? lastFrameTimestamp,
  }) {
    return StreamMetrics(
      fps: fps ?? this.fps,
      frameCount: frameCount ?? this.frameCount,
      kbps: kbps ?? this.kbps,
      lastFrameTimestamp: lastFrameTimestamp ?? this.lastFrameTimestamp,
    );
  }
}

/// Immutable parsed endpoint configuration for stream and control HTTP calls.
class CameraEndpointConfig {
  const CameraEndpointConfig({
    required this.host,
    required this.streamPort,
    required this.controlPort,
    required this.streamPath,
  });

  /// Default ESP32-CAM CameraWebServer stream port.
  static const int defaultEspStreamPort = 81;

  /// Default ESP32-CAM CameraWebServer HTTP control port.
  static const int defaultEspControlPort = 80;

  final String host;
  final int streamPort;
  final int controlPort;
  final String streamPath;

  /// Parses user-entered host (e.g. `10.0.2.2:8081`, `192.168.1.15:8081/`, or
  /// `192.168.1.50`) and port/path (e.g. `/stream`, `:81/stream`, `8081/`, or
  /// `8081/stream`) into validated stream and control endpoints.
  factory CameraEndpointConfig.parse({
    required String hostInput,
    required String portAndPathInput,
  }) {
    var cleanHost = hostInput.trim();
    cleanHost = cleanHost.replaceFirst(
      RegExp(r'^https?://', caseSensitive: false),
      '',
    );

    if (cleanHost.isEmpty) {
      throw const FormatException('Host IP address cannot be empty.');
    }

    // Separate any accidental path or trailing slashes attached to hostInput
    // (e.g. "192.168.1.15:8081/" or "192.168.1.15:8081/stream").
    String? embeddedHostPath;
    final slashIndex = cleanHost.indexOf('/');
    if (slashIndex != -1) {
      final rawEmbedded = cleanHost.substring(slashIndex).trim();
      cleanHost = cleanHost.substring(0, slashIndex).trim();
      final sanitizedEmbedded = rawEmbedded.replaceAll(RegExp(r'/+$'), '');
      if (sanitizedEmbedded.isNotEmpty) {
        embeddedHostPath = sanitizedEmbedded.startsWith('/')
            ? sanitizedEmbedded
            : '/$sanitizedEmbedded';
      }
    }

    String host = cleanHost;
    int? hostPort;

    final colonIndex = cleanHost.lastIndexOf(':');
    if (colonIndex != -1 && !cleanHost.contains(']')) {
      final potentialHost = cleanHost.substring(0, colonIndex).trim();
      final potentialPort =
          cleanHost.substring(colonIndex + 1).replaceAll(RegExp(r'/+$'), '').trim();

      if (potentialPort.isNotEmpty) {
        final parsed = int.tryParse(potentialPort);
        if (parsed == null || parsed < 1 || parsed > 65535) {
          throw FormatException('Invalid port "$potentialPort" in host address.');
        }
        hostPort = parsed;
      }
      host = potentialHost;
    }

    if (host.isEmpty) {
      throw const FormatException('Host IP address cannot be empty.');
    }

    var cleanPathPart = portAndPathInput.trim();
    int? pathPort;
    String streamPath = embeddedHostPath ?? '/stream';

    if (cleanPathPart.isNotEmpty) {
      // Normalize leading colons/slashes like ":8081/stream", "/8081/", "8081/".
      final portPrefixMatch =
          RegExp(r'^[:/]*(\d+)(?:/(.*))?$').firstMatch(cleanPathPart);
      if (portPrefixMatch != null) {
        final portToken = portPrefixMatch.group(1)!;
        final parsed = int.tryParse(portToken);
        if (parsed == null || parsed < 1 || parsed > 65535) {
          throw FormatException('Invalid port "$portToken" in stream path.');
        }
        pathPort = parsed;

        final remainder =
            (portPrefixMatch.group(2) ?? '').replaceAll(RegExp(r'^/+|/+$'), '');
        if (remainder.isNotEmpty) {
          streamPath = '/$remainder';
        }
      } else {
        final trimmedPath =
            cleanPathPart.replaceAll(RegExp(r'^[:/]+|/+$'), '');
        if (trimmedPath.isNotEmpty) {
          streamPath = '/$trimmedPath';
        }
      }
    }

    final resolvedStreamPort = pathPort ?? hostPort ?? defaultEspStreamPort;
    // Standard AI-Thinker CameraWebServer exposes /stream on :81 and /control on :80.
    // Mock servers or custom single-port proxies (e.g. :8081) serve both on the same port.
    final resolvedControlPort = resolvedStreamPort == defaultEspStreamPort
        ? defaultEspControlPort
        : resolvedStreamPort;

    return CameraEndpointConfig(
      host: host,
      streamPort: resolvedStreamPort,
      controlPort: resolvedControlPort,
      streamPath: streamPath,
    );
  }

  /// Builds the full MJPEG stream URI (e.g. `http://10.0.2.2:8081/stream`).
  Uri buildStreamUri() {
    return Uri(
      scheme: 'http',
      host: host,
      port: streamPort,
      path: streamPath,
    );
  }

  /// Builds the ESP32-CAM `/control` endpoint URI.
  Uri buildControlUri({
    required String variable,
    required int value,
  }) {
    return Uri(
      scheme: 'http',
      host: host,
      port: controlPort,
      path: '/control',
      queryParameters: <String, String>{
        'var': variable,
        'val': value.toString(),
      },
    );
  }
}

/// Snapshot metadata returned after persisting a JPEG frame to disk.
class SnapshotResult {
  const SnapshotResult({
    required this.filePath,
    required this.byteLength,
    required this.capturedAt,
  });

  final String filePath;
  final int byteLength;
  final DateTime capturedAt;
}

/// Callback signature for decoded JPEG frames emitted by the stream service.
typedef FrameCallback = void Function(Uint8List jpegBytes);
