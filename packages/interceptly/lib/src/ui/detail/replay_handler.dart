import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'dart:io';

import 'package:interceptly/src/ui/material_compat.dart';

import '../../capture/stream_capture.dart';
import '../../model/raw_capture.dart';
import '../../model/body_truncation.dart';
import '../../model/request_record.dart';
import '../../engine/body_decode_service.dart';
import '../../engine/interceptly_engine.dart';
import '../interceptly_theme.dart';
import '../widgets/toast_notification.dart';
import 'custom_request_page.dart';

/// Handles replaying requests and opening custom request edit views.
class ReplayHandler {
  const ReplayHandler({
    required this.context,
    required this.engine,
    this.clientFactory,
    this.confirmDialog,
  });

  final BuildContext context;
  final InterceptlyEngine engine;

  final HttpClient Function()? clientFactory;

  final Future<bool> Function(BuildContext context, String method)?
      confirmDialog;

  void showReplayMenu(RequestRecord record) {
    showModalBottomSheet(
      context: context,
      backgroundColor: InterceptlyTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
      builder: (context) => Theme(
        data: InterceptlyTheme.themeData(context: context),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: InterceptlyTheme.controlMuted,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              ListTile(
                leading: const Icon(
                  Icons.refresh,
                  color: InterceptlyTheme.indigo500,
                ),
                title: Text(
                  'Retry Request',
                  style: InterceptlyTheme.typography.bodyMediumMedium.copyWith(
                    color: InterceptlyTheme.textPrimary,
                  ),
                ),
                onTap: () {
                  Navigator.pop(context);
                  retry(record, confirm: true);
                },
              ),
              Divider(color: InterceptlyTheme.dividerSubtle, height: 1),
              ListTile(
                leading: const Icon(
                  Icons.edit_note,
                  color: InterceptlyTheme.indigo500,
                ),
                title: Text(
                  'Duplicate & Edit',
                  style: InterceptlyTheme.typography.bodyMediumMedium.copyWith(
                    color: InterceptlyTheme.textPrimary,
                  ),
                ),
                onTap: () {
                  Navigator.pop(context);
                  duplicateAndEdit(record);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Retries sending [record] with same headers, URL, and payload.
  ///
  /// Prompts for confirmation before replaying any method when a
  /// confirmation UI is available. When the captured body lost bytes,
  /// replay is blocked unless [allowTruncatedReplay] is true.
  Future<void> retry(RequestRecord record,
      {bool? confirm, bool allowTruncatedReplay = false}) async {
    if (_isUnsupportedMethod(record.method)) {
      ToastNotification.show(
        'Retry is not supported for ${record.method}',
        contextHint: context,
      );
      return;
    }

    if (record.requestSizeBytes > 0 &&
        record.requestBodyBytes == null &&
        (record.requestBodyPreview == null ||
            _isPlaceholder(record.requestBodyPreview))) {
      ToastNotification.show('Original request body unavailable',
          contextHint: context);
      return;
    }
    var effectiveAllowTruncated = allowTruncatedReplay;
    final shouldPrompt =
        confirm ?? (confirmDialog != null || clientFactory == null);
    if (shouldPrompt) {
      final confirmed = await _confirmNonIdempotent(
        record.method,
        isTruncated: record.requestTruncation.hasDataLoss,
      );
      if (!confirmed) return;
      if (record.requestTruncation.hasDataLoss) {
        effectiveAllowTruncated = true;
      }
    }

    await _sendRequest(
      method: record.method,
      url: record.url,
      headers: Map<String, String>.from(record.requestHeaders),
      body: record.requestBodyPreview,
      bodyBytes: record.requestBodyBytes,
      truncation: record.requestTruncation,
      allowTruncatedReplay: effectiveAllowTruncated,
    );
  }

  Future<void> duplicateAndEdit(RequestRecord record) async {
    if (_isUnsupportedMethod(record.method)) {
      ToastNotification.show(
        'Edit/Replay is not supported for ${record.method}',
        contextHint: context,
      );
      return;
    }

    final uri = Uri.tryParse(record.url);
    final baseUrl =
        uri?.removeFragment().toString().split('?').first ?? record.url;
    final fragment = uri != null && uri.hasFragment ? '#${uri.fragment}' : '';

    String initialBodyText = '';
    if (record.requestBodyBytes != null &&
        record.requestBodyBytes!.isNotEmpty) {
      try {
        initialBodyText = utf8.decode(record.requestBodyBytes!);
      } catch (_) {
        final rawBody = record.requestBodyPreview;
        initialBodyText =
            (rawBody != null && !_isPlaceholder(rawBody)) ? rawBody : '';
      }
    } else {
      final rawBody = record.requestBodyPreview;
      initialBodyText =
          (rawBody != null && !_isPlaceholder(rawBody)) ? rawBody : '';
    }

    final result = await Navigator.of(context).push<CustomRequestDraft>(
      MaterialPageRoute(
        builder: (context) => CustomRequestPage(
          initialMethod: record.method.toUpperCase(),
          initialBaseUrl: baseUrl + fragment,
          initialQueryText: uri?.query ?? '',
          initialHeadersText: _headersToText(record.requestHeaders),
          initialBodyText: initialBodyText,
        ),
      ),
    );

    if (result == null || !context.mounted) return;
    final unchanged = result.body == initialBodyText;
    if (unchanged &&
        initialBodyText.isEmpty &&
        record.requestSizeBytes > 0 &&
        record.requestBodyBytes == null) {
      ToastNotification.show('Original request body unavailable',
          contextHint: context);
      return;
    }
    final incomplete = record.requestTruncation.hasDataLoss ||
        (record.requestTruncation.isPreviewOnly &&
            record.requestBodyBytes == null);
    if (incomplete &&
        !await _confirmNonIdempotent(result.method, isTruncated: true)) {
      return;
    }
    if (!context.mounted) return;
    final bytes = unchanged && record.requestBodyBytes != null
        ? record.requestBodyBytes!
        : utf8.encode(result.body);

    await _sendRequest(
      method: result.method,
      url: result.url,
      headers: result.headers,
      body: result.body,
      bodyBytes: bytes,
      truncation: incomplete
          ? record.requestTruncation
          : BodyTruncation.complete(bytes.length),
      allowTruncatedReplay: incomplete,
    );
  }

  Future<void> _sendRequest({
    required String method,
    required String url,
    required Map<String, String> headers,
    required String? body,
    Uint8List? bodyBytes,
    required BodyTruncation truncation,
    bool allowTruncatedReplay = false,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null) {
      ToastNotification.show('Invalid URL', contextHint: context);
      return;
    }

    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      ToastNotification.show(
        'Replay blocked: scheme "$scheme" is not allowed',
        contextHint: context,
      );
      return;
    }

    final blocked = await isBlockedHostAsync(uri.host);
    if (!context.mounted) return;
    if (blocked) {
      ToastNotification.show(
        'Replay blocked: unsafe target address (${uri.host})',
        contextHint: context,
      );
      return;
    }

    if (truncation.hasDataLoss && !allowTruncatedReplay) {
      ToastNotification.show(
        'Replay blocked: body was truncated during capture. '
        'Pass allowTruncatedReplay to override.',
        contextHint: context,
      );
      return;
    }

    if (_isUnsupportedMethod(method)) {
      ToastNotification.show(
        'Unsupported method: $method',
        contextHint: context,
      );
      return;
    }

    final cleanedHeaders = _sanitizeReplayHeaders(headers);
    final isPlaceholder = _isPlaceholder(body);

    if (truncation.hasDataLoss && allowTruncatedReplay) {
      ToastNotification.show(
        'Warning: Request body was truncated during capture and may be incomplete.',
        contextHint: context,
      );
    }

    if (bodyBytes == null &&
        truncation.isPreviewOnly &&
        body != null &&
        body.isNotEmpty &&
        !isPlaceholder) {
      ToastNotification.show(
        'Replaying the preview only — the stored body is complete but too '
        'large to send here.',
        contextHint: context,
      );
    }

    final upperMethod = method.toUpperCase();
    final allowBody =
        upperMethod != 'GET' && upperMethod != 'HEAD' && upperMethod != 'TRACE';

    Uint8List? bodyBytesToSend;
    if (allowBody) {
      if (bodyBytes != null && bodyBytes.isNotEmpty) {
        bodyBytesToSend = bodyBytes;
      } else if (body != null && body.isNotEmpty && !isPlaceholder) {
        bodyBytesToSend = Uint8List.fromList(utf8.encode(body));
      }
    }

    final headersToSend = Map<String, String>.from(cleanedHeaders);
    if (allowBody && bodyBytesToSend != null && bodyBytesToSend.isNotEmpty) {
      headersToSend.putIfAbsent(
        'content-type',
        () => 'application/json; charset=utf-8',
      );
    }

    final client = clientFactory?.call() ?? HttpClient();
    try {
      client.connectionTimeout = const Duration(seconds: 15);
    } catch (_) {}

    final stopwatch = Stopwatch()..start();
    final start = DateTime.now();
    var forceClose = false;

    try {
      ToastNotification.show('Sending request...', contextHint: context);
      final request = await client.openUrl(upperMethod, uri);
      request.followRedirects = false;
      headersToSend.forEach((key, value) {
        request.headers.set(key, value);
      });
      if (allowBody && bodyBytesToSend != null && bodyBytesToSend.isNotEmpty) {
        request.add(bodyBytesToSend);
      }

      final response = await request.close();
      final builder = CappedBytesBuilder(10 * 1024 * 1024);
      try {
        await for (final chunk
            in response.timeout(const Duration(seconds: 15))) {
          builder.add(chunk);
        }
      } catch (_) {
        forceClose = true;
        rethrow;
      }
      stopwatch.stop();

      final responseHeaders = <String, String>{};
      response.headers.forEach((name, values) {
        responseHeaders[name] = values.join(', ');
      });

      final accumulatedBytes = builder.toBytesOrNull() ?? Uint8List(0);

      engine.record(
        RawCapture(
          id: 'r_replay_${DateTime.now().microsecondsSinceEpoch}',
          method: upperMethod,
          url: url,
          requestHeaders: headersToSend,
          responseHeaders: responseHeaders,
          statusCode: response.statusCode,
          durationMs: stopwatch.elapsedMilliseconds,
          timestamp: start,
          requestBodyBytes: bodyBytesToSend != null
              ? RawCapture.wrapBytes(bodyBytesToSend)
              : null,
          responseBodyBytes: RawCapture.wrapBytes(accumulatedBytes),
          responseSizeBytes: builder.totalBytes,
          responseTruncatedAtStorage: builder.isTruncated,
          responseContentType: response.headers.contentType?.mimeType,
        ),
      );

      if (!context.mounted) return;
      ToastNotification.show(
        'Replay sent (${response.statusCode})',
        contextHint: context,
      );
    } catch (e) {
      forceClose = true;
      if (!context.mounted) return;
      ToastNotification.show('Replay failed: $e', contextHint: context);
    } finally {
      client.close(force: forceClose);
    }
  }

  bool _isUnsupportedMethod(String method) {
    final m = method.toUpperCase();
    return m == 'WS';
  }

  Future<bool> _confirmNonIdempotent(String method,
      {bool isTruncated = false}) async {
    if (confirmDialog != null) {
      return confirmDialog!(context, method);
    }
    final message = isTruncated
        ? 'The captured body was truncated and may be incomplete. Replaying a $method request may modify server state with partial data. Proceed anyway?'
        : 'Replaying a $method request may modify server state or perform non-idempotent actions. Proceed?';
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title:
            Text(isTruncated ? 'Confirm Truncated Replay' : 'Confirm Replay'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Replay'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  static bool isBlockedHost(String host) {
    var clean =
        host.toLowerCase().trim().replaceAll('[', '').replaceAll(']', '');
    while (clean.endsWith('.')) {
      clean = clean.substring(0, clean.length - 1);
    }
    if (clean.isEmpty) return true;
    if (clean == 'localhost') return true;
    if (clean == '127.0.0.1' || clean.startsWith('127.')) return true;
    if (clean == '::1' || clean == '0:0:0:0:0:0:0:1') return true;
    if (clean == '0.0.0.0') return true;
    if (clean.startsWith('169.254.')) return true;
    if (clean.startsWith('fe80:')) return true;
    if (clean.startsWith('10.') || clean == '10') return true;
    if (clean.startsWith('192.168.')) return true;
    if (_isPrivate172(clean)) return true;
    if (clean == 'internal' ||
        clean == 'local' ||
        clean.endsWith('.internal') ||
        clean.endsWith('.local')) {
      return true;
    }
    return false;
  }

  static bool _isPrivate172(String host) {
    if (!host.startsWith('172.')) return false;
    final rest = host.substring(4);
    final dot = rest.indexOf('.');
    if (dot <= 0) return false;
    final second = int.tryParse(rest.substring(0, dot));
    if (second == null) return false;
    return second >= 16 && second <= 31;
  }

  /// Async host guard combining the literal denylist with DNS resolution.
  ///
  /// The literal check runs first as a fast path. When the host is not
  /// literally blocked, IP literals are directly checked; otherwise DNS is
  /// consulted and every resolved address is screened for loopback, link-local,
  /// ULA, or private ranges.
  static Future<bool> isBlockedHostAsync(String host) async {
    final clean =
        host.toLowerCase().trim().replaceAll('[', '').replaceAll(']', '');
    if (isBlockedHost(clean)) return true;
    final literal = InternetAddress.tryParse(clean);
    if (literal != null) {
      return _isBlockedAddress(literal);
    }
    try {
      final addresses = await InternetAddress.lookup(clean);
      for (final addr in addresses) {
        if (_isBlockedAddress(addr)) return true;
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  /// Reports whether a resolved [addr] falls in a non-routable range.
  static bool _isBlockedAddress(InternetAddress addr) {
    if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) return true;
    final raw = addr.rawAddress;
    if (raw.length == 4) {
      return isBlockedHost(addr.address);
    }
    if (raw.length == 16) {
      // IPv4-mapped IPv6 address (::ffff:w.x.y.z)
      var isMapped = true;
      for (var i = 0; i < 10; i++) {
        if (raw[i] != 0) {
          isMapped = false;
          break;
        }
      }
      if (isMapped && raw[10] == 0xff && raw[11] == 0xff) {
        final mapped = InternetAddress.fromRawAddress(
          raw.sublist(12),
          type: InternetAddressType.IPv4,
        );
        return isBlockedHost(mapped.address);
      }

      // Unspecified address (::).
      if (raw.every((byte) => byte == 0)) return true;

      // Loopback ::1 (15 zeroes then 1)
      var isLoopback = raw[15] == 1;
      if (isLoopback) {
        for (var i = 0; i < 15; i++) {
          if (raw[i] != 0) {
            isLoopback = false;
            break;
          }
        }
        if (isLoopback) return true;
      }

      // ULA: fc00::/7 -> (raw[0] & 0xfe) == 0xfc
      if ((raw[0] & 0xfe) == 0xfc) return true;

      // Link-Local: fe80::/10 -> raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80
      if (raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80) return true;
    }
    return false;
  }

  bool _isPlaceholder(String? body) {
    if (body == null) return false;
    return BodyDecodeService.isPlaceholder(body) ||
        body.startsWith('\x00') ||
        body.startsWith('[binary:');
  }

  Map<String, String> _sanitizeReplayHeaders(Map<String, String> headers) {
    final blocked = <String>{
      'host',
      'content-length',
      'connection',
      'accept-encoding',
      'transfer-encoding',
    };

    final result = <String, String>{};
    for (final entry in headers.entries) {
      final key = entry.key.trim();
      final value = entry.value;
      if (key.isEmpty) continue;
      if (blocked.contains(key.toLowerCase())) continue;
      result[key] = value;
    }
    return result;
  }

  String _headersToText(Map<String, String> headers) {
    return const JsonEncoder.withIndent('  ').convert(headers);
  }
}
