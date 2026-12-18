import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../capture/body_bytes.dart';
import '../model/body_location.dart';
import '../model/realtime_frame.dart';
import 'realtime_body_store.dart';

String _previewText((String, int) args) {
  final (text, limit) = args;
  return truncateUtf8(
      text.length > limit ? text.substring(0, limit) : text, limit);
}

String _decodePreview(Uint8List bytes) {
  var start = bytes.length - 1;
  while (start > 0 && bytes[start] & 0xc0 == 0x80) {
    start--;
  }
  final lead = bytes[start];
  final width = lead >= 0xf0
      ? 4
      : lead >= 0xe0
          ? 3
          : lead >= 0xc0
              ? 2
              : 1;
  return utf8.decode(
      start + width > bytes.length
          ? Uint8List.sublistView(bytes, 0, start)
          : bytes,
      allowMalformed: true);
}

String _decodeFrame(Uint8List bytes) =>
    utf8.decode(bytes, allowMalformed: true);

/// Distinct from text frames, even if a server sends the same error text.
enum PayloadFailure {
  expired('Payload expired due to file rotation'),
  unavailable('Payload unavailable'),
  incomplete('Payload is incomplete');

  const PayloadFailure(this.message);
  final String message;
}

/// A high-performance, dynamic circular buffer that grows on demand from a small
/// initial allocation up to [maxCapacity], and then operates as an O(1) ring buffer.
class DynamicCircularBuffer {
  /// Creates a dynamic circular buffer with [maxCapacity] and [initialCapacity].
  DynamicCircularBuffer({required int maxCapacity, int initialCapacity = 16})
      : _maxCapacity = maxCapacity,
        _capacity = initialCapacity.clamp(1, maxCapacity) {
    _buffer = List<RealtimeFrame?>.filled(_capacity, null);
  }

  int _maxCapacity;
  int _capacity;
  late List<RealtimeFrame?> _buffer;
  int _head = 0;
  int _count = 0;
  int _inlineBytes = 0;
  int get inlineBytes => _inlineBytes;
  // In-flight writes are transient. Only settled memory frames should
  // influence the offload decision for subsequent small messages.
  final _writing = Set<RealtimeFrame>.identity();
  int _writingBytes = 0;
  int get settledBytes => _inlineBytes - _writingBytes;

  static int _size(RealtimeFrame frame) {
    if (frame.location != BodyLocation.memory) return 0;
    return frame.preEncodedBytes?.length ??
        frame.binaryPayload?.length ??
        (frame.textPayload == null ? 0 : utf8ByteLength(frame.textPayload!));
  }

  void _removeSize(RealtimeFrame frame) {
    final size = _size(frame);
    _inlineBytes -= size;
    if (_writing.remove(frame)) _writingBytes -= size;
  }

  /// Current number of items in the buffer.
  int get count => _count;

  /// True if buffer has no elements.
  bool get isEmpty => _count == 0;

  /// True if buffer contains at least one element.
  bool get isNotEmpty => _count > 0;

  /// Current allocated capacity of the internal buffer.
  int get capacity => _capacity;

  /// Maximum allowed capacity before overwriting oldest items.
  int get maxCapacity => _maxCapacity;

  /// Appends [item] to the buffer.
  ///
  /// Expands capacity exponentially (up to [_maxCapacity]) when full.
  /// Once [_maxCapacity] is reached, overwrites the oldest element in O(1).
  void add(RealtimeFrame item, {bool writing = false}) {
    final size = _size(item);
    _inlineBytes += size;
    if (writing && _writing.add(item)) _writingBytes += size;
    if (_count < _capacity) {
      final index = (_head + _count) % _capacity;
      _buffer[index] = item;
      _count++;
      return;
    }

    if (_capacity < _maxCapacity) {
      _grow();
      final index = (_head + _count) % _capacity;
      _buffer[index] = item;
      _count++;
      return;
    }

    _removeSize(_buffer[_head]!);
    _buffer[_head] = item;
    _head = (_head + 1) % _capacity;
  }

