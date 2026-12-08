import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:esp32_cam_monitor/controllers/camera_controller.dart';
import 'package:esp32_cam_monitor/main.dart';
import 'package:esp32_cam_monitor/models/camera_models.dart';
import 'package:esp32_cam_monitor/services/mjpeg_stream_service.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('CameraEndpointConfig', () {
    test('parses mock server host:port and /stream path', () {
      final config = CameraEndpointConfig.parse(
        hostInput: '10.0.2.2:8081',
        portAndPathInput: '/stream',
      );

      expect(
        config.buildStreamUri().toString(),
        'http://10.0.2.2:8081/stream',
      );
      expect(
        config.buildControlUri(variable: 'led_intensity', value: 255).toString(),
        'http://10.0.2.2:8081/control?var=led_intensity&val=255',
      );
    });

    test('parses real ESP32-CAM host with :81/stream and routes control to :80', () {
      final config = CameraEndpointConfig.parse(
        hostInput: 'http://192.168.1.50/',
        portAndPathInput: ':81/stream',
      );

      expect(
        config.buildStreamUri().toString(),
        'http://192.168.1.50:81/stream',
      );
      expect(config.controlPort, 80);
      expect(
        config.buildControlUri(variable: 'framesize', value: 8).toString(),
        'http://192.168.1.50/control?var=framesize&val=8',
      );
    });

    test('sanitizes host with embedded port/trailing slash and path variations', () {
      final cases = <({
        String host,
        String path,
        String expectedStream,
        String expectedControl,
      })>[
        (
          host: '172.19.58.147:8081',
          path: '/stream',
          expectedStream: 'http://172.19.58.147:8081/stream',
          expectedControl: 'http://172.19.58.147:8081/control?var=led_intensity&val=255',
        ),
        (
          host: '192.168.1.15:8081/',
          path: '/stream',
          expectedStream: 'http://192.168.1.15:8081/stream',
          expectedControl: 'http://192.168.1.15:8081/control?var=led_intensity&val=255',
        ),
        (
          host: '192.168.1.15:8081/stream',
          path: '',
          expectedStream: 'http://192.168.1.15:8081/stream',
          expectedControl: 'http://192.168.1.15:8081/control?var=led_intensity&val=255',
        ),
        (
          host: '192.168.1.15',
          path: '8081/',
          expectedStream: 'http://192.168.1.15:8081/stream',
          expectedControl: 'http://192.168.1.15:8081/control?var=led_intensity&val=255',
        ),
        (
          host: '192.168.1.15',
          path: ':8081/stream/',
          expectedStream: 'http://192.168.1.15:8081/stream',
          expectedControl: 'http://192.168.1.15:8081/control?var=led_intensity&val=255',
        ),
        (
          host: '192.168.1.15:8081',
          path: 'stream',
          expectedStream: 'http://192.168.1.15:8081/stream',
          expectedControl: 'http://192.168.1.15:8081/control?var=led_intensity&val=255',
        ),
        (
          host: '192.168.1.15:',
          path: '/stream',
          expectedStream: 'http://192.168.1.15:81/stream',
          expectedControl: 'http://192.168.1.15/control?var=led_intensity&val=255',
        ),
      ];

      for (final c in cases) {
        final config = CameraEndpointConfig.parse(
          hostInput: c.host,
          portAndPathInput: c.path,
        );
        expect(config.buildStreamUri().toString(), c.expectedStream);
        expect(
          config.buildControlUri(variable: 'led_intensity', value: 255).toString(),
          c.expectedControl,
        );
      }
    });
  });

  group('MjpegFrameParser', () {
    final sampleJpeg1 = <int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x02, 0xFF, 0xD9];
    final sampleJpeg2 = <int>[0xFF, 0xD8, 0xFF, 0xDB, 0x11, 0x22, 0xFF, 0xD9];

    test('extracts multipart frames with Content-Length across split chunks', () {
      final parser = MjpegFrameParser(boundary: 'frame');
      final payload = <int>[
        ...ascii.encode(
          '--frame\r\nContent-Type: image/jpeg\r\nContent-Length: ${sampleJpeg1.length}\r\n\r\n',
        ),
        ...sampleJpeg1,
        ...ascii.encode(
          '\r\n--frame\r\nContent-Type: image/jpeg\r\nContent-Length: ${sampleJpeg2.length}\r\n\r\n',
        ),
        ...sampleJpeg2,
        ...ascii.encode('\r\n'),
      ];

      final extracted = <Uint8List>[];
      // Feed in small 7-byte slices to test arbitrary TCP chunking.
      for (var i = 0; i < payload.length; i += 7) {
        final end = (i + 7) > payload.length ? payload.length : i + 7;
        extracted.addAll(parser.addChunk(payload.sublist(i, end)));
      }

      expect(extracted.length, 2);
      expect(extracted[0], Uint8List.fromList(sampleJpeg1));
      expect(extracted[1], Uint8List.fromList(sampleJpeg2));
    });

    test('extracts raw SOI/EOI frames when boundary is absent', () {
      final parser = MjpegFrameParser();
      final extracted = parser.addChunk(<int>[
        0x00,
        0x11,
        ...sampleJpeg1,
        0x22,
        ...sampleJpeg2,
      ]);

      expect(extracted.length, 2);
      expect(extracted[0], Uint8List.fromList(sampleJpeg1));
      expect(extracted[1], Uint8List.fromList(sampleJpeg2));
    });
  });

  group('CameraController', () {
    test('streams frames, toggles flash, sets resolution, and saves snapshot', () async {
      final sampleJpeg = <int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x02, 0xFF, 0xD9];
      final streamChunkController = StreamController<List<int>>();
      final controlRequests = <Uri>[];

      final streamService = MjpegStreamService(
        clientFactory: () => MockClient.streaming((request, bodyStream) async {
          return http.StreamedResponse(
            streamChunkController.stream,
            200,
            headers: {
              'content-type': 'multipart/x-mixed-replace; boundary=frame',
            },
          );
        }),
      );

      final tempDir = await Directory.systemTemp.createTemp('esp32_cam_test_');
      addTearDown(() async {
        await streamChunkController.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final controller = CameraController(
        streamService: streamService,
        controlClientFactory: () => MockClient((request) async {
          controlRequests.add(request.url);
          return http.Response('{"status":"ok"}', 200);
        }),
        snapshotDirectoryProvider: () async => tempDir,
      );
      addTearDown(controller.dispose);

      await controller.connect();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.connectionState, CameraConnectionState.streaming);

      streamChunkController.add(<int>[
        ...ascii.encode(
          '--frame\r\nContent-Type: image/jpeg\r\nContent-Length: ${sampleJpeg.length}\r\n\r\n',
        ),
        ...sampleJpeg,
        ...ascii.encode('\r\n'),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.currentFrame.value, Uint8List.fromList(sampleJpeg));

      await controller.toggleFlash();
      expect(controller.isFlashOn, isTrue);
      expect(controller.ledIntensity, 255);

      await controller.setResolution(CameraResolution.svga);
      expect(controller.resolution, CameraResolution.svga);

      expect(
        controlRequests.map((u) => u.toString()).toList(),
        [
          'http://10.0.2.2:8081/control?var=led_intensity&val=255',
          'http://10.0.2.2:8081/control?var=framesize&val=9',
        ],
      );

      final snapshot = await controller.captureSnapshot();
      expect(await File(snapshot.filePath).exists(), isTrue);
      expect(snapshot.byteLength, sampleJpeg.length);

      await controller.disconnect();
      expect(controller.connectionState, CameraConnectionState.idle);
      expect(controller.currentFrame.value, isNull);
    });
  });

  group('DashboardView widget tests', () {
    testWidgets('renders dashboard controls and surfaces connection errors', (
      WidgetTester tester,
    ) async {
      final failingService = MjpegStreamService(
        clientFactory: () => MockClient.streaming((request, bodyStream) async {
          throw const SocketException('Connection refused (errno = 111)');
        }),
      );

      final controller = CameraController(streamService: failingService);
      addTearDown(controller.dispose);

      await tester.pumpWidget(Esp32CamMonitorApp(controller: controller));

      expect(find.text('ESP32-CAM MONITOR'), findsOneWidget);
      expect(find.text('Disconnected'), findsOneWidget);
      expect(find.text('Connect'), findsOneWidget);
      expect(find.text('STREAM DISCONNECTED'), findsOneWidget);
      expect(find.text('Flash OFF'), findsOneWidget);
      expect(find.text('Snapshot'), findsOneWidget);

      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();

      expect(find.text('Error'), findsOneWidget);
      expect(find.text('STREAM CONNECTION FAILED'), findsOneWidget);
      expect(
        find.textContaining('Connection refused (errno = 111)'),
        findsOneWidget,
      );
      expect(find.text('Retry Connection'), findsOneWidget);
    });

    testWidgets('renders without overflow on compact mobile and 16:9 error states', (
      WidgetTester tester,
    ) async {
      final failingService = MjpegStreamService(
        clientFactory: () => MockClient.streaming((request, bodyStream) async {
          throw const SocketException(
            'Connection timed out while connecting to 172.19.58.147:8081/stream',
          );
        }),
      );

      final controller = CameraController(streamService: failingService);
      controller.setAspectRatio(ViewportAspectRatio.sixteenByNine);
      addTearDown(controller.dispose);

      for (final size in const [
        Size(360, 640),
        Size(360, 420),
        Size(640, 360),
      ]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(Esp32CamMonitorApp(controller: controller));
        await tester.tap(find.text('Connect'));
        await tester.pumpAndSettle();

        expect(find.text('STREAM CONNECTION FAILED'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await controller.disconnect();
        await tester.pumpAndSettle();
      }
    });
  });
}
