import 'dart:async';
import 'dart:convert';

import 'package:interceptly/src/ui/material_compat.dart';
import 'package:flutter/services.dart';
import 'package:interceptly/src/model/body_location.dart';
import 'package:interceptly/src/model/realtime_frame.dart';
import 'package:interceptly/src/model/realtime_protocol_type.dart';
import 'package:interceptly/src/ui/interceptly_theme.dart';
import 'package:interceptly/src/ui/widgets/toast_notification.dart';

import '../../engine/realtime_store.dart' show PayloadFailure;
import '../scope/interceptly_scope.dart';
import 'realtime/bounded_lru_cache.dart';
import 'realtime/realtime_chat_bar.dart';
import 'realtime/realtime_filter_header.dart';
import 'realtime/realtime_formatters.dart';
import 'realtime/realtime_frame_card.dart';
import 'realtime/realtime_message_composer_sheet.dart';

/// Tab widget for displaying live captured WebSocket and realtime frames.
class RealtimeMessagesTab extends StatefulWidget {
  /// Unique identifier of the connection / session whose frames are displayed.
  final String sessionId;

  /// Creates a [RealtimeMessagesTab] for the specified [sessionId].
  const RealtimeMessagesTab({
    super.key,
    required this.sessionId,
  });

  @override
  State<RealtimeMessagesTab> createState() => _RealtimeMessagesTabState();
}

class _RealtimeMessagesTabState extends State<RealtimeMessagesTab> {
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _chatController = TextEditingController();
  final TextEditingController _eventController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final Set<String> _inspectedFrameIds = <String>{};
  final BoundedLruCache<String, dynamic> _parsedJsonCache =
      BoundedLruCache<String, dynamic>(capacity: 30);
  Timer? _searchDebounceTimer;