  void _grow() {
    final newCapacity = (_capacity * 2).clamp(1, _maxCapacity);
    final newBuffer = List<RealtimeFrame?>.filled(newCapacity, null);
    for (var i = 0; i < _count; i++) {
      newBuffer[i] = _buffer[(_head + i) % _capacity];
    }
    _buffer = newBuffer;
    _capacity = newCapacity;
    _head = 0;
  }

  /// Removes and returns the oldest item from the buffer in O(1).
  RealtimeFrame? evictOldest() {
    if (_count == 0) return null;
    final item = _buffer[_head];
    _removeSize(item!);
    _buffer[_head] = null;
    _head = (_head + 1) % _capacity;
    _count--;
    return item;
  }

  /// Accesses element at logical [index] in FIFO order (0 = oldest).
  RealtimeFrame operator [](int index) {
    if (index < 0 || index >= _count) {
      throw RangeError.index(index, this, 'index', null, _count);
    }
    return _buffer[(_head + index) % _capacity]!;
  }

  /// Replaces a frame by its [id] in-place, returning true if found.
  ///
  /// Searches backwards from tail (`count - 1` down to 0) for $O(1)$ hits on freshly appended frames.
  bool replaceById(String id, RealtimeFrame newFrame) {
    for (var i = _count - 1; i >= 0; i--) {
      final index = (_head + i) % _capacity;
      if (_buffer[index]?.id == id) {
        _removeSize(_buffer[index]!);
        _inlineBytes += _size(newFrame);
        _buffer[index] = newFrame;
        return true;
      }
    }
    return false;
  }

  /// Updates maximum capacity, evicting oldest items if current count exceeds [newMaxCapacity].
  void updateMaxCapacity(int newMaxCapacity) {
    _maxCapacity = newMaxCapacity;
    while (_count > _maxCapacity) {
      evictOldest();
    }
    if (_capacity > _maxCapacity) {
      final newCapacity = _maxCapacity;
      final newBuffer = List<RealtimeFrame?>.filled(newCapacity, null);
      for (var i = 0; i < _count; i++) {
        newBuffer[i] = _buffer[(_head + i) % _capacity];
      }
      _buffer = newBuffer;
      _capacity = newCapacity;
      _head = 0;
    }
  }

  /// Clears all elements from the buffer.
  void clear() {
    _buffer.fillRange(0, _capacity, null);
    _head = 0;
    _count = 0;
    _inlineBytes = 0;
    _writingBytes = 0;
    _writing.clear();
  }
}

/// Zero-allocation, unmodifiable live [ListBase] view of a [DynamicCircularBuffer].
class _RealtimeBufferListView extends ListBase<RealtimeFrame> {
  _RealtimeBufferListView(this._store, this._sessionId);

  final RealtimeStore _store;
  final String _sessionId;

  DynamicCircularBuffer? get _buffer => _store._buffersBySession[_sessionId];

  @override
  int get length => _buffer?.count ?? 0;

  @override
  set length(int newLength) =>
      throw UnsupportedError('Realtime frame view is unmodifiable');

  @override
  RealtimeFrame operator [](int index) {
    final b = _buffer;
    if (b == null || index < 0 || index >= b.count) {
      throw RangeError.index(index, this, 'index', null, length);
    }
    return b[index];
  }

  @override
  void operator []=(int index, RealtimeFrame value) =>
      throw UnsupportedError('Realtime frame view is unmodifiable');
}

/// Clean-sheet in-memory realtime frame store with dynamic circular buffers,
/// zero-allocation ListBase views, and global budget coordination.
@internal
class RealtimeStore {
  /// Creates a [RealtimeStore] with [maxFramesPerSession] and [onThrottledBatch].
  RealtimeStore({
    required int maxFramesPerSession,
    required VoidCallback onThrottledBatch,
    int maxTotalRealtimeFrames = 5000,
    int maxSessions = 50,
  })  : _maxFramesPerSession = maxFramesPerSession,
        _onThrottledBatch = onThrottledBatch,
        _maxTotalRealtimeFrames = maxTotalRealtimeFrames,
        _maxSessions = maxSessions;

