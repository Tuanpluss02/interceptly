import 'dart:typed_data';

import 'body_location.dart';
import 'body_truncation.dart';
import 'request_filter.dart';
import 'request_summary.dart';

/// Internal record that extends [RequestSummary] with storage metadata.
///
/// Lives entirely in RAM. The list view reads only from [IndexEntry]s —
/// zero file I/O on scroll. Full body data is accessed on demand via
/// [InterceptlyEngine.loadDetail].
class IndexEntry extends RequestSummary {
  IndexEntry({
    required super.id,
    required super.method,
    required super.url,
    required super.statusCode,
    required super.durationMs,
    required super.requestSizeBytes,
    required super.responseSizeBytes,
    required super.timestamp,
    required super.hasError,
    required super.requestTruncation,
    required super.responseTruncation,
    super.requestHeaders = const {},
    super.responseHeaders = const {},
    super.requestContentType,
    super.responseContentType,
    super.errorType,
    super.errorMessage,
    required this.bodyLocation,
    this.inlineRequestBody,
    this.inlineResponseBody,
    this.fileOffset,
    this.fileLength,
    this.fileRotationCount,
    String? domain,
  }) : domain = domain ?? RequestFilter.extractDomain(url);

  /// Where the full body lives.
  final BodyLocation bodyLocation;

  /// Non-null when [bodyLocation] == [BodyLocation.memory].
  final Uint8List? inlineRequestBody;
  final Uint8List? inlineResponseBody;

  /// Non-null when [bodyLocation] == [BodyLocation.file].
  final int? fileOffset;
  final int? fileLength;

  /// Generation of the BodyStore file rotation when this entry was written.
  final int? fileRotationCount;

  /// Domain pre-parsed from [url] at creation time.
  final String domain;

  /// If disk is unavailable, keep a bounded prefix and mark data loss so
  /// neither replay nor export mistakes it for a complete body.
  IndexEntry boundFallback(int available) {
    final req = inlineRequestBody;
    final res = inlineResponseBody;
    final total = (req?.length ?? 0) + (res?.length ?? 0);
    if (total == 0 || total <= available) return this;
    final fairShare = available > 0 ? available ~/ 2 : 0;
    int limit(int other) {
      final unused = available - other;
      final share = unused > fairShare ? unused : fairShare;
      return share < 1024 ? 1024 : share;
    }

    final reqLimit = limit(res?.length ?? 0);
    final resLimit = limit(req?.length ?? 0);
    BodyTruncation lost(BodyTruncation t, int size) => BodyTruncation(
        originalBytes: t.originalBytes,
        retainedBytes: size,
        stage: TruncationStage.storage);
    return copyWith(
      inlineRequestBody:
          req != null && req.length > reqLimit ? req.sublist(0, reqLimit) : req,
      inlineResponseBody:
          res != null && res.length > resLimit ? res.sublist(0, resLimit) : res,
      requestTruncation: req != null && req.length > reqLimit
          ? lost(requestTruncation, reqLimit)
          : requestTruncation,
      responseTruncation: res != null && res.length > resLimit
          ? lost(responseTruncation, resLimit)
          : responseTruncation,
    );
  }

  /// Returns a copy of this entry with the given fields replaced.
  IndexEntry copyWith({
    String? id,
    String? method,
    String? url,
    int? statusCode,
    int? durationMs,
    int? requestSizeBytes,
    int? responseSizeBytes,
    DateTime? timestamp,
    bool? hasError,
    BodyTruncation? requestTruncation,
    BodyTruncation? responseTruncation,
    Map<String, String>? requestHeaders,
    Map<String, String>? responseHeaders,
    String? requestContentType,
    String? responseContentType,
    String? errorType,
    String? errorMessage,
    BodyLocation? bodyLocation,
    Uint8List? inlineRequestBody,
    Uint8List? inlineResponseBody,
    int? fileOffset,
    int? fileLength,
    int? fileRotationCount,
    String? domain,
  }) {
    final effectiveUrl = url ?? this.url;
    return IndexEntry(
      id: id ?? this.id,
      method: method ?? this.method,
      url: effectiveUrl,
      statusCode: statusCode ?? this.statusCode,
      durationMs: durationMs ?? this.durationMs,
      requestSizeBytes: requestSizeBytes ?? this.requestSizeBytes,
      responseSizeBytes: responseSizeBytes ?? this.responseSizeBytes,
      timestamp: timestamp ?? this.timestamp,
      hasError: hasError ?? this.hasError,
      requestTruncation: requestTruncation ?? this.requestTruncation,
      responseTruncation: responseTruncation ?? this.responseTruncation,
      requestHeaders: requestHeaders ?? this.requestHeaders,
      responseHeaders: responseHeaders ?? this.responseHeaders,
      requestContentType: requestContentType ?? this.requestContentType,
      responseContentType: responseContentType ?? this.responseContentType,
      errorType: errorType ?? this.errorType,
      errorMessage: errorMessage ?? this.errorMessage,
      bodyLocation: bodyLocation ?? this.bodyLocation,
      inlineRequestBody: inlineRequestBody ?? this.inlineRequestBody,
      inlineResponseBody: inlineResponseBody ?? this.inlineResponseBody,
      fileOffset: fileOffset ?? this.fileOffset,
      fileLength: fileLength ?? this.fileLength,
      fileRotationCount: fileRotationCount ?? this.fileRotationCount,
      domain: domain ??
          (url != null
              ? RequestFilter.extractDomain(effectiveUrl)
              : this.domain),
    );
  }
}
