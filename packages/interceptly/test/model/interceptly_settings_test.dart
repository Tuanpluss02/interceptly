import 'package:flutter_test/flutter_test.dart';
import 'package:interceptly/src/model/interceptly_settings.dart';

void main() {
  test('public defaults and copyWith preserve application choices', () {
    const settings = InterceptlySettings();
    expect(settings.maxEntries, 5000);
    expect(settings.maxBodyBytes, 5 * 1024 * 1024);
    expect(settings.maxFramesPerSession, 1000);
    final custom = settings.copyWith(
        shouldCapture: (url) => !url.contains('skip'), maxEntries: 10);
    expect(custom.copyWith(maxFramesPerSession: 3).maxEntries, 10);
    expect(custom.shouldCapture!('skip'), isFalse);
  });

  group('InterceptlySettings assertions', () {
    test('asserts on non-positive capacities', () {
      expect(() => EngineSettings(maxEntries: 0), throwsAssertionError);
      expect(() => EngineSettings(maxEntries: -1), throwsAssertionError);
      expect(() => EngineSettings(maxQueuedEvents: 0), throwsAssertionError);
      expect(() => EngineSettings(maxQueuedEvents: -1), throwsAssertionError);
      expect(
          () => EngineSettings(maxFramesPerSession: 0), throwsAssertionError);
      expect(
          () => EngineSettings(maxFramesPerSession: -1), throwsAssertionError);
      expect(
          () => EngineSettings(bodyOffloadThreshold: -1), throwsAssertionError);
      expect(() => EngineSettings(previewTruncationBytes: -1),
          throwsAssertionError);
      expect(() => EngineSettings(maxUiPreviewBytes: -1), throwsAssertionError);
    });

    test('allows non-negative boundary values for byte thresholds', () {
      expect(
        () => const EngineSettings(
          previewTruncationBytes: 0,
          bodyOffloadThreshold: 0,
          maxUiPreviewBytes: 0,
        ),
        returnsNormally,
      );
    });

    test('default configuration initializes with valid bounds', () {
      const settings = EngineSettings();
      expect(settings.maxEntries, greaterThan(0));
      expect(settings.maxQueuedEvents, greaterThan(0));
      expect(settings.maxFramesPerSession, greaterThan(0));
      expect(settings.previewTruncationBytes, greaterThanOrEqualTo(0));
      expect(settings.bodyOffloadThreshold, greaterThanOrEqualTo(0));
      expect(settings.maxUiPreviewBytes, greaterThanOrEqualTo(0));
    });

    test('copyWith enforces assertions on updated values', () {
      const settings = EngineSettings();
      expect(() => settings.copyWith(maxEntries: 0), throwsAssertionError);
      expect(() => settings.copyWith(maxQueuedEvents: 0), throwsAssertionError);
      expect(() => settings.copyWith(maxFramesPerSession: 0),
          throwsAssertionError);
      expect(() => settings.copyWith(bodyOffloadThreshold: -1),
          throwsAssertionError);
      expect(() => settings.copyWith(previewTruncationBytes: -1),
          throwsAssertionError);
      expect(
          () => settings.copyWith(maxUiPreviewBytes: -1), throwsAssertionError);
    });
  });
}