  int _maxFramesPerSession;
  int _maxTotalRealtimeFrames;
  int _maxSessions;
  final VoidCallback _onThrottledBatch;

  final Map<String, DynamicCircularBuffer> _buffersBySession = {};
  final Map<String, _RealtimeBufferListView> _viewsBySession = {};
  final Map<String, _SessionCountsNotifier> _notifiersBySession = {};
  final Map<String, RealtimeFrameCounts> _liveCountsBySession = {};
  final Set<String> _dirtyNotifierSessions = {};
  final Set<String> _closedSessions = {};

  /// Number of session count entries currently retained in memory.
  @visibleForTesting
  int get trackedCountsSessionCount => _liveCountsBySession.length;

  /// Number of session count notifiers currently retained in memory.
  @visibleForTesting
  int get trackedNotifierSessionCount => _notifiersBySession.length;

  int _totalFramesAcrossSessions = 0;
  String? _lastActiveSessionId;
  Timer? _throttleTimer;
  bool _hasPendingNotification = false;
  bool _isDisposed = false;

  final RealtimeBodyStore _bodyStore =
      RealtimeBodyStore(segmentBytes: 5 * 1024 * 1024);
  String? _diskDirPath;
  Future<void>? _diskInitFuture;

  /// Underlying [RealtimeBodyStore] managing persisted frame bodies.
  RealtimeBodyStore get bodyStore => _bodyStore;

  /// Ensures disk storage is ready for offloading large frame payloads.
  Future<void> ensureDiskStorageInitialized({
    required bool persistToDisk,
    required String engineId,
  }) {
    if (_bodyStore.isInitialized || _isDisposed) {
      return Future<void>.value();
    }
    return _diskInitFuture ??= _performDiskStorageInit(
      persistToDisk: persistToDisk,
      engineId: engineId,
    );
  }

