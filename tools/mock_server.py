#!/usr/bin/env python3
"""
Standalone ESP32-CAM Mock MJPEG Streaming Server.

Simulates an AI-Thinker ESP32-CAM CameraWebServer over HTTP:
  - GET /stream                              -> multipart/x-mixed-replace JPEG feed
  - GET /control?var=led_intensity&val=0-255 -> toggles simulated flash LED overlay
  - GET /control?var=framesize&val=5|8|9     -> switches QVGA/VGA/SVGA frame dimensions
  - GET /                                    -> health/status JSON

Usage:
  pip install pillow
  python tools/mock_server.py
"""

from __future__ import annotations

import argparse
import colorsys
import io
import json
import math
import threading
import time
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

from PIL import Image, ImageDraw, ImageFont

BOUNDARY = "frame"

# Matches ESP32 sensor.h framesize_t enum IDs used by CameraWebServer.
FRAMESIZE_MAP: dict[int, tuple[str, int, int]] = {
    5: ("QVGA", 320, 240),
    8: ("VGA", 640, 480),
    9: ("SVGA", 800, 600),
}


class MockCameraState:
    """Thread-safe simulated hardware state shared across HTTP handler threads."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.led_intensity: int = 0
        self.framesize_id: int = 8  # Default: VGA (640x480)

    def set_led(self, val: int) -> int:
        clamped = max(0, min(255, val))
        with self._lock:
            self.led_intensity = clamped
            return self.led_intensity

    def set_framesize(self, val: int) -> tuple[str, int, int]:
        with self._lock:
            if val in FRAMESIZE_MAP:
                self.framesize_id = val
            return FRAMESIZE_MAP[self.framesize_id]

    def snapshot(self) -> tuple[int, str, int, int]:
        with self._lock:
            label, width, height = FRAMESIZE_MAP[self.framesize_id]
            return self.led_intensity, label, width, height


CAMERA_STATE = MockCameraState()


def _load_font(size: int) -> ImageFont.ImageFont:
    for candidate in ("DejaVuSansMono.ttf", "consola.ttf", "arial.ttf"):
        try:
            return ImageFont.truetype(candidate, size=size)
        except OSError:
            continue
    return ImageFont.load_default()


def render_frame(
    frame_number: int,
    width: int,
    height: int,
    res_label: str,
    led_intensity: int,
    jpeg_quality: int,
) -> bytes:
    """Renders a synthetic diagnostic JPEG frame with dynamic color & telemetry."""
    # Smoothly cycle hue over time for visual FPS/latency verification.
    hue = (frame_number * 0.012) % 1.0
    sat = 0.55
    val = 0.28 + (0.20 * (led_intensity / 255.0))
    r_f, g_f, b_f = colorsys.hsv_to_rgb(hue, sat, val)
    bg_color = (int(r_f * 255), int(g_f * 255), int(b_f * 255))

    image = Image.new("RGB", (width, height), bg_color)
    draw = ImageDraw.Draw(image)

    # Subtle grid & center reticle
    grid_color = (255, 255, 255)
    cx, cy = width // 2, height // 2
    draw.line([(cx - 24, cy), (cx + 24, cy)], fill=grid_color, width=1)
    draw.line([(cx, cy - 24), (cx, cy + 24)], fill=grid_color, width=1)
    draw.ellipse([(cx - 12, cy - 12), (cx + 12, cy + 12)], outline=grid_color, width=1)

    # Moving motion-verification dot along a Lissajous orbit
    t = frame_number * 0.14
    dot_x = int(cx + math.cos(t) * (width * 0.28))
    dot_y = int(cy + math.sin(t * 1.5) * (height * 0.22))
    draw.ellipse(
        [(dot_x - 8, dot_y - 8), (dot_x + 8, dot_y + 8)],
        fill=(16, 185, 129),
        outline=(255, 255, 255),
        width=2,
    )

    # Simulate flash LED illumination vignette/badge if active
    if led_intensity > 0:
        draw.rectangle(
            [(0, 0), (width - 1, height - 1)],
            outline=(251, 191, 36),
            width=4,
        )

    # Top-left telemetry HUD box
    pad = 10
    hud_height = 68 if height >= 300 else 56
    draw.rectangle(
        [(pad, pad), (width - pad, pad + hud_height)],
        fill=(12, 16, 23),
        outline=(60, 75, 95),
        width=1,
    )

    font_size = 16 if width >= 640 else 11
    font = _load_font(font_size)
    now_str = datetime.now().strftime("%Y-%m-%d %H:%M:%S.%f")[:-3]
    led_str = f"ON ({led_intensity})" if led_intensity > 0 else "OFF"

    line1 = f"ESP32-CAM MOCK  |  FRAME #{frame_number:06d}"
    line2 = f"TIME: {now_str}  |  {res_label} {width}x{height}  |  LED: {led_str}"

    draw.text((pad + 10, pad + 10), line1, fill=(230, 237, 243), font=font)
    draw.text((pad + 10, pad + 34), line2, fill=(147, 197, 253), font=font)

    buffer = io.BytesIO()
    image.save(buffer, format="JPEG", quality=jpeg_quality)
    return buffer.getvalue()


class MockEsp32CamHandler(BaseHTTPRequestHandler):
    """HTTP request handler emulating ESP32 CameraWebServer endpoints."""

    protocol_version = "HTTP/1.1"
    target_fps: float = 20.0
    jpeg_quality: int = 80

    def log_message(self, format: str, *args: object) -> None:
        timestamp = datetime.now().strftime("%H:%M:%S")
        print(f"[{timestamp}] {self.address_string()} - {format % args}")

    def do_GET(self) -> None:
        parsed = urlparse(self.path)

        if parsed.path == "/stream":
            self._handle_stream()
        elif parsed.path == "/control":
            self._handle_control(parsed.query)
        elif parsed.path in ("/", "/status"):
            self._handle_status()
        else:
            self._send_json(404, {"error": f"Unknown endpoint: {parsed.path}"})

    def _handle_status(self) -> None:
        led, label, width, height = CAMERA_STATE.snapshot()
        self._send_json(
            200,
            {
                "status": "ok",
                "stream": "/stream",
                "led_intensity": led,
                "framesize": label,
                "dimensions": f"{width}x{height}",
            },
        )

    def _handle_control(self, query_string: str) -> None:
        params = parse_qs(query_string)
        var = params.get("var", [None])[0]
        raw_val = params.get("val", [None])[0]

        if var is None or raw_val is None:
            self._send_json(400, {"error": "Missing required 'var' or 'val' parameter."})
            return

        try:
            val = int(raw_val)
        except ValueError:
            self._send_json(400, {"error": f"Invalid integer value: {raw_val}"})
            return

        if var == "led_intensity":
            applied = CAMERA_STATE.set_led(val)
            self._send_json(200, {"var": var, "val": applied})
        elif var == "framesize":
            if val not in FRAMESIZE_MAP:
                self._send_json(
                    400,
                    {"error": f"Unsupported framesize '{val}'. Supported: {list(FRAMESIZE_MAP)}"},
                )
                return
            label, width, height = CAMERA_STATE.set_framesize(val)
            self._send_json(
                200,
                {"var": var, "val": val, "label": label, "dimensions": f"{width}x{height}"},
            )
        else:
            self._send_json(200, {"var": var, "val": val, "ignored": True})

    def _handle_stream(self) -> None:
        self.send_response(200)
        self.send_header("Cache-Control", "no-store, no-cache, must-revalidate, max-age=0")
        self.send_header("Pragma", "no-cache")
        self.send_header("Connection", "close")
        self.send_header(
            "Content-Type",
            f"multipart/x-mixed-replace; boundary={BOUNDARY}",
        )
        self.end_headers()

        frame_interval = 1.0 / max(1.0, self.target_fps)
        frame_number = 0

        try:
            while True:
                loop_start = time.monotonic()
                frame_number += 1

                led, label, width, height = CAMERA_STATE.snapshot()
                jpeg_bytes = render_frame(
                    frame_number=frame_number,
                    width=width,
                    height=height,
                    res_label=label,
                    led_intensity=led,
                    jpeg_quality=self.jpeg_quality,
                )

                part_header = (
                    f"--{BOUNDARY}\r\n"
                    f"Content-Type: image/jpeg\r\n"
                    f"Content-Length: {len(jpeg_bytes)}\r\n"
                    f"\r\n"
                ).encode("ascii")

                self.wfile.write(part_header)
                self.wfile.write(jpeg_bytes)
                self.wfile.write(b"\r\n")
                self.wfile.flush()

                elapsed = time.monotonic() - loop_start
                sleep_for = frame_interval - elapsed
                if sleep_for > 0:
                    time.sleep(sleep_for)
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError, OSError):
            # Client closed the stream cleanly.
            return

    def _send_json(self, status_code: int, payload: dict[str, object]) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Mock ESP32-CAM MJPEG streaming server for pre-hardware testing."
    )
    parser.add_argument("--host", default="0.0.0.0", help="Bind host (default: 0.0.0.0)")
    parser.add_argument("--port", type=int, default=8081, help="Bind port (default: 8081)")
    parser.add_argument("--fps", type=float, default=20.0, help="Target FPS (default: 20.0)")
    parser.add_argument("--quality", type=int, default=80, help="JPEG quality 1-95 (default: 80)")
    args = parser.parse_args()

    MockEsp32CamHandler.target_fps = args.fps
    MockEsp32CamHandler.jpeg_quality = max(1, min(95, args.quality))

    server = ThreadingHTTPServer((args.host, args.port), MockEsp32CamHandler)
    print(f"ESP32-CAM Mock Server listening on http://{args.host}:{args.port}")
    print(f"  MJPEG Stream : http://localhost:{args.port}/stream")
    print(f"  Android Emu  : http://10.0.2.2:{args.port}/stream")
    print(f"  Control API  : http://localhost:{args.port}/control?var=led_intensity&val=255")
    print("Press Ctrl+C to stop.")

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down mock server...")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
