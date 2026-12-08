import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../models/camera_models.dart';
import '../services/mjpeg_stream_service.dart';

/// Signature for resolving the directory where frame snapshots are saved.
typedef SnapshotDirectoryProvider = Future<Directory> Function();

/// Central state coordinator for the ESP32-CAM dashboard.
///
/// Separates low-frequency lifecycle/control state ([ChangeNotifier]) from
/// high-frequency frame buffer updates ([currentFrame] and [metrics]) so
/// video rendering does not rebuild unrelated dashboard widgets.
class CameraController extends ChangeNotifier {
  CameraController({
    MjpegStreamService? streamService,
    http.Client Function()? controlClientFactory,
    SnapshotDirectoryProvider? snapshotDirectoryProvider,
    this.maxReconnectAttempts = 3,
    String initialHost = '10.0.2.2:8081',
    String initialPath = '/stream',
  })  : _streamService = streamService ?? MjpegStreamService(),
        _controlClientFactory = controlClientFactory ?? http.Client.new,
        _snapshotDirectoryProvider =
            snapshotDirectoryProvider ?? getTemporaryDirectory,
        _hostInput = initialHost,
        _pathInput = initialPath;

  final MjpegStreamService _streamService;
  final http.Client Function() _controlClientFactory;
  final SnapshotDirectoryProvider _snapshotDirectoryProvider;
  final int maxReconnectAttempts;

  /// High-frequency JPEG frame notifier consumed directly by [StreamPlayer].
  final ValueNotifier<Uint8List?> currentFrame = ValueNotifier<Uint8List?>(null);

  /// Real-time FPS / frame count / bandwidth telemetry notifier.
  final ValueNotifier<StreamMetrics> metrics =
      ValueNotifier<StreamMetrics>(StreamMetrics.empty);

  CameraConnectionState _connectionState = CameraConnectionState.idle;
  CameraConnectionState get connectionState => _connectionState;

  String _hostInput;
  String get hostInput => _hostInput;

  String _pathInput;
  String get pathInput => _pathInput;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  int _reconnectAttempt = 0;
  int get reconnectAttempt => _reconnectAttempt;

  bool _isFlashOn = false;
  bool get isFlashOn => _isFlashOn;

  int _ledIntensity = 0;
  int get ledIntensity => _ledIntensity;

  CameraResolution _resolution = CameraResolution.vga;
  CameraResolution get resolution => _resolution;

  ViewportAspectRatio _aspectRatio = ViewportAspectRatio.fourByThree;
  ViewportAspectRatio get aspectRatio => _aspectRatio;

  bool _isSendingCommand = false;
  bool get isSendingCommand => _isSendingCommand;

  int _sessionId = 0;
  bool _manualDisconnect = false;
  bool _disposed = false;

  // Telemetry window counters.
  int _totalFrames = 0;
  int _windowFrames = 0;
  int _windowBytes = 0;
  DateTime _windowStart = DateTime.now();

  /// Returns true when the stream is actively connecting, live, or reconnecting.
  bool get isActiveSession =>
      _connectionState == CameraConnectionState.connecting ||
      _connectionState == CameraConnectionState.streaming ||
      _connectionState == CameraConnectionState.reconnecting;

  /// Parses current inputs into a validated [CameraEndpointConfig].
  CameraEndpointConfig get currentEndpointConfig => CameraEndpointConfig.parse(
        hostInput: _hostInput,
        portAndPathInput: _pathInput,
      );

  void updateEndpointInputs({String? host, String? path}) {
    if (host != null) _hostInput = host;
    if (path != null) _pathInput = path;
  }

  void setAspectRatio(ViewportAspectRatio ratio) {
    if (_aspectRatio == ratio) return;
    _aspectRatio = ratio;
    notifyListeners();
  }

  /// Toggles between connected and disconnected states.
  Future<void> toggleConnection({String? host, String? path}) async {
    if (isActiveSession) {
      await disconnect();
    } else {
      await connect(host: host, path: path);
    }
  }

  /// Initiates an MJPEG stream session using the configured host and path.
  Future<void> connect({String? host, String? path}) async {
    updateEndpointInputs(host: host, path: path);

    final CameraEndpointConfig endpoint;
    try {
      endpoint = currentEndpointConfig;
    } on FormatException catch (e) {
      _sessionId++;
      _setState(
        CameraConnectionState.error,
        errorMessage: e.message,
      );
      return;
    }

    final activeSession = ++_sessionId;
    _manualDisconnect = false;
    _reconnectAttempt = 0;
    _errorMessage = null;
    _resetMetrics();
    _setState(CameraConnectionState.connecting);

    unawaited(_runSessionLoop(activeSession, endpoint.buildStreamUri()));
  }

  /// Stops the stream and transitions cleanly to [CameraConnectionState.idle].
  Future<void> disconnect() async {
    _manualDisconnect = true;
    _sessionId++;
    await _streamService.stop();
    if (_disposed) return;

    _reconnectAttempt = 0;
    _errorMessage = null;
    currentFrame.value = null;
    _resetMetrics();
    _setState(CameraConnectionState.idle);
  }

  /// Retries connecting after an error.
  Future<void> retry() => connect();