  Future<void> _performDiskStorageInit({
    required bool persistToDisk,
    required String engineId,
  }) async {
    if (_bodyStore.isInitialized || _isDisposed) return;
    String dirPath;
    if (persistToDisk) {
      try {
        final dir = await getTemporaryDirectory();
        dirPath = dir.path;
      } catch (_) {
        dirPath = Directory.systemTemp.path;
      }
    } else {
      dirPath = Directory.systemTemp.path;
    }
    _diskDirPath = dirPath;
    try {
      await _bodyStore.initForWrite(
        dirPath,
        fileName: 'interceptly_${engineId}_realtime.tmp',
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
            '[Interceptly] Failed to initialize realtime disk storage: $e');
      }
    }
  }

  /// Total count of frames stored across all sessions.
  int get totalFramesAcrossSessions => _totalFramesAcrossSessions;

  DynamicCircularBuffer _getOrCreateBuffer(String sessionId) {
    var buffer = _buffersBySession[sessionId];
    if (buffer == null) {
      buffer = DynamicCircularBuffer(maxCapacity: _maxFramesPerSession);
      _buffersBySession[sessionId] = buffer;
      _lastActiveSessionId = sessionId;
    } else if (_lastActiveSessionId != sessionId) {
      _buffersBySession.remove(sessionId);
      _buffersBySession[sessionId] = buffer;
      _lastActiveSessionId = sessionId;
    }
    return buffer;
  }

  void _enforceMaxSessions({String? incomingSessionId}) {
    if (_buffersBySession.length <= _maxSessions) return;

    final emptyKeys = <String>[];
    for (final entry in _buffersBySession.entries) {
      if (entry.key != incomingSessionId && entry.value.count == 0) {
        emptyKeys.add(entry.key);
      }
    }
    for (final key in emptyKeys) {
      _evictSession(key);
      if (_buffersBySession.length <= _maxSessions) return;
    }

    final closedKeys = <String>[];
    for (final key in _buffersBySession.keys) {
      if (key != incomingSessionId && _closedSessions.contains(key)) {
        closedKeys.add(key);
      }
    }
    for (final key in closedKeys) {
      _evictSession(key);
      if (_buffersBySession.length <= _maxSessions) return;
    }

    while (_buffersBySession.length > _maxSessions) {
      final keyToEvict = _buffersBySession.keys.firstWhere(
        (k) =>
            k != incomingSessionId &&
            !(_notifiersBySession[k]?.hasActiveListeners ?? false),
        orElse: () => _buffersBySession.keys.firstWhere(
          (k) => k != incomingSessionId,
          orElse: () => _buffersBySession.keys.first,
        ),
      );
      _evictSession(keyToEvict);
    }
  }

  void _evictSession(String sessionId) {
    if (_lastActiveSessionId == sessionId) {
      _lastActiveSessionId = null;
    }
    final buffer = _buffersBySession.remove(sessionId);
    if (buffer != null) {
      _totalFramesAcrossSessions -= buffer.count;
      buffer.clear();
    }
    _viewsBySession.remove(sessionId);
    _closedSessions.remove(sessionId);
    final notifier = _notifiersBySession[sessionId];
    if (notifier != null && notifier.hasActiveListeners) {
      return;
    }
    _dirtyNotifierSessions.remove(sessionId);
    _liveCountsBySession.remove(sessionId);
    if (notifier != null) {
      _notifiersBySession.remove(sessionId);
      notifier.value = const RealtimeFrameCounts();
      notifier.dispose();
    }
  }

  /// Appends [frame] to the session buffer, enforces global budget, and optionally offloads large payloads to disk.
  Future<void> recordFrame(
    RealtimeFrame frame, {
    bool persistToDisk = false,
    int offloadThreshold = 32768,
    String? engineId,
  }) {
    final writing = persistToDisk &&
        frame.location == BodyLocation.memory &&
        (frame.payloadSizeBytes >= offloadThreshold ||
            _settledBytes + DynamicCircularBuffer._size(frame) >
                8 * 1024 * 1024);
    recordFrameSync(frame, writing: writing);
    if (writing) {
      return _offloadAndReplaceFrame(frame, engineId: engineId);
    }
    return Future<void>.value();
  }

  /// Appends [frame] to the session buffer synchronously, enforces global budget, and updates counters.
  void recordFrameSync(RealtimeFrame frame, {bool writing = false}) {
    if (_isDisposed) return;

    final buffer = _getOrCreateBuffer(frame.sessionId);
    final countBefore = buffer.count;
    buffer.add(frame, writing: writing);
    final countAfter = buffer.count;

    if (countAfter > countBefore) {
      _totalFramesAcrossSessions++;
    }

    _enforceMaxSessions(incomingSessionId: frame.sessionId);
    _enforceGlobalBudget();

    final currentCounts =
        _liveCountsBySession[frame.sessionId] ?? const RealtimeFrameCounts();
    _liveCountsBySession[frame.sessionId] =
        currentCounts.copyWithIncrement(direction: frame.direction);
    _dirtyNotifierSessions.add(frame.sessionId);

    _scheduleNotification();
  }

  int get _settledBytes =>
      _buffersBySession.values.fold<int>(0, (sum, b) => sum + b.settledBytes);

  void _retainAfterFailure(RealtimeFrame frame) {
    if (_isDisposed) return;
    final available = 8 * 1024 * 1024 - _settledBytes;
    final limit = available < 1024 ? 1024 : available;
    final binary = frame.binaryPayload;
    final text = frame.textPayload;
    final replacement = RealtimeFrame(
      id: frame.id,
      sessionId: frame.sessionId,
      timestamp: frame.timestamp,
      type: frame.type,
      direction: frame.direction,
      eventName: frame.eventName,
      payloadSizeBytes: frame.payloadSizeBytes,
      shortPreview: frame.shortPreview,
      binaryPayload: binary != null && binary.length > limit
          ? binary.sublist(0, limit)
          : binary,
      textPayload: text == null || frame.payloadSizeBytes <= limit
          ? text
          : truncateUtf8(
              text.length > limit ? text.substring(0, limit) : text, limit),
    );
    if (replaceFrame(replacement)) {
      _dirtyNotifierSessions.add(frame.sessionId);
      _scheduleNotification();
    }
  }

  Future<void> _offloadAndReplaceFrame(
    RealtimeFrame frame, {
    String? engineId,
  }) async {
    if (!_bodyStore.isInitialized && engineId != null) {
      await ensureDiskStorageInitialized(
        persistToDisk: true,
        engineId: engineId,
      );
    }
    if (!_bodyStore.isInitialized || _isDisposed) {
      _retainAfterFailure(frame);
      return;
    }

    final Uint8List bytes = frame.preEncodedBytes ??
        (frame.type == FrameType.text
            ? Uint8List.fromList(utf8.encode(frame.textPayload ?? ''))
            : frame.binaryPayload ?? Uint8List(0));

    try {
      final (offset, length, rotation) = await _bodyStore.append(bytes);

      final offloaded = RealtimeFrame.offloaded(
        id: frame.id,
        sessionId: frame.sessionId,
        direction: frame.direction,
        timestamp: frame.timestamp,
        type: frame.type,
        payloadSizeBytes: frame.payloadSizeBytes,
        shortPreview: frame.shortPreview,
        fileOffset: offset,
        fileLength: length,
        rotationCount: rotation,
        eventName: frame.eventName,
      );

      replaceFrame(offloaded);
    } catch (error) {
      _retainAfterFailure(frame);
      debugPrint(
          '[Interceptly] realtime body offload fallback to memory: $error');
    }
  }

  /// Loads full payload for [frame] asynchronously from disk or memory.
  ///
  /// Snapshots the body store generation before disk reads and revalidates
  /// afterwards; a rotation or reset mid-read returns a typed failure
  /// instead of new-session bytes aliased as the old frame.
  Future<Object> loadPayload(RealtimeFrame frame, {int? previewLimit}) async {
    if (frame.location == BodyLocation.memory) {
      if (frame.type == FrameType.text) {
        final text = frame.textPayload ?? '';
        if (previewLimit != null && frame.payloadSizeBytes > previewLimit) {
          return compute(_previewText, (text, previewLimit));
        }
        return text;
      }
      final binary = frame.binaryPayload ?? Uint8List(0);
      return previewLimit != null && binary.length > previewLimit
          ? Uint8List.sublistView(binary, 0, previewLimit)
          : binary;
    }

    if (frame.rotationCount != null &&
        frame.rotationCount! < _bodyStore.rotationCount) {
      return PayloadFailure.expired;
    }

    if (!_bodyStore.isInitialized) {
      return PayloadFailure.unavailable;
    }

    final offset = frame.fileOffset;
    final stored = frame.fileLength;
    final length =
        stored != null && previewLimit != null && stored > previewLimit
            ? previewLimit
            : stored;
    if (offset == null || length == null || length <= 0) {
      return PayloadFailure.unavailable;
    }

    try {
      final rotBefore = _bodyStore.rotationCount;
      final bytes = await _bodyStore.readBytes(offset, length);
      final rotAfter = _bodyStore.rotationCount;
      if (frame.rotationCount != null && frame.rotationCount! < rotAfter) {
        return PayloadFailure.expired;
      }
      if (rotBefore != rotAfter) {
        return PayloadFailure.expired;
      }
      if (bytes.length < length) {
        return PayloadFailure.incomplete;
      }
      if (frame.type == FrameType.text) {
        final decode =
            stored != null && stored > length ? _decodePreview : _decodeFrame;
        return bytes.length > 50 * 1024
            ? await compute(decode, bytes)
            : decode(bytes);
      }
      return bytes;
    } catch (e) {
      if (e is FileSystemException && e.message.contains('rotated')) {
        return PayloadFailure.expired;
      }
      return PayloadFailure.unavailable;
    }
  }

  /// Resets disk storage file during clear operations.
  Future<void> resetDiskStorage() async {
    if (_bodyStore.isInitialized && _diskDirPath != null) {
      await _bodyStore.resetFile(_diskDirPath!);
    }
    _diskInitFuture = null;
  }

  /// Replaces an existing frame in the session buffer (e.g. after offloading to disk).
  bool replaceFrame(RealtimeFrame newFrame) {
    if (_isDisposed) return false;
    final buffer = _buffersBySession[newFrame.sessionId];
    if (buffer == null) return false;
    return buffer.replaceById(newFrame.id, newFrame);
  }

  void _enforceGlobalBudget() {
    if (_totalFramesAcrossSessions <= _maxTotalRealtimeFrames ||
        _totalFramesAcrossSessions <= 0) {
      return;
    }

    final deficit = _totalFramesAcrossSessions - _maxTotalRealtimeFrames;
    var remainingDeficit = deficit;

    for (final closedKey in _closedSessions) {
      if (remainingDeficit <= 0) break;
      final buf = _buffersBySession[closedKey];
      if (buf != null && buf.count > 0) {
        final toEvict =
            buf.count < remainingDeficit ? buf.count : remainingDeficit;
        for (var i = 0; i < toEvict; i++) {
          buf.evictOldest();
        }
        _totalFramesAcrossSessions -= toEvict;
        remainingDeficit -= toEvict;
      }
    }

    if (remainingDeficit > 0) {
      for (final key in _buffersBySession.keys) {
        if (remainingDeficit <= 0) break;
        final buf = _buffersBySession[key];
        if (buf != null && buf.count > 0) {
          final toEvict =
              buf.count < remainingDeficit ? buf.count : remainingDeficit;
          for (var i = 0; i < toEvict; i++) {
            buf.evictOldest();
          }
          _totalFramesAcrossSessions -= toEvict;
          remainingDeficit -= toEvict;
        }
      }
    }
  }

  void _scheduleNotification() {
    if (_isDisposed) return;
    _hasPendingNotification = true;
    _throttleTimer ??= Timer(const Duration(milliseconds: 100), () {
      _throttleTimer = null;
      if (_hasPendingNotification && !_isDisposed) {
        _hasPendingNotification = false;
        for (final sessionId in _dirtyNotifierSessions) {
          final notifier = _notifiersBySession[sessionId];
          final liveCount = _liveCountsBySession[sessionId];
          if (notifier != null && liveCount != null) {
            notifier.value = liveCount;
          }
        }
        _dirtyNotifierSessions.clear();
        _onThrottledBatch();
      }
    });
  }

  /// Returns an unmodifiable, live [ListBase] view of the captured frames for [sessionId].
  List<RealtimeFrame> getRealtimeFrames(String sessionId) {
    if (_isDisposed) return const <RealtimeFrame>[];
    return _viewsBySession.putIfAbsent(
      sessionId,
      () => _RealtimeBufferListView(this, sessionId),
    );
  }

  /// Returns the per-session [ValueListenable] for reactive frame count updates.
  ///
  /// Keeps [_liveCountsBySession] when the buffer still exists so a future
  /// notifier reseeds with correct counts; only drops the dirty flag.
  ValueListenable<RealtimeFrameCounts> getFrameCountsNotifier(
      String sessionId) {
    final existing = _notifiersBySession[sessionId];
    if (existing != null) return existing;

    if (_notifiersBySession.length >= _maxSessions) {
      final orphanKeys = _notifiersBySession.entries
          .where((e) =>
              !_buffersBySession.containsKey(e.key) &&
              !e.value.hasActiveListeners)
          .map((e) => e.key)
          .toList();
      for (final key in orphanKeys) {
        _liveCountsBySession.remove(key);
        _dirtyNotifierSessions.remove(key);
        _notifiersBySession.remove(key)?.dispose();
      }
      final inactiveKeys = _notifiersBySession.entries
          .where((e) => !e.value.hasActiveListeners)
          .map((e) => e.key)
          .toList();
      for (final key in inactiveKeys) {
        if (_notifiersBySession.length < _maxSessions) break;
        _dirtyNotifierSessions.remove(key);
        _notifiersBySession.remove(key)?.dispose();
      }
    }

    final created = _SessionCountsNotifier(
      _liveCountsBySession[sessionId] ?? const RealtimeFrameCounts(),
      onNoListeners: () => _onNotifierAllListenersRemoved(sessionId),
    );
    _notifiersBySession[sessionId] = created;
    return created;
  }

  /// Handles removal of the last listener on the [sessionId] notifier.
  ///
  /// When the buffer is still live, keeps counts for reseed and drops
  /// the dirty flag only.
  void _onNotifierAllListenersRemoved(String sessionId) {
    if (_isDisposed) return;
    final notifier = _notifiersBySession[sessionId];
    if (notifier == null || notifier.hasActiveListeners) return;
    if (!_buffersBySession.containsKey(sessionId)) {
      _dirtyNotifierSessions.remove(sessionId);
      _liveCountsBySession.remove(sessionId);
      _notifiersBySession.remove(sessionId);
      notifier.dispose();
    } else if (_notifiersBySession.length > _maxSessions) {
      _dirtyNotifierSessions.remove(sessionId);
      _notifiersBySession.remove(sessionId);
      notifier.dispose();
    }
  }

  /// Returns the current total incoming and outgoing frame counts for [sessionId].
  RealtimeFrameCounts getFrameCounts(String sessionId) {
    if (_isDisposed) return const RealtimeFrameCounts();
    return _liveCountsBySession[sessionId] ?? const RealtimeFrameCounts();
  }

  bool isClosed(String id) => _closedSessions.contains(id);
  void markSessionOpen(String id) => _closedSessions.remove(id);

  /// Marks [sessionId] as closed, prioritizing its frames for eviction under memory pressure.
  void markSessionClosed(String sessionId) {
    _closedSessions.add(sessionId);
  }

  /// Updates maximum capacity for all current and future session buffers.
  void updateMaxFramesPerSession(int maxFrames) {
    _maxFramesPerSession = maxFrames;
    var newTotal = 0;
    for (final buffer in _buffersBySession.values) {
      buffer.updateMaxCapacity(maxFrames);
      newTotal += buffer.count;
    }
    _totalFramesAcrossSessions = newTotal;
    _enforceGlobalBudget();
  }

  /// Updates global limits across all realtime sessions.
  void updateGlobalCapacity({int? maxTotalFrames, int? maxSessions}) {
    if (maxTotalFrames != null && maxTotalFrames > 0) {
      _maxTotalRealtimeFrames = maxTotalFrames;
      _enforceGlobalBudget();
    }
    if (maxSessions != null && maxSessions > 0) {
      _maxSessions = maxSessions;
      _enforceMaxSessions();
    }
  }

  /// Clears all stored frames and resets session tracking.
  void clear() {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    _hasPendingNotification = false;
    _dirtyNotifierSessions.clear();
    _liveCountsBySession.clear();
    for (final buffer in _buffersBySession.values) {
      buffer.clear();
    }
    _buffersBySession.clear();
    _viewsBySession.clear();
    final unusedNotifierIds = <String>[];
    _notifiersBySession.forEach((sessionId, notifier) {
      notifier.value = const RealtimeFrameCounts();
      if (!notifier.hasActiveListeners) {
        notifier.dispose();
        unusedNotifierIds.add(sessionId);
      }
    });
    for (final sessionId in unusedNotifierIds) {
      _notifiersBySession.remove(sessionId);
    }
    _closedSessions.clear();
    _totalFramesAcrossSessions = 0;
  }

  /// Disposes the store, canceling background timers, clearing buffers, and closing disk storage.
  Future<void> dispose() async {
    _isDisposed = true;
    _throttleTimer?.cancel();
    _throttleTimer = null;
    _diskInitFuture = null;
    for (final notifier in _notifiersBySession.values) {
      notifier.dispose();
    }
    _notifiersBySession.clear();
    clear();
    await _bodyStore.dispose();
  }
}

class _SessionCountsNotifier extends ValueNotifier<RealtimeFrameCounts> {
  _SessionCountsNotifier(
    super.value, {
    this.onNoListeners,
  });

  final VoidCallback? onNoListeners;

  bool get hasActiveListeners => hasListeners;

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      onNoListeners?.call();
    }
  }
}
