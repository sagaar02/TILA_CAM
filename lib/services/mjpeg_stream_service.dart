import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Exception thrown when an MJPEG HTTP stream fails or returns an invalid status.
class MjpegStreamException implements Exception {
  const MjpegStreamException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Signature for creating an [http.Client], enabling dependency injection in tests.
typedef HttpClientFactory = http.Client Function();

/// Expandable MJPEG stream consumer supporting `multipart/x-mixed-replace`
/// (standard AI-Thinker ESP32-CAM CameraWebServer) as well as raw SOI/EOI-delimited
/// MJPEG byte streams.
class MjpegStreamService {
  MjpegStreamService({
    HttpClientFactory? clientFactory,
    this.connectTimeout = const Duration(seconds: 8),
    this.frameTimeout = const Duration(seconds: 6),
    this.maxBufferBytes = 2 * 1024 * 1024,
  }) : _clientFactory = clientFactory ?? http.Client.new;

  final HttpClientFactory _clientFactory;
  final Duration connectTimeout;
  final Duration frameTimeout;
  final int maxBufferBytes;

  http.Client? _activeClient;
  StreamSubscription<List<int>>? _subscription;
  Timer? _watchdogTimer;
  bool _disposed = false;

  /// Opens a streaming HTTP GET connection to [streamUri] and emits each
  /// complete JPEG frame as a [Uint8List].
  ///
  /// The returned [Future] completes when the stream ends gracefully or fails
  /// with the underlying socket, timeout, or HTTP exception.
  Future<void> start({
    required Uri streamUri,
    required void Function(Uint8List frameBytes) onFrame,
    void Function()? onConnected,
  }) async {
    await stop();
    if (_disposed) return;

    final client = _clientFactory();
    _activeClient = client;

    final request = http.Request('GET', streamUri)
      ..headers['Accept'] = 'multipart/x-mixed-replace, image/jpeg, */*'
      ..headers['Connection'] = 'keep-alive';

    final http.StreamedResponse response;
    try {
      response = await client.send(request).timeout(
        connectTimeout,
        onTimeout: () {
          throw TimeoutException(
            'Connection timed out after ${connectTimeout.inSeconds}s ($streamUri)',
          );
        },
      );
    } catch (error) {
      await stop();
      rethrow;
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      await stop();
      throw MjpegStreamException(
        'HTTP ${response.statusCode} ${response.reasonPhrase ?? ''} from $streamUri'.trim(),
      );
    }

    final boundary = _extractBoundary(response.headers['content-type']);
    final parser = MjpegFrameParser(
      boundary: boundary,
      maxBufferBytes: maxBufferBytes,
    );

    onConnected?.call();

    final completer = Completer<void>();

    void resetWatchdog() {
      _watchdogTimer?.cancel();
      _watchdogTimer = Timer(frameTimeout, () {
        if (!completer.isCompleted) {
          completer.completeError(
            TimeoutException(
              'Stream stalled: no frames received for ${frameTimeout.inSeconds}s',
            ),
          );
        }
      });
    }

    resetWatchdog();

    _subscription = response.stream.listen(
      (chunk) {
        if (completer.isCompleted) return;
        try {
          final frames = parser.addChunk(chunk);
          if (frames.isNotEmpty) {
            resetWatchdog();
            for (final frame in frames) {
              onFrame(frame);
            }
          }
        } catch (error, stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.completeError(
            const MjpegStreamException('Stream closed unexpectedly by remote host.'),
          );
        }
      },
      cancelOnError: true,
    );

    try {
      await completer.future;
    } finally {
      await stop();
    }
  }

  /// Immediately aborts any active HTTP stream and cleans up timers.
  Future<void> stop() async {
    _watchdogTimer?.cancel();
    _watchdogTimer = null;

    final sub = _subscription;
    _subscription = null;
    if (sub != null) {
      await sub.cancel();
    }

    final client = _activeClient;
    _activeClient = null;
    client?.close();
  }

  /// Disposes the service permanently.
  Future<void> dispose() async {
    _disposed = true;
    await stop();
  }

  /// Extracts `boundary` parameter from a `multipart/x-mixed-replace` header.
  static String? _extractBoundary(String? contentType) {
    if (contentType == null || contentType.isEmpty) return null;
    final match = RegExp(
      r'boundary\s*=\s*"?([^";\s]+)"?',
      caseSensitive: false,
    ).firstMatch(contentType);
    return match?.group(1);
  }
}

/// Stateful incremental parser that extracts complete JPEG frames from either:
/// 1. `multipart/x-mixed-replace` streams with `--<boundary>` delimiters, or
/// 2. Raw concatenated JPEG streams framed by SOI (`0xFF 0xD8`) and EOI (`0xFF 0xD9`).
class MjpegFrameParser {
  MjpegFrameParser({
    String? boundary,
    this.maxBufferBytes = 2 * 1024 * 1024,
  }) : _boundaryBytes = boundary != null && boundary.isNotEmpty
            ? ascii.encode(boundary.startsWith('--') ? boundary : '--$boundary')
            : null;

  final List<int>? _boundaryBytes;
  final int maxBufferBytes;
  final List<int> _buffer = <int>[];

