/// Capture options for an application. Storage thresholds are managed internally.
sealed class InterceptlySettings {
  const factory InterceptlySettings({
    int maxEntries,
    int maxBodyBytes,
    int maxFramesPerSession,
    bool Function(String url)? shouldCapture,
  }) = EngineSettings;

  /// Maximum number of indexed exchanges (default 5000).
  int get maxEntries;

  /// Maximum bytes per body (default 5 MiB). Non-positive means unlimited.
  int get maxBodyBytes;

  /// Maximum retained frames per connection (default 1000).
  int get maxFramesPerSession;

  /// Synchronous filter applied before capturing a URL.
  bool Function(String url)? get shouldCapture;

  /// Returns a copy retaining unspecified options.
  InterceptlySettings copyWith({
    int? maxEntries,
    int? maxBodyBytes,
    int? maxFramesPerSession,
    bool Function(String url)? shouldCapture,
  });
}

/// The only implementation of the sealed public configuration.
extension StoragePolicy on InterceptlySettings {
  EngineSettings get policy => this as EngineSettings;
}

/// Internal overrides for isolated storage and queue tests.
final class EngineSettings implements InterceptlySettings {
  const EngineSettings({
    this.bodyOffloadThreshold = 50 * 1024,
    this.realtimeBodyOffloadThreshold = 32 * 1024,
    this.previewTruncationBytes = 16 * 1024,
    this.maxBodyBytes = 5 * 1024 * 1024,
    int? maxUiPreviewBytes,
    this.maxQueuedEvents = 500,
    this.maxEntries = 5000,
    this.maxFramesPerSession = 1000,
    this.maxTotalRealtimeFrames = 5000,
    this.pendingTimeout = const Duration(seconds: 45),
    this.shouldCapture,
    this.persistToDisk = true,
  })  : _previewOverride = maxUiPreviewBytes,
        assert(maxEntries > 0, 'maxEntries must be greater than 0'),
        assert(maxQueuedEvents > 0, 'maxQueuedEvents must be greater than 0'),
        assert(
          maxFramesPerSession > 0,
          'maxFramesPerSession must be greater than 0',
        ),
        assert(
          maxTotalRealtimeFrames > 0,
          'maxTotalRealtimeFrames must be greater than 0',
        ),
        assert(
          previewTruncationBytes >= 0,
          'previewTruncationBytes must be non-negative',
        ),
        assert(
          bodyOffloadThreshold >= 0,
          'bodyOffloadThreshold must be non-negative',
        ),
        assert(
          realtimeBodyOffloadThreshold >= 0,
          'realtimeBodyOffloadThreshold must be non-negative',
        ),
        assert(
          maxUiPreviewBytes == null || maxUiPreviewBytes >= 0,
          'maxUiPreviewBytes must be non-negative',
        );

  /// Body size (bytes) above which data is offloaded to the temp file.
  /// Below this threshold the raw bytes are kept inline in RAM.
  final int bodyOffloadThreshold;

  /// Body size (bytes) above which realtime frames are offloaded to temp file.
  /// Defaults to 32 KB (32 * 1024). Below this threshold the raw payload is kept in RAM.
  final int realtimeBodyOffloadThreshold;

  /// Inline byte budget for pending request rows still waiting for a response.
  /// When a pending body exceeds [maxBodyBytes], only this many leading bytes
  /// are kept in RAM; smaller bodies are kept whole.
  final int previewTruncationBytes;

  /// Hard cap: bodies larger than this are truncated before storage.
  /// Defaults to 5 MB (5 * 1024 * 1024). Values <= 0 indicate unlimited storage.
  @override
  final int maxBodyBytes;

  final int? _previewOverride;
  static const _previewCeiling = 10 * 1024 * 1024;

  /// Bound UI memory even when capture is unlimited.
  int get maxUiPreviewBytes =>
      _previewOverride ??
      (maxBodyBytes <= 0 || maxBodyBytes > _previewCeiling
          ? _previewCeiling
          : maxBodyBytes);

  /// Maximum number of pending capture events in the writer queue.
  /// When full, the oldest unprocessed item is dropped.
  final int maxQueuedEvents;

  /// Maximum number of `IndexEntry` items kept in the in-memory index.
  /// When exceeded, the oldest entry is removed.
  @override
  final int maxEntries;

  /// Maximum number of `RealtimeFrame` items kept in memory per realtime session.
  /// When exceeded, the oldest frame in the session is evicted.
  /// Defaults to 1000.
  @override
  final int maxFramesPerSession;

  /// Global maximum number of `RealtimeFrame` items kept in memory across all sessions.
  /// When exceeded, frames from closed sessions are prioritized for eviction.
  /// Defaults to 5000.
  final int maxTotalRealtimeFrames;

  /// Duration after which an uncompleted pending request is marked as timed out.
  final Duration pendingTimeout;

  /// Optional predicate to exclude URLs or requests from being captured.
  ///
  /// Evaluated synchronously on every request URL before capture processing.
  /// If [shouldCapture] returns `false`, the request is completely ignored and
  /// not stored in memory, pending tracker, or background storage.
  ///
  /// Note: The predicate must be lightweight and fast to avoid adding latency
  /// to request initiation. It receives the request URL string before sanitization.
  @override
  final bool Function(String url)? shouldCapture;

  /// Whether to persist offloaded request/response bodies to a temporary file on disk.
  ///
  /// When `true` (the default), payloads exceeding [bodyOffloadThreshold] are
  /// streamed to a session-scoped temporary file to conserve RAM.
  ///
  /// When `false` (memory-only mode), all captured payloads are retained inline in
  /// memory up to [maxBodyBytes], and no disk writes or temporary files are created.
  final bool persistToDisk;

  /// Convenience getter indicating whether memory-only mode is active.
  /// Equivalent to `!persistToDisk`.
  bool get memoryOnly => !persistToDisk;

  @override
  EngineSettings copyWith({
    int? bodyOffloadThreshold,
    int? realtimeBodyOffloadThreshold,
    int? previewTruncationBytes,
    int? maxBodyBytes,
    int? maxUiPreviewBytes,
    int? maxQueuedEvents,
    int? maxEntries,
    int? maxFramesPerSession,
    int? maxTotalRealtimeFrames,
    Duration? pendingTimeout,
    bool Function(String url)? shouldCapture,
    bool? persistToDisk,
  }) {
    return EngineSettings(
      bodyOffloadThreshold: bodyOffloadThreshold ?? this.bodyOffloadThreshold,
      realtimeBodyOffloadThreshold:
          realtimeBodyOffloadThreshold ?? this.realtimeBodyOffloadThreshold,
      previewTruncationBytes:
          previewTruncationBytes ?? this.previewTruncationBytes,
      maxBodyBytes: maxBodyBytes ?? this.maxBodyBytes,
      maxUiPreviewBytes: maxUiPreviewBytes ?? _previewOverride,
      maxQueuedEvents: maxQueuedEvents ?? this.maxQueuedEvents,
      maxEntries: maxEntries ?? this.maxEntries,
      maxFramesPerSession: maxFramesPerSession ?? this.maxFramesPerSession,
      maxTotalRealtimeFrames:
          maxTotalRealtimeFrames ?? this.maxTotalRealtimeFrames,
      pendingTimeout: pendingTimeout ?? this.pendingTimeout,
      shouldCapture: shouldCapture ?? this.shouldCapture,
      persistToDisk: persistToDisk ?? this.persistToDisk,
    );
  }
}