  String _searchQuery = '';
  FrameDirection? _directionFilter;
  FrameType? _typeFilter;
  bool _showJumpToTop = false;
  bool _sending = false;
  String? _anchorId;
  String? _latestId;
  bool get _canSend =>
      !_sending && _scope.canSendRealtimeMessage(widget.sessionId);
  late InterceptlyScopeController _scope;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      _scope = InterceptlyScope.read(context);
      _scope.addListener(_onScopeChanged);
      _anchorId = null;
      _latestId = _scope.getRealtimeFrames(widget.sessionId).lastOrNull?.id;
    }
  }

  @override
  void didUpdateWidget(covariant RealtimeMessagesTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sessionId != oldWidget.sessionId) {
      _searchDebounceTimer?.cancel();
      _parsedJsonCache.clear();
      _inspectedFrameIds.clear();
      _searchController.clear();
      _chatController.clear();
      _eventController.clear();
      _searchQuery = '';
      _typeFilter = null;
      _directionFilter = null;
      _showJumpToTop = false;
      _anchorId = null;
      _latestId = _scope.getRealtimeFrames(widget.sessionId).lastOrNull?.id;
    }
  }

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
    _parsedJsonCache.clear();
    if (_initialized) {
      _scope.removeListener(_onScopeChanged);
    }
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    _chatController.dispose();
    _eventController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final away = _scrollController.offset > 0;
    final show = _scrollController.offset > 120;
    if (away && _anchorId == null) _anchorId = _latestId;
    if (show != _showJumpToTop || (!away && _anchorId != null)) {
      setState(() {
        _showJumpToTop = show;
        if (!away) _anchorId = null;
      });
    }
  }

  void _scrollToTop() {
    setState(() => _anchorId = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.animateTo(0,
          duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    });
  }

  void _onScopeChanged() {
    if (!mounted) return;
    final frames = _scope.getRealtimeFrames(widget.sessionId);
    _latestId = frames.lastOrNull?.id;
    if (_inspectedFrameIds.isNotEmpty) {
      _inspectedFrameIds.retainAll(frames.map((f) => f.id));
    }
    if (_anchorId != null && !frames.any((f) => f.id == _anchorId)) {
      _anchorId = frames.lastOrNull?.id;
    }
    setState(() {});
  }

  void _toggleInspect(String frameId) {
    setState(() {
      if (_inspectedFrameIds.contains(frameId)) {
        _inspectedFrameIds.remove(frameId);
      } else {
        _inspectedFrameIds.add(frameId);
      }
    });
  }

  Future<Object?> _read(RealtimeFrame frame) async {
    try {
      final value = await _scope.loadRealtimePayload(frame);
      if (!mounted || frame.sessionId != widget.sessionId) return null;
      if (value is PayloadFailure) {
        ToastNotification.show(value.message, contextHint: context);
        return null;
      }
      final length = value is Uint8List
          ? value.length
          : value is String
              ? utf8ByteLength(value)
              : 0;
      if (length == frame.payloadSizeBytes &&
          (value is String || value is Uint8List)) {
        return value;
      }
    } catch (_) {
      if (!mounted) return null;
    }
    ToastNotification.show('Full payload unavailable', contextHint: context);
    return null;
  }

  Future<void> _copyPayload(RealtimeFrame frame) async {
    final value = await _read(frame);
    if (!mounted || value == null) return;
    final text = value is Uint8List
        ? tryDecodeBinaryToText(value) ?? base64Encode(value)
        : value as String;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ToastNotification.show('Payload copied to clipboard',
          contextHint: context);
    }
  }

  Future<void> _onEditFrame(RealtimeFrame frame) async {
    final original = _chatController.text;
    final value = await _read(frame);
    if (!mounted ||
        !_canSend ||
        value == null ||
        original != _chatController.text) {
      return;
    }
    final text =
        value is Uint8List ? tryDecodeBinaryToText(value) : value as String;
    if (text == null) {
      ToastNotification.show('Binary payload cannot be edited as text',
          contextHint: context);
      return;
    }
    _chatController.text = text;
    _eventController.text = frame.eventName ?? '';
  }

  Future<void> _send(Future<RealtimeMessageDraft?> Function() prepare,
      {bool clear = false, bool fromSheet = false}) async {
    if (!_canSend) {
      if (fromSheet) throw StateError('Connection closed');
      return;
    }
    final sessionId = widget.sessionId;
    final original = _chatController.text;
    setState(() => _sending = true);
    try {
      final draft = await prepare();
      if (!mounted || draft == null || sessionId != widget.sessionId) return;
      if (!_scope.canSendRealtimeMessage(sessionId)) {
        throw StateError('Connection closed');
      }
      await _scope.sendRealtimeMessage(sessionId, draft);
      if (!mounted || sessionId != widget.sessionId) return;
      if (clear && _chatController.text == original) _chatController.clear();
      _scrollToTop();
    } catch (_) {
      if (fromSheet) rethrow;
      if (mounted) {
        ToastNotification.show('Failed to send message', contextHint: context);
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _onResendFrame(RealtimeFrame frame) => _send(() async {
        final payload = await _read(frame);
        return payload == null
            ? null
            : RealtimeMessageDraft(event: frame.eventName, payload: payload);
      });

  Future<void> _sendMessage() async {
    final payload = _chatController.text;
    if (payload.trim().isEmpty) return;
    final event = _scope.getRealtimeProtocol(widget.sessionId) ==
            RealtimeProtocolType.socketIo
        ? _eventController.text.trim()
        : '';
    await _send(
        () async => RealtimeMessageDraft(
            event: event.isEmpty ? null : event, payload: payload),
        clear: true);
  }

  void _onExpandComposer() {
    if (!_canSend) return;
    final sessionId = widget.sessionId;
    final protocol =
        _scope.getRealtimeProtocol(sessionId) ?? RealtimeProtocolType.webSocket;
    final event = _eventController.text;
    final payload = _chatController.text;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ListenableBuilder(
          listenable: _scope,
          builder: (_, __) => RealtimeMessageComposerSheet(
                protocolType: protocol,
                connected: mounted &&
                    sessionId == widget.sessionId &&
                    _scope.canSendRealtimeMessage(sessionId),
                initialEvent: event,
                initialPayload: payload,
                onSend: (draft) {
                  if (!mounted || widget.sessionId != sessionId) {
                    throw StateError('Session changed');
                  }
                  return _send(() async => draft, clear: true, fromSheet: true);
                },
              )),
    );
  }

  @override
  Widget build(BuildContext context) {
    final allFrames = _scope.getRealtimeFrames(widget.sessionId);

    // Keep the newest visible page fixed while reading history, even when the ring wraps.
    final anchor = _anchorId == null
        ? -1
        : allFrames.lastIndexWhere((f) => f.id == _anchorId);
    final visible = anchor < 0 ? allFrames : allFrames.sublist(0, anchor + 1);
    final Widget body;

    if (allFrames.isEmpty) {
      body = Expanded(
        child: Center(
          child: Text(
            'No WebSocket messages captured.',
            style: InterceptlyTheme.typography.bodyMediumRegular.copyWith(
              color: InterceptlyTheme.textMuted,
            ),
          ),
        ),
      );
    } else {
      final query = _searchQuery.trim().toLowerCase();
      final bool hasFilter =
          _directionFilter != null || _typeFilter != null || query.isNotEmpty;
      final List<RealtimeFrame> filteredFrames = hasFilter
          ? visible.where((frame) {
              if (_directionFilter != null &&
                  frame.direction != _directionFilter) {
                return false;
              }
              if (_typeFilter != null && frame.type != _typeFilter) {
                return false;
              }
              if (query.isNotEmpty) {
                final payloadText = getFramePayloadString(frame).toLowerCase();
                final typeText = frame.type.name.toLowerCase();
                if (!payloadText.contains(query) && !typeText.contains(query)) {
                  return false;
                }
              }
              return true;
            }).toList()
          : visible;

      body = Expanded(
        child: Column(
          children: [
            RealtimeFilterHeader(
              searchController: _searchController,
              searchQuery: _searchQuery,
              directionFilter: _directionFilter,
              typeFilter: _typeFilter,
              onSearchChanged: (val) {
                _searchDebounceTimer?.cancel();
                _searchDebounceTimer =
                    Timer(const Duration(milliseconds: 180), () {
                  if (mounted) {
                    setState(() {
                      _anchorId = null;
                      _searchQuery = val;
                    });
                  }
                });
              },
              onSearchCleared: () {
                _searchDebounceTimer?.cancel();
                _searchController.clear();
                setState(() {
                  _anchorId = null;
                  _searchQuery = '';
                });
              },
              onDirectionFilterChanged: (dir) => setState(() {
                _anchorId = null;
                _directionFilter = dir;
              }),
              onTypeFilterChanged: (t) => setState(() {
                _anchorId = null;
                _typeFilter = t;
              }),
            ),
            Expanded(
              child: filteredFrames.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.search_off,
                            size: 36,
                            color: InterceptlyTheme.textMuted,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'No matching messages.',
                            style: InterceptlyTheme.typography.bodyMediumMedium
                                .copyWith(
                              color: InterceptlyTheme.textMuted,
                            ),
                          ),
                        ],
                      ),
                    )
                  : Stack(
                      children: [
                        ListView.builder(
                          controller: _scrollController,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16.0, vertical: 12.0),
                          itemCount: filteredFrames.length,
                          itemBuilder: (context, index) {
                            final frame = filteredFrames[
                                filteredFrames.length - 1 - index];
                            final isInspected =
                                _inspectedFrameIds.contains(frame.id);
                            final parsedJson = isInspected &&
                                    frame.location == BodyLocation.memory &&
                                    frame.payloadSizeBytes <= 50 * 1024
                                ? tryParseJsonPayload(frame, _parsedJsonCache)
                                : null;
                            return RealtimeFrameCard(
                              searchQuery: query,
                              key: ValueKey(frame.id),
                              frame: frame,
                              isInspected: isInspected,
                              parsedJson: parsedJson,
                              onToggleInspect: () => _toggleInspect(frame.id),
                              onCopy: () => _copyPayload(frame),
                              onEdit:
                                  _canSend ? () => _onEditFrame(frame) : null,
                              onResend:
                                  _canSend ? () => _onResendFrame(frame) : null,
                              jsonCache: _parsedJsonCache,
                            );
                          },
                        ),
                        if (_showJumpToTop)
                          Positioned(
                            right: 16,
                            bottom: 12,
                            child: Material(
                              key: const ValueKey('realtime_jump_to_top'),
                              color: InterceptlyTheme.surfaceContainer,
                              shape: const CircleBorder(),
                              elevation: 4,
                              shadowColor: Colors.black26,
                              child: InkWell(
                                customBorder: const CircleBorder(),
                                onTap: _scrollToTop,
                                child: Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: InterceptlyTheme.dividerSubtle,
                                    ),
                                  ),
                                  child: const Icon(
                                    Icons.keyboard_arrow_up_rounded,
                                    size: 22,
                                    color: InterceptlyTheme.indigo400,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      );
    }

    return Column(
      children: [
        body,
        RealtimeChatBar(
          sessionId: widget.sessionId,
          sending: _sending,
          textController: _chatController,
          eventController: _eventController,
          onSend: _sendMessage,
          onExpand: _onExpandComposer,
        ),
      ],
    );
  }
}
