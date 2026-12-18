import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interceptly/interceptly.dart';
import 'package:interceptly/src/engine/interceptly_engine.dart';
import 'package:interceptly/src/ui/detail/detail_tabs_builder.dart';
import 'package:interceptly/src/ui/detail/replay_handler.dart';
import 'package:interceptly/src/ui/widgets/json_viewer/json_viewer.dart';
import '../../../helpers/mock_http_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('failed worker settles and new data recovers', (tester) async {
    final port = ReceivePort();
    addTearDown(port.close);
    final data = <Object>[port, ...List.filled(5100, 1)];
    Widget viewer(Object value) =>
        MaterialApp(home: Scaffold(body: JsonViewer(data: value)));
    await tester.pumpWidget(viewer(data));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(find.text('Could not display JSON. Retry'), findsOneWidget);
    await tester.pumpWidget(viewer({'status': 'recovered'}));
    await tester.pumpAndSettle();
    expect(
        find.textContaining('recovered', findRichText: true), findsOneWidget);
  });

  testWidgets('same-line navigation centers the actual scaled highlight',
      (tester) async {
    final data = ['${'W' * 45}hit${'i' * 65}hit${'W' * 55}hit${'z' * 35}'];
    for (final index in [0, 1, 2, 1]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: SizedBox(
                width: 270,
                height: 220,
                child: JsonViewer(
                    data: data, searchQuery: 'hit', activeGlobalIndex: index)),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final viewport = tester.getRect(find.byType(SingleChildScrollView));
      final row = find
          .byWidgetPredicate((w) => w is JsonLineView && w.line.hasActiveMatch);
      final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: row, matching: find.byType(RichText)));
      final start =
          'hit'.allMatches(paragraph.text.toPlainText()).elementAt(index).start;
      final box = paragraph
          .getBoxesForSelection(
              TextSelection(baseOffset: start, extentOffset: start + 3))
          .first;
      final center = paragraph.localToGlobal(box.toRect().center);
      expect(center.dx, closeTo(viewport.center.dx, 2));
    }
  });

  testWidgets('horizontal scroll reaches long rows after the first 200',
      (tester) async {
    final data = List<Object>.filled(400, 1)..[350] = '${'z' * 900}needle';
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 300,
                height: 400,
                child: JsonViewer(
                    data: data,
                    searchQuery: 'needle',
                    activeGlobalIndex: 0)))));
    await tester.pumpAndSettle();
    final horizontal = tester
        .stateList<ScrollableState>(find.byType(Scrollable))
        .firstWhere((s) =>
            axisDirectionToAxis(s.position.axisDirection) == Axis.horizontal);
    expect(horizontal.position.maxScrollExtent, greaterThan(6000));
    expect(horizontal.position.pixels, greaterThan(1000));
  });

  group('JsonViewer vertical scroll synchronization', () {
    testWidgets(
      'synchronizes line number gutter with vertical scrollable content',
      (tester) async {
        final data = [
          for (int i = 1; i <= 20; i++)
            {
              'index': i,
              'label': 'item_$i',
            },
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                height: 250,
                width: 400,
                child: JsonViewer(data: data),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final line1Finder = find.text('1');
        final contentLine1Finder = find.textContaining('[');
        expect(line1Finder, findsOneWidget);
        expect(contentLine1Finder, findsWidgets);

        final initialLine1Y = tester.getTopLeft(line1Finder).dy;
        final initialContentY = tester.getTopLeft(contentLine1Finder.first).dy;
        expect(initialLine1Y, equals(initialContentY));

        await tester.drag(
          find.byType(SingleChildScrollView).first,
          const Offset(0, -25),
        );
        await tester.pumpAndSettle();

        final scrolledLine1Y = tester.getTopLeft(line1Finder).dy;
        final scrolledContentY = tester.getTopLeft(contentLine1Finder.first).dy;

        expect(scrolledLine1Y, lessThan(initialLine1Y));
        expect(scrolledLine1Y, equals(scrolledContentY));

        final line12Finder = find.text('12');
        expect(line12Finder, findsOneWidget);
        final line12Y = tester.getTopLeft(line12Finder).dy;

        final itemFinder = find.textContaining('"item_3"');
        expect(itemFinder, findsOneWidget);
        final itemY = tester.getTopLeft(itemFinder).dy;

        expect(line12Y, equals(itemY));
      },
    );

    testWidgets(
        'horizontal scroll keeps gutter line numbers docked to the left edge',
        (tester) async {
      final data = {
        'very_long_nested_key_to_force_horizontal_scrolling_beyond_viewport_width':
            'very_long_nested_value_that_is_wide_enough_to_exceed_narrow_container_width',
      };

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 250,
              width: 200,
              child: JsonViewer(data: data),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final line1Finder = find.text('1');
      expect(line1Finder, findsOneWidget);
      final initialGutterX = tester.getTopLeft(line1Finder).dx;

      final textFinder = find.textContaining('very_long_nested_key');
      expect(textFinder, findsOneWidget);
      final initialTextX = tester.getTopLeft(textFinder).dx;

      final horizontalScrollable = tester.state<ScrollableState>(
        find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
        ),
      );
      horizontalScrollable.position.jumpTo(50.0);
      await tester.pumpAndSettle();

      final scrolledGutterX = tester.getTopLeft(line1Finder).dx;
      final scrolledTextX = tester.getTopLeft(textFinder).dx;

      expect(scrolledGutterX, equals(initialGutterX));
      expect(scrolledTextX, equals(initialTextX - 50.0));
    });

    testWidgets(
      'long-press in empty space does not throw assertion error',
      (tester) async {
        final data = {
          'short': 'val',
        };

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                height: 300,
                width: 300,
                child: JsonViewer(data: data),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final gesture1 = await tester.startGesture(const Offset(200, 200));
        await tester.pump(const Duration(milliseconds: 600));
        await gesture1.moveBy(const Offset(5, 5));
        await tester.pump();
        await gesture1.up();
        await tester.pumpAndSettle();

        final gesture2 = await tester.startGesture(const Offset(250, 27));
        await tester.pump(const Duration(milliseconds: 600));
        await gesture2.moveBy(const Offset(5, 5));
        await tester.pump();
        await gesture2.up();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'long-press on text can still select text in json viewer',
      (tester) async {
        final data = {
          'target_key': 'target_value',
        };

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                height: 300,
                width: 300,
                child: JsonViewer(data: data),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final textFinder = find.textContaining('target_key');
        expect(textFinder, findsOneWidget);

        final textCenter = tester.getCenter(textFinder);
        final gesture = await tester.startGesture(textCenter);
        await tester.pump(const Duration(milliseconds: 600));
        await gesture.up();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Bearer token lines do not wrap and can be scrolled horizontally',
      (tester) async {
        const token =
            'dummy_token_horizontal_scroll_test_not_a_real_jwt_secret_token_1234567890_abcdefghijklmnopqrstuvwxyz_ABCDEFGHIJKLMNOPQRSTUVWXYZ_payload_signature_padding_test';
        final data = {
          'Authorization': 'Bearer $token',
        };

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                height: 300,
                width: 320,
                child: JsonViewer(data: data),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final authRichTextFinder = find.byWidgetPredicate(
          (w) =>
              w is RichText && w.text.toPlainText().contains('Authorization'),
        );
        expect(authRichTextFinder, findsOneWidget);

        final richTextWidget = tester.widget<RichText>(authRichTextFinder);
        expect(richTextWidget.softWrap, isFalse);

        final plainText = richTextWidget.text.toPlainText();
        expect(plainText, contains('Authorization'));
        expect(plainText, contains('Bearer '));
        expect(plainText, contains(token));
      },
    );

    testWidgets(
      'dragging selection edge near right boundary auto-scrolls horizontally',
      (tester) async {
        const token =
            'dummy_token_horizontal_scroll_test_not_a_real_jwt_secret_token_1234567890_abcdefghijklmnopqrstuvwxyz_ABCDEFGHIJKLMNOPQRSTUVWXYZ_payload_signature_padding_test';
        final data = {
          'Authorization': 'Bearer $token',
        };

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                height: 300,
                width: 300,
                child: JsonViewer(data: data),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final horizontalScrollable = tester.state<ScrollableState>(
          find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
          ),
        );
        expect(horizontalScrollable.position.pixels, equals(0.0));

        final gesture = await tester.startGesture(const Offset(60, 27));
        await tester.pump(const Duration(milliseconds: 600));

        await gesture.moveTo(const Offset(290, 27));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(horizontalScrollable.position.pixels, greaterThan(0.0));

        await gesture.up();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
        'fold indicators scroll vertically with the lines they represent',
        (tester) async {
      final data = {
        for (int i = 1; i <= 15; i++)
          'nested_obj_$i': {
            'child_a': i,
            'child_b': 'val_$i',
          },
      };

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 250,
              width: 400,
              child: JsonViewer(data: data),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final line2Finder = find.text('2');
      final contentLine2Finder = find.textContaining('"nested_obj_1"');
      expect(line2Finder, findsOneWidget);
      expect(contentLine2Finder, findsOneWidget);
      final initialLine2Y = tester.getTopLeft(line2Finder).dy;
      expect(initialLine2Y, equals(tester.getTopLeft(contentLine2Finder).dy));

      await tester.drag(
        find.byType(SingleChildScrollView).first,
        const Offset(0, -50),
      );
      await tester.pumpAndSettle();

      final scrolledLine2Y = tester.getTopLeft(line2Finder).dy;
      final scrolledContent2Y = tester.getTopLeft(contentLine2Finder).dy;

      expect(scrolledLine2Y, lessThan(initialLine2Y));
      expect(scrolledLine2Y, equals(scrolledContent2Y));
    });
  });

  group('DetailTabsBuilder binary payload detection', () {
    testWidgets('recognizes \\x00-prefixed binary placeholder', (tester) async {
      final record = RequestRecord(
        id: 'r_bin',
        method: 'POST',
        url: 'https://example.com/upload',
        statusCode: 200,
        timestamp: DateTime.now(),
        durationMs: 50,
        requestHeaders: {'content-type': 'application/octet-stream'},
        responseHeaders: {'content-type': 'application/octet-stream'},
        requestBodyPreview: '\x00[binary: 2048 bytes]',
        responseBodyPreview: '\x00[binary: 4096 bytes]',
        requestSizeBytes: 2048,
        responseSizeBytes: 4096,
        requestTruncation: const BodyTruncation.complete(0),
        responseTruncation: const BodyTruncation.complete(0),
      );

      final builder = DetailTabsBuilder(
        record: record,
        matches: const [],
        activeGlobalIndex: null,
        query: '',
        urlDecodeEnabled: false,
        tryParseJson: (str) {
          if (str == null) return null;
          try {
            return jsonDecode(str);
          } catch (_) {
            return str;
          }
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: builder.buildRequestTab(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('"kind"'), findsOneWidget);
      expect(find.textContaining('"binary"'), findsOneWidget);
      expect(find.textContaining('2048'), findsOneWidget);
      expect(find.text('\x00[binary: 2048 bytes]'), findsNothing);
    });

    testWidgets('recognizes [binary: ... bytes] placeholder without \\x00',
        (tester) async {
      final record = RequestRecord(
        id: 'r_bin_no_null',
        method: 'POST',
        url: 'https://example.com/data',
        statusCode: 200,
        timestamp: DateTime.now(),
        durationMs: 30,
        requestHeaders: {'content-type': 'application/octet-stream'},
        responseHeaders: {},
        requestBodyPreview: '[binary: 1024 bytes]',
        requestSizeBytes: 1024,
        responseSizeBytes: 0,
        requestTruncation: const BodyTruncation.complete(0),
        responseTruncation: const BodyTruncation.complete(0),
      );

      final builder = DetailTabsBuilder(
        record: record,
        matches: const [],
        activeGlobalIndex: null,
        query: '',
        urlDecodeEnabled: false,
        tryParseJson: (str) => str,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: builder.buildRequestTab(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('"kind"'), findsOneWidget);
      expect(find.textContaining('1024'), findsOneWidget);
    });
  });

  group('ReplayHandler placeholder guard', () {
    late Directory tempDir;
    late InterceptlyEngine engine;

    setUp(() async {
      await Interceptly.resetForTesting();
      tempDir =
          await Directory.systemTemp.createTemp('interceptly_replay_test');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async {
          if (call.method == 'getTemporaryDirectory') return tempDir.path;
          return null;
        },
      );
      engine = InterceptlyEngine();
    });

    tearDown(() async {
      await Interceptly.resetForTesting();
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    });

    testWidgets(
      'guards against sending placeholder string as HTTP body on retry',
      (tester) async {
        MockHttpClientRequest? capturedRequest;

        final record = RequestRecord(
          id: 'r_replay_bin',
          method: 'POST',
          url: 'https://api.example.com/binary-endpoint',
          statusCode: 200,
          timestamp: DateTime.now(),
          durationMs: 15,
          requestHeaders: {'accept': 'application/json'},
          responseHeaders: {},
          requestBodyPreview: '\x00[binary: 512 bytes]',
          requestSizeBytes: 512,
          responseSizeBytes: 0,
          requestTruncation: const BodyTruncation.complete(0),
          responseTruncation: const BodyTruncation.complete(0),
        );

        late BuildContext savedContext;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (ctx) {
                savedContext = ctx;
                return const SizedBox();
              },
            ),
          ),
        );

        await tester.runAsync(() async {
          final handler = ReplayHandler(
            context: savedContext,
            engine: engine,
            clientFactory: () => MockHttpClient((request) {
              capturedRequest = request;
            }),
          );
          await handler.retry(record);
        });

        expect(capturedRequest, isNull,
            reason: 'Do not replay a binary POST as an empty request.');
      },
    );

    testWidgets('sends legitimate request body normally on retry',
        (tester) async {
      MockHttpClientRequest? capturedRequest;

      const validJsonBody = '{"user": "alice", "active": true}';
      final record = RequestRecord(
        id: 'r_replay_valid',
        method: 'POST',
        url: 'https://api.example.com/user',
        statusCode: 200,
        timestamp: DateTime.now(),
        durationMs: 20,
        requestHeaders: {'authorization': 'Bearer token123'},
        responseHeaders: {},
        requestBodyPreview: validJsonBody,
        requestSizeBytes: validJsonBody.length,
        responseSizeBytes: 18,
        requestTruncation: const BodyTruncation.complete(0),
        responseTruncation: const BodyTruncation.complete(0),
      );

      late BuildContext savedContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) {
              savedContext = ctx;
              return const SizedBox();
            },
          ),
        ),
      );

      await tester.runAsync(() async {
        final handler = ReplayHandler(
          context: savedContext,
          engine: engine,
          clientFactory: () => MockHttpClient((request) {
            capturedRequest = request;
          }),
        );
        await handler.retry(record);
      });

      expect(capturedRequest, isNotNull);
      expect(capturedRequest!.body, equals(validJsonBody));
      expect(
        capturedRequest!.headers.value('content-type'),
        equals('application/json; charset=utf-8'),
      );
    });
  });

  group('JsonViewer large document async flatten deduplication', () {
    testWidgets(
        'deduplicates in-flight async flatten across multiple parent rebuilds',
        (tester) async {
      final largeData = List.generate(1600, (i) => {'index': i});

      var parentBuildCount = 0;
      late StateSetter parentSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (ctx, setState) {
                parentSetState = setState;
                parentBuildCount++;
                return SizedBox(
                  height: 400,
                  width: 400,
                  child: JsonViewer(data: largeData),
                );
              },
            ),
          ),
        ),
      );

      parentSetState(() {});
      await tester.pump();
      parentSetState(() {});
      await tester.pump();

      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();

      expect(parentBuildCount, greaterThanOrEqualTo(3));
      expect(find.byType(JsonViewer), findsOneWidget);
    });
  });

  group('JsonViewer large document toggle', () {
    Future<void> pumpLargeViewer(WidgetTester tester, Object data) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 400,
              width: 400,
              child: JsonViewer(data: data),
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpAndSettle();
    }

    testWidgets('expanding a node shows its children without a loading state',
        (tester) async {
      final largeData = List.generate(2000, (i) => {'index': i});
      await pumpLargeViewer(tester, largeData);

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        find.textContaining('"index"', findRichText: true),
        findsNothing,
      );

      await tester.tap(find.byType(JsonGutterCell).at(1));
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        find.textContaining('"index"', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('collapsing an expanded node restores the folded line',
        (tester) async {
      final largeData = List.generate(2000, (i) => {'index': i});
      await pumpLargeViewer(tester, largeData);

      await tester.tap(find.byType(JsonGutterCell).at(1));
      await tester.pump();
      await tester.tap(find.byType(JsonGutterCell).at(1));
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        find.textContaining('"index"', findRichText: true),
        findsNothing,
      );
    });

    testWidgets('toggling keeps the vertical scroll position', (tester) async {
      final largeData = List.generate(2000, (i) => {'index': i});
      await pumpLargeViewer(tester, largeData);

      final scrollable = find
          .descendant(
            of: find.byType(JsonViewer),
            matching: find.byType(Scrollable),
          )
          .first;
      final position = tester.state<ScrollableState>(scrollable).position;
      position.jumpTo(900);
      await tester.pump();

      await tester.tap(find.byType(JsonGutterCell).at(1));
      await tester.pump();

      expect(position.pixels, 900);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });
  });
}
