// ignore_for_file: invalid_use_of_internal_member

import 'package:interceptly/src/model/interceptly_settings.dart'
    show EngineSettings;
import 'package:flutter_test/flutter_test.dart';
import 'package:interceptly/interceptly.dart';
import 'package:interceptly/src/engine/interceptly_engine.dart';

/// Release-guard wiring for capture and overlay.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await Interceptly.resetForTesting();
  });

  tearDown(() async {
    await Interceptly.resetForTesting();
  });

  group('engine release guard', () {
    test('release requires initialization even after enable and configure',
        () async {
      final engine = InterceptlyEngine(
          releaseMode: true,
          settings: const EngineSettings(persistToDisk: false));
      addTearDown(engine.dispose);
      expect(engine.isEnabled, isFalse);
      engine.enable();
      engine.configure(const EngineSettings(persistToDisk: false));
      expect(engine.isEnabled, isFalse);
      await engine.initialize();
      expect(engine.isEnabled, isTrue);
    });

    test('release opt-in respects pause and survives configure', () async {
      final engine = InterceptlyEngine(
          releaseMode: true,
          settings: const EngineSettings(persistToDisk: false));
      addTearDown(engine.dispose);
      engine.disable();
      await engine.initialize();
      engine.configure(const EngineSettings());
      expect(engine.isEnabled, isFalse);
      engine.enable();
      expect(engine.isEnabled, isTrue);
    });

    test('fresh engine starts enabled in debug test runs', () {
      final engine = InterceptlyEngine();
      addTearDown(engine.dispose);
      expect(engine.isEnabled, isTrue);
    });

    test('configure preserves an explicit pause with default settings', () {
      final engine = InterceptlyEngine();
      addTearDown(engine.dispose);
      engine.disable();
      expect(engine.isEnabled, isFalse);
      engine.configure(const EngineSettings());
      expect(engine.isEnabled, isFalse);
    });

    test('initialize does not resume an explicit pause', () async {
      final engine = InterceptlyEngine(
        settings: const EngineSettings(persistToDisk: false),
      );
      addTearDown(engine.dispose);
      engine.disable();
      await engine.initialize();
      expect(engine.isEnabled, isFalse);
    });

    test('second dispose returns normally after complete cleanup', () async {
      final engine = InterceptlyEngine(
        settings: const EngineSettings(persistToDisk: false),
      );
      engine.recordPending(
        id: 'dispose-rest',
        method: 'GET',
        url: 'https://api.example.com/dispose',
        timestamp: DateTime.now(),
      );
      engine.recordRealtimeConnection(
        id: 'dispose-realtime',
        url: 'wss://api.example.com/socket',
      );
      expect(engine.entries, isNotEmpty);

      await engine.dispose();

      expect(engine.isDisposed, isTrue);
      expect(engine.isEnabled, isFalse);
      expect(engine.entries, isEmpty);
      expect(engine.totalEntries, equals(0));

      await engine.dispose();

      expect(engine.isDisposed, isTrue);
      expect(engine.isEnabled, isFalse);
      expect(engine.entries, isEmpty);
      expect(engine.totalEntries, equals(0));
    });
  });
}
