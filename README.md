# Interceptly Monorepo

[![license](https://img.shields.io/github/license/Tuanpluss02/interceptly.svg)](https://github.com/Tuanpluss02/interceptly/blob/main/LICENSE)
[![melos](https://img.shields.io/badge/maintained%20with-melos-f700ff.svg)](https://github.com/invertase/melos)

High-performance, client-agnostic network & realtime traffic inspector for Flutter applications. Interceptly provides real-time visualization of HTTP requests, responses, and bidirectional WebSocket frames with zero UI jank and minimal memory footprint.

---

## Install with AI agent

Paste this into your coding agent (OpenCode, Claude Code, Codex, ...):

```
Fetch and follow instructions from https://raw.githubusercontent.com/Tuanpluss02/interceptly/main/docs/integration-guide.md
```

The agent will detect your HTTP clients, add the right packages, wire up the inspector, and verify it works.

---

## Architecture Overview

Interceptly is organized as a modular monorepo managed with [Melos](https://melos.invertase.dev/). The core inspection engine and UI are completely client-agnostic, while lightweight satellite adapter packages provide seamless integration with popular networking libraries.

```
├── packages/
│   ├── interceptly              # Core engine, UI overlay, isolate processing & storage
│   ├── interceptly_dio          # Adapter for Dio (InterceptlyDioInterceptor)
│   ├── interceptly_http         # Adapter for package:http (InterceptlyHttpClient)
│   ├── interceptly_chopper      # Adapter for Chopper (InterceptlyChopperInterceptor)
│   ├── interceptly_web_socket   # Adapter for WebSocketChannel (InterceptlyWebSocketChannel)
│   ├── interceptly_socket_io    # Adapter for socket_io_client (InterceptlySocketIo)
│   └── interceptly_mcp          # Model Context Protocol server for AI coding assistants
└── packages/interceptly/example # Interactive Flutter showcase app
```

### Packages

| Package | Pub | Description |
| :--- | :---: | :--- |
| [`interceptly`](packages/interceptly) | [![pub package](https://img.shields.io/pub/v/interceptly.svg)](https://pub.dev/packages/interceptly) | **Core package**: Flutter UI inspector overlay, background isolate pipeline, hybrid disk/RAM storage, throttling buffer, and realtime inspection. |
| [`interceptly_dio`](packages/interceptly_dio) | [![pub package](https://img.shields.io/pub/v/interceptly_dio.svg)](https://pub.dev/packages/interceptly_dio) | **Dio Adapter**: Non-intrusive `Interceptor` recording HTTP requests, responses, and errors. |
| [`interceptly_http`](packages/interceptly_http) | [![pub package](https://img.shields.io/pub/v/interceptly_http.svg)](https://pub.dev/packages/interceptly_http) | **HTTP Adapter**: Stream-teeing `http.Client` wrapper preserving single-subscription response streams. |
| [`interceptly_chopper`](packages/interceptly_chopper) | [![pub package](https://img.shields.io/pub/v/interceptly_chopper.svg)](https://pub.dev/packages/interceptly_chopper) | **Chopper Adapter**: `ResponseInterceptor` and `RequestInterceptor` capturing Chopper network traffic. |
| [`interceptly_web_socket`](packages/interceptly_web_socket) | [![pub package](https://img.shields.io/pub/v/interceptly_web_socket.svg)](https://pub.dev/packages/interceptly_web_socket) | **WebSocket Adapter**: `WebSocketChannel` wrapper capturing bidirectional text/binary frames in real time. |
| [`interceptly_socket_io`](packages/interceptly_socket_io) | [![pub package](https://img.shields.io/pub/v/interceptly_socket_io.svg)](https://pub.dev/packages/interceptly_socket_io) | **Socket.IO Adapter**: `socket_io_client` tracker capturing events and enabling composer emission. |
| [`interceptly_mcp`](packages/interceptly_mcp) | [![pub package](https://img.shields.io/pub/v/interceptly_mcp.svg)](https://pub.dev/packages/interceptly_mcp) | **MCP Server & CLI**: Model Context Protocol server connecting AI assistants (Antigravity, Cursor, Claude Code) to Flutter VM Service. |

---

## Quick Start

### 1. Install Packages

Add the core package and the adapter(s) corresponding to your network client:

```bash
flutter pub add interceptly

# Add the adapter(s) you need:
flutter pub add interceptly_dio
flutter pub add interceptly_http
flutter pub add interceptly_chopper
flutter pub add interceptly_web_socket
flutter pub add interceptly_socket_io
```

For local monorepo development, path dependencies can also be used:

```yaml
dependencies:
  interceptly:
    path: packages/interceptly
  interceptly_dio:
    path: packages/interceptly_dio
```

### 2. Initialize Interceptly

Initialize Interceptly in your app startup:

```dart
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:interceptly/interceptly.dart';

final navigatorKey = GlobalKey<NavigatorState>();

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(MyApp(navigatorKey: navigatorKey));

  const inspectQaRelease = bool.fromEnvironment('INSPECT_QA_RELEASE');
  if (kDebugMode || kProfileMode || inspectQaRelease) {
    Interceptly.init(
      navigatorKey: navigatorKey,
    );
  }
}
```

**Calling `init` in a release build now enables capture.** Gate initialization and adapter attachment with the same build flag. With the example above, run an internal QA build with `flutter run --release --dart-define=INSPECT_QA_RELEASE=true`. Omit the define for production builds.

### 3. Attach Network Adapters

#### Dio
```dart
import 'package:dio/dio.dart';
import 'package:interceptly_dio/interceptly_dio.dart';

final dio = Dio()..interceptors.add(InterceptlyDioInterceptor());
```

#### HTTP (`package:http`)
```dart
import 'package:http/http.dart' as http;
import 'package:interceptly_http/interceptly_http.dart';

final client = InterceptlyHttpClient(http.Client());
```

#### Chopper
```dart
import 'package:chopper/chopper.dart';
import 'package:interceptly_chopper/interceptly_chopper.dart';

final chopper = ChopperClient(
  interceptors: [InterceptlyChopperInterceptor()],
);
```

#### WebSocket (`package:web_socket_channel`)
```dart
import 'package:interceptly_web_socket/interceptly_web_socket.dart';

final channel = InterceptlyWebSocketChannel.connect(
  Uri.parse('wss://echo.websocket.events'),
);

// Listen and send frames normally — Interceptly captures them live!
channel.stream.listen((message) => print('Received: $message'));
channel.sink.add('Hello Interceptly!');
```

#### Socket.IO (`package:socket_io_client`)
```dart
import 'package:interceptly_socket_io/interceptly_socket_io.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;

final socket = io.io('https://chat.example.com');

// Attach inspector:
socket.attachInterceptly();

// Connect and emit events normally:
socket.connect();
socket.emit('chat_message', {'text': 'Hello Interceptly!'});
```

#### AI Agent & MCP Server (`interceptly_mcp`)

Connect AI coding assistants (Antigravity, Cursor, Claude Code, Windsurf) directly to your running Flutter app to inspect HTTP and WebSocket traffic, retrieve metrics summaries, and simulate network conditions via Model Context Protocol:

```bash
dart pub global activate interceptly_mcp
# Or run within the monorepo workspace:
dart run packages/interceptly_mcp/bin/interceptly_mcp.dart
```

See [`packages/interceptly_mcp/README.md`](packages/interceptly_mcp/README.md) for tool schema and setup guides.

---

## Entry-Point Configuration & Triggers

### `Interceptly.init` Parameters

| Parameter | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `navigatorKey` | `GlobalKey<NavigatorState>` | *Required* | Global navigator key used to mount overlay and push inspector screen |
| `showFloatingButton` | `bool` | `true` | Whether to display the draggable floating action button overlay |
| `fabChild` | `Widget?` | `null` | Optional custom widget rendered inside the floating action button |
| `customTrigger` | `Stream<void>?` | `null` | Stream triggering inspector opening (e.g. shake detector, volume keys, gesture) |
| `settings` | `InterceptlySettings?` | Default settings | History limits, maximum body size and URL filtering |

> **Migrating to 2.4.0** — Gate `Interceptly.init` and headless `Interceptly.instance.initialize()` in the app. Calling either opts a release build into capture. Remove all settings except `maxEntries`, `maxBodyBytes`, `maxFramesPerSession` and `shouldCapture`. The engine can now write temporary payload files in every capture session. If your app requires memory-only capture, do not enable inspection.

### Overlay & Navigation Triggers

- **Route Transition Observer**: Set `navigatorObservers: [Interceptly.navigatorObserver]` on `MaterialApp` to ensure the floating overlay button always remains on top across route changes.
- **Custom Trigger Stream**: Supply `customTrigger: shakeSensorStream` to open the inspector on device shake or hardware buttons.
- **Custom Button Icon**: Pass `fabChild: Icon(Icons.bug_report, color: Colors.amber)` to customize button appearance.
- **Programmatic Control**:
  ```dart
  Interceptly.showInspector(context); // Open inspector view directly
  Interceptly.hideFloatingButtonForSession(); // Hide floating button for session
  Interceptly.showFloatingButtonForSession(); // Restore floating button
  final isHidden = Interceptly.isFloatingButtonHiddenForSession;
  Interceptly.detach(); // Remove overlay and cancel subscriptions
  ```

### Filtering Requests with `shouldCapture`

You can pass a custom filter predicate to `InterceptlySettings.shouldCapture`:

```dart
InterceptlySettings(
  shouldCapture: (url) {
    // Return false to skip capture entirely
    return !url.contains('/health-check') && !url.contains('/analytics');
  },
)
```

> [!NOTE]
> `shouldCapture` is executed synchronously on every outbound request before dispatch. It must be fast, non-blocking, and lightweight. Requests returning `false` are completely ignored and consume zero memory or disk storage.

---

## Architecture: Bridge Pattern & Traffic Collectors SPI

All satellite adapters in Interceptly follow a unified **Bridge & SPI** pattern, delegating coordination to core collectors:

- **`HttpTrafficCollector` & `DefaultHttpTrafficCollector`**: Handles request lifecycle coordination, timing & duration calculation, network simulation (latency, bandwidth throttling, offline exceptions), request body/response body serialization to isolates, and headless engine persistence.
- **`RealtimeTrafficCollector` & `DefaultRealtimeTrafficCollector`**: Handles WebSocket/SSE connection tracking, frame type conversion (text vs. binary), payload serialization, and 60fps throttled ring buffer storage.
- **Framework Adapters**: Satellite adapters encapsulate framework-specific clients and interceptors, delegating lifecycle events directly to `HttpTrafficCollector` or `RealtimeTrafficCollector`.

This design decouples application networking frameworks from Interceptly's internal storage and simulation engines, making it trivial to create custom adapters for any protocol (gRPC, GraphQL, MQTT, Socket.IO) without duplicating code or leaking exceptions.

---

## Monorepo Development & Contribution

This repository uses [Melos](https://pub.dev/packages/melos) to manage dependencies and multi-package scripts.

For detailed guidelines on branch naming, Conventional Commits, and CI/CD automation, see [CONTRIBUTING.md](CONTRIBUTING.md).

### Development Guidelines

For architecture specifications, SPI contracts, conventions, and quality rules, see [AGENTS.md](AGENTS.md) and the modular guides in [docs/development-guide/](docs/development-guide/).

### Common Commands

```bash
# Bootstrap all packages and link local dependencies
melos bootstrap

# Fast pre-push check (format check, static analysis, core tests)
melos run check

# Auto-format all Dart files across the monorepo
melos run format

# Run static analysis across all packages
melos run analyze

# Run all test suites (840+ tests)
melos run test

# Check pub.dev health score (160/160 points target)
melos run pana
```

---

## Example Application

An interactive Flutter showcase application demonstrating all adapters (Dio, HTTP, Chopper, WebSocket) is provided in [`packages/interceptly/example`](packages/interceptly/example):

```bash
cd packages/interceptly/example
flutter run
```

---

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.