  /// Feeds a raw byte chunk into the parser and returns 0 or more complete JPEG frames.
  List<Uint8List> addChunk(List<int> chunk) {
    if (chunk.isEmpty) return const <Uint8List>[];

    _buffer.addAll(chunk);
    if (_buffer.length > maxBufferBytes) {
      _buffer.clear();
      throw MjpegStreamException(
        'MJPEG frame buffer exceeded ${maxBufferBytes ~/ 1024} KB without frame completion.',
      );
    }

    if (_boundaryBytes != null) {
      return _extractBoundaryFrames();
    }
    return _extractSoiEoiFrames();
  }

  List<Uint8List> _extractBoundaryFrames() {
    final frames = <Uint8List>[];
    final boundary = _boundaryBytes!;

    while (true) {
      final firstBoundary = _indexOfBytes(_buffer, boundary, 0);
      if (firstBoundary == -1) {
        // Keep only enough trailing bytes in case a boundary spans chunks.
        if (_buffer.length > boundary.length + 4) {
          final soi = _findJpegMarker(_buffer, 0xD8, 0);
          if (soi == -1) {
            _buffer.removeRange(0, _buffer.length - boundary.length);
          }
        }
        break;
      }

      // Discard preamble before the first boundary.
      if (firstBoundary > 0) {
        _buffer.removeRange(0, firstBoundary);
      }

      // Look for header/body separator (\r\n\r\n or \n\n) after the boundary.
      final headerEndCrlf = _indexOfBytes(_buffer, const [13, 10, 13, 10], boundary.length);
      final headerEndLf = _indexOfBytes(_buffer, const [10, 10], boundary.length);

      int headerEnd;
      int bodyStart;
      if (headerEndCrlf != -1 && (headerEndLf == -1 || headerEndCrlf < headerEndLf)) {
        headerEnd = headerEndCrlf;
        bodyStart = headerEndCrlf + 4;
      } else if (headerEndLf != -1) {
        headerEnd = headerEndLf;
        bodyStart = headerEndLf + 2;
      } else {
        // Wait for remaining headers in the next chunk.
        break;
      }

      // Zero-latency fast path when Content-Length is present in the part headers.
      final contentLength = _parseContentLength(_buffer, boundary.length, headerEnd);
      if (contentLength != null && contentLength > 0) {
        final frameEnd = bodyStart + contentLength;
        if (_buffer.length < frameEnd) {
          break;
        }
        final frame = _trimToJpegBounds(_buffer, bodyStart, frameEnd);
        if (frame != null) {
          frames.add(frame);
        }
        _buffer.removeRange(0, frameEnd);
        continue;
      }

      final nextBoundary = _indexOfBytes(_buffer, boundary, bodyStart);
      if (nextBoundary == -1) {
        // Wait for the rest of this frame and the next boundary.
        break;
      }

      final frame = _trimToJpegBounds(_buffer, bodyStart, nextBoundary);
      if (frame != null) {
        frames.add(frame);
      }

      _buffer.removeRange(0, nextBoundary);
    }

    return frames;
  }

  List<Uint8List> _extractSoiEoiFrames() {
    final frames = <Uint8List>[];

    while (true) {
      final soi = _findJpegMarker(_buffer, 0xD8, 0);
      if (soi == -1) {
        // Retain last byte in case 0xFF sits at chunk end.
        if (_buffer.length > 1) {
          _buffer.removeRange(0, _buffer.length - 1);
        }
        break;
      }

      if (soi > 0) {
        _buffer.removeRange(0, soi);
      }

      final eoi = _findJpegMarker(_buffer, 0xD9, 2);
      if (eoi == -1) {
        break;
      }

      final endExclusive = eoi + 2;
      frames.add(Uint8List.fromList(_buffer.sublist(0, endExclusive)));
      _buffer.removeRange(0, endExclusive);
    }

    return frames;
  }

  static int? _parseContentLength(List<int> data, int start, int end) {
    if (end <= start) return null;
    final headerText = ascii.decode(data.sublist(start, end), allowInvalid: true);
    final match = RegExp(
      r'content-length\s*:\s*(\d+)',
      caseSensitive: false,
    ).firstMatch(headerText);
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  static Uint8List? _trimToJpegBounds(List<int> data, int start, int end) {
    final soi = _findJpegMarker(data, 0xD8, start, limit: end);
    if (soi == -1) return null;

    final eoi = _lastJpegMarker(data, 0xD9, soi + 2, limit: end);
    if (eoi == -1) return null;

    return Uint8List.fromList(data.sublist(soi, eoi + 2));
  }

  static int _findJpegMarker(List<int> data, int marker, int start, {int? limit}) {
    final end = (limit ?? data.length) - 1;
    for (var i = start; i < end; i++) {
      if (data[i] == 0xFF && data[i + 1] == marker) {
        return i;
      }
    }
    return -1;
  }

  static int _lastJpegMarker(List<int> data, int marker, int start, {required int limit}) {
    for (var i = limit - 2; i >= start; i--) {
      if (data[i] == 0xFF && data[i + 1] == marker) {
        return i;
      }
    }
    return -1;
  }

  static int _indexOfBytes(List<int> haystack, List<int> needle, int start) {
    if (needle.isEmpty || haystack.length - start < needle.length) return -1;
    final maxStart = haystack.length - needle.length;
    for (var i = start; i <= maxStart; i++) {
      var matched = true;
      for (var j = 0; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) {
          matched = false;
          break;
        }
      }
      if (matched) return i;
    }
    return -1;
  }
}