  Future<void> _runSessionLoop(int sessionId, Uri streamUri) async {
    var hadConnectedBefore = false;

    while (!_disposed && !_manualDisconnect && sessionId == _sessionId) {
      try {
        await _streamService.start(
          streamUri: streamUri,
          onConnected: () {
            if (_disposed || sessionId != _sessionId) return;
            hadConnectedBefore = true;
            _reconnectAttempt = 0;
            _errorMessage = null;
            _setState(CameraConnectionState.streaming);
          },
          onFrame: (bytes) {
            if (_disposed || sessionId != _sessionId) return;
            _handleIncomingFrame(bytes);
          },
        );
        // start() normally completes with an error if the remote side drops;
        // if it returns normally without manual disconnect, treat as EOF.
        if (_manualDisconnect || sessionId != _sessionId || _disposed) {
          return;
        }
        throw const MjpegStreamException('Stream terminated by remote host.');
      } catch (error) {
        if (_manualDisconnect || sessionId != _sessionId || _disposed) {
          return;
        }

        final exactError = error.toString();

        // Only auto-reconnect if we previously established a stream and still
        // have retry budget remaining. Immediate connect failures surface
        // directly so the user sees the socket/HTTP error immediately.
        if (hadConnectedBefore && _reconnectAttempt < maxReconnectAttempts) {
          _reconnectAttempt++;
          _setState(
            CameraConnectionState.reconnecting,
            errorMessage: exactError,
          );
          final delaySeconds = 1 << (_reconnectAttempt - 1);
          await Future<void>.delayed(Duration(seconds: delaySeconds));
          continue;
        }

        _setState(
          CameraConnectionState.error,
          errorMessage: exactError,
        );
        return;
      }
    }
  }

  void _handleIncomingFrame(Uint8List bytes) {
    currentFrame.value = bytes;

    _totalFrames++;
    _windowFrames++;
    _windowBytes += bytes.length;

    final now = DateTime.now();
    final elapsedMs = now.difference(_windowStart).inMilliseconds;

    if (elapsedMs >= 1000) {
      final elapsedSec = elapsedMs / 1000.0;
      final fps = _windowFrames / elapsedSec;
      final kbps = (_windowBytes * 8) / 1000.0 / elapsedSec;

      metrics.value = StreamMetrics(
        fps: fps,
        frameCount: _totalFrames,
        kbps: kbps,
        lastFrameTimestamp: now,
      );

      _windowFrames = 0;
      _windowBytes = 0;
      _windowStart = now;
    } else {
      metrics.value = metrics.value.copyWith(
        frameCount: _totalFrames,
        lastFrameTimestamp: now,
      );
    }
  }

  void _resetMetrics() {
    _totalFrames = 0;
    _windowFrames = 0;
    _windowBytes = 0;
    _windowStart = DateTime.now();
    metrics.value = StreamMetrics.empty;
  }

  /// Toggles the onboard AI-Thinker ESP32-CAM GPIO4 flash LED (`0` <-> `255`).
  Future<void> toggleFlash() async {
    final targetIntensity = _isFlashOn ? 0 : 255;
    await setLedIntensity(targetIntensity);
  }

  /// Dispatches `GET http://<IP>/control?var=led_intensity&val=<0-255>`.
  Future<void> setLedIntensity(int intensity) async {
    final clamped = intensity.clamp(0, 255);
    await _sendControlCommand(variable: 'led_intensity', value: clamped);
    _ledIntensity = clamped;
    _isFlashOn = clamped > 0;
    notifyListeners();
  }

  /// Dispatches `GET http://<IP>/control?var=framesize&val=<framesize_t>`.
  Future<void> setResolution(CameraResolution newResolution) async {
    await _sendControlCommand(variable: 'framesize', value: newResolution.id);
    _resolution = newResolution;
    notifyListeners();
  }

  Future<void> _sendControlCommand({
    required String variable,
    required int value,
  }) async {
    final endpoint = currentEndpointConfig;
    final controlUri = endpoint.buildControlUri(
      variable: variable,
      value: value,
    );

    _isSendingCommand = true;
    notifyListeners();

    final client = _controlClientFactory();
    try {
      final response = await client.get(controlUri).timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          throw TimeoutException(
            'Control command timed out ($controlUri)',
          );
        },
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'HTTP ${response.statusCode} from $controlUri',
          uri: controlUri,
        );
      }
    } finally {
      client.close();
      if (!_disposed) {
        _isSendingCommand = false;
        notifyListeners();
      }
    }
  }

  /// Captures the latest rendered JPEG frame and writes it to the device's
  /// temporary snapshot directory via `path_provider`.
  Future<SnapshotResult> captureSnapshot() async {
    final frameBytes = currentFrame.value;
    if (frameBytes == null || frameBytes.isEmpty) {
      throw StateError('No live frame is available to capture.');
    }

    final baseDir = await _snapshotDirectoryProvider();
    final snapshotsDir = Directory('${baseDir.path}${Platform.pathSeparator}snapshots');
    if (!await snapshotsDir.exists()) {
      await snapshotsDir.create(recursive: true);
    }

    final now = DateTime.now();
    final stamp = _formatTimestamp(now);
    final fileName = 'esp32_cam_$stamp.jpg';
    final filePath = '${snapshotsDir.path}${Platform.pathSeparator}$fileName';

    final file = File(filePath);
    await file.writeAsBytes(frameBytes, flush: true);

    return SnapshotResult(
      filePath: filePath,
      byteLength: frameBytes.length,
      capturedAt: now,
    );
  }

  static String _formatTimestamp(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    String three(int n) => n.toString().padLeft(3, '0');
    return '${dt.year}${two(dt.month)}${two(dt.day)}_'
        '${two(dt.hour)}${two(dt.minute)}${two(dt.second)}_${three(dt.millisecond)}';
  }

  void _setState(
    CameraConnectionState next, {
    String? errorMessage,
  }) {
    if (_disposed) return;
    _connectionState = next;
    _errorMessage = errorMessage;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sessionId++;
    unawaited(_streamService.dispose());
    currentFrame.dispose();
    metrics.dispose();
    super.dispose();
  }
}
