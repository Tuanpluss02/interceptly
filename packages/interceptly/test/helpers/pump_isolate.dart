import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Widget tests use a fake clock. Give real isolates time to return between frames.
Future<void> pumpIsolate(WidgetTester tester) async {
  await tester.pump();
  final loading = find.byType(CircularProgressIndicator);
  for (var i = 0; i < 500 && loading.evaluate().isNotEmpty; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
  expect(loading, findsNothing);
  await tester.pumpAndSettle();
}
