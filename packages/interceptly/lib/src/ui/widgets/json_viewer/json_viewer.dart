import 'dart:math' as math;

import 'package:interceptly/src/ui/material_compat.dart';
import 'package:flutter/services.dart';
import 'package:interceptly/src/ui/interceptly_theme.dart';

import '../toast_notification.dart';
import 'json_expansion_state.dart';
import 'json_gutter.dart';
import 'json_line.dart';
import 'json_line_flattener.dart';
import 'json_line_view.dart';
import 'json_scroll_coordinator.dart';
import 'json_search.dart';
import 'json_selection_delegate.dart';
import 'json_viewer_style.dart';

export 'json_expansion_state.dart';
export 'json_gutter.dart';
export 'json_line.dart';
export 'json_line_flattener.dart';
export 'json_line_view.dart';
export 'json_scroll_coordinator.dart';
export 'json_search.dart';
export 'json_selection_delegate.dart';
export 'json_viewer_style.dart';

/// Collapsible JSON renderer with VSCode-style line numbers, gutter
/// expand/collapse, search highlighting, and copy support.
///
/// Line numbers reflect the position in the **fully-expanded** document.
/// Collapsed regions cause line numbers to skip, matching VSCode behavior.
class JsonViewer extends StatefulWidget {
  /// JSON-like data (Map/List/scalars/String) to render.
  final dynamic data;

  /// Optional search term to highlight in rendered nodes.
  final String? searchQuery;

  /// Reads the original body when only a preview is rendered.
  final Future<String?> Function()? copySource;

  /// Global match index offset for coordinated tab search navigation.
  final int matchOffset;

  /// Active global match index currently selected by parent UI.
  final int? activeGlobalIndex;

  /// Epoch/generation counter to explicitly re-trigger scrolling to the active match
  /// (e.g. when pressing goto / Next / Prev match or switching back across tabs).
  final int? scrollTrigger;

  /// Optional flag to control scrollbar thumb visibility.
  /// If null, follows standard platform behavior (shows while scrolling or hovering).
  final bool? thumbVisibility;

  /// Creates a JSON viewer for [data] with optional search metadata.
  const JsonViewer({
    super.key,
    required this.data,
    this.searchQuery,
    this.copySource,
    this.matchOffset = 0,
    this.activeGlobalIndex,
    this.scrollTrigger,
    this.thumbVisibility,
  });

  /// Format any data into a pretty-printed JSON string.
  ///
  /// Delegates to [JsonSearch.formatData].
  static String formatData(dynamic data) => JsonSearch.formatData(data);

  /// Asynchronously format any data into a pretty-printed JSON string.
  ///
  /// Delegates to [JsonSearch.formatDataAsync].
  static Future<String> formatDataAsync(dynamic data) =>
      JsonSearch.formatDataAsync(data);

  /// Counts case-insensitive query matches within structured JSON data.
  ///
  /// Delegates to [JsonSearch.countMatches].
  static int countMatches(dynamic data, String query) =>
      JsonSearch.countMatches(data, query);

  /// Build highlighted [TextSpan] list for [text], marking query matches.
  ///
  /// Delegates to [JsonSearch.buildHighlightedSpans].
  static List<TextSpan> buildHighlightedSpans(
    String text,
    String lowerQuery,
    int matchOffset,
    int? activeGlobalIndex,
    Color baseColor,
  ) =>
      JsonSearch.buildHighlightedSpans(
        text,
        lowerQuery,
        matchOffset,
        activeGlobalIndex,
        baseColor,
      );

  @override
  State<JsonViewer> createState() => _JsonViewerState();
}

class _JsonViewerState extends State<JsonViewer> {
  final JsonExpansionState _expansion = JsonExpansionState();
  late final JsonScrollCoordinator _scroll = JsonScrollCoordinator();

  List<JsonLine>? _memoLines;

  double _memoLineNumberWidth = 0;

  int _memoMaxChars = 0;
  int? _estimatedLines;
  int? _activeLine;

  Map<String, int>? _memoMatchCounts;

  Object? _memoData;

  String? _memoQuery;

  int _memoMatchOffset = 0;

  int? _memoActiveGlobalIndex;

  Brightness? _memoBrightness;

  Expando<int>? _lineCountMemo;

  bool _layoutFailed = false;
  bool _isComputingLarge = false;
  Object? _inFlightData;
  String? _inFlightQuery;

  int _computeGeneration = 0;

  final FocusNode _selectableFocusNode = FocusNode();

  final GlobalKey _contentViewportKey = GlobalKey();

  late final JsonViewerSelectionDelegate _selectionContainerDelegate =
      JsonViewerSelectionDelegate(
    horizontalController: _scroll.horizontalScrollController,
    viewportKey: _contentViewportKey,
  );

  @override
  void initState() {
    super.initState();
    _scroll.attach();
  }

  @override
  void didUpdateWidget(covariant JsonViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.searchQuery != oldWidget.searchQuery) {
      _expansion.resetSearch();
      _scroll.resetLastScrolled(query: widget.searchQuery);
    } else if (widget.activeGlobalIndex != oldWidget.activeGlobalIndex) {
      _scroll.resetLastScrolled(query: widget.searchQuery);
      final lines = _memoLines;
      final row = _activeLine;
      final next = widget.activeGlobalIndex;
      if (!_layoutFailed &&
          !_isComputingLarge &&
          lines != null &&
          row != null &&
          next != null &&
          identical(widget.data, oldWidget.data) &&
          widget.matchOffset == oldWidget.matchOffset &&
          JsonLineFlattener.moveWithinRow(lines, row, next)) {
        _memoActiveGlobalIndex = next;
        return;
      }
      _expansion.clearSearchAutoExpanded();
    }
    if (!identical(widget.data, oldWidget.data)) {
      _lineCountMemo = null;
      _estimatedLines = null;
      _expansion.clear();
    }
    if (!identical(widget.data, oldWidget.data) ||
        widget.searchQuery != oldWidget.searchQuery ||
        widget.matchOffset != oldWidget.matchOffset ||
        widget.activeGlobalIndex != oldWidget.activeGlobalIndex) {
      _layoutFailed = false;
      if (!identical(widget.data, oldWidget.data)) _memoLines = null;
      _activeLine = null;
      _isComputingLarge = false;
      _inFlightData = null;
      _inFlightQuery = null;
      _computeGeneration++;
    }
  }

  @override
  void dispose() {
    _computeGeneration++;
    _isComputingLarge = false;
    _inFlightData = null;
    _inFlightQuery = null;
    _scroll.dispose();
    _selectableFocusNode.dispose();
    _selectionContainerDelegate.dispose();
    super.dispose();
  }

  /// Toggles the node at [path] and updates the visible lines in place.
  ///
  /// Only the toggled subtree is flattened again, so large documents stay
  /// interactive and keep their scroll position instead of dropping to a
  /// loading state while the whole document is rebuilt. Falls back to a full
  /// rebuild when the subtree cannot be replaced safely.
  void _toggleNode(String path, int childCount, int index) {
    setState(() {
      _expansion.toggle(path, childCount);
      // Keep the current viewport while a wide branch is being laid out.
      // A second tap supersedes the in-flight generation.
      if (_isComputingLarge ||
          childCount > JsonLineFlattener.isolateThreshold) {
        _startAsyncFlatten(
            effectiveQuery: _isComputingLarge ? _inFlightQuery : _memoQuery,
            brightness: InterceptlyTheme.brightness,
            analysisMatchCounts: _isComputingLarge ? null : _memoMatchCounts,
            knownLineCount: _estimatedLines!);
      } else if (!_replaceToggledNode(path, index)) {
        _memoLines = null;
      }
    });
  }

  /// Replaces the lines of the node at [path] with its freshly flattened form.
  ///
  /// Returns `false` without touching the lines when a background flatten is
  /// in flight (its result would overwrite the change), or when [path] does
  /// not address exactly one node.
  bool _replaceToggledNode(String path, int headerIndex) {
    final lines = _memoLines;
    if (lines == null || _isComputingLarge) return false;

    if (headerIndex >= lines.length ||
        lines[headerIndex].collapsible?.path != path) {
      return false;
    }
    final header = lines[headerIndex];
    final info = header.collapsible!;

    final node = JsonLineFlattener.locateNode(widget.data, path, escaped: true);
    if (node == null) return false;
    if ((_estimatedLines ?? 0) > JsonLineFlattener.isolateThreshold &&
        JsonLineFlattener.estimateLines(node.value) >
            JsonLineFlattener.isolateThreshold) {
      _startAsyncFlatten(
          effectiveQuery: _memoQuery,
          brightness: InterceptlyTheme.brightness,
          analysisMatchCounts: _memoMatchCounts,
          knownLineCount: _estimatedLines!);
      return true;
    }
    final lastIndex =
        info.isExpanded ? _closingLineIndex(lines, headerIndex) : headerIndex;
    if (lastIndex == null) return false;

    final flattener = JsonLineFlattener(
      expansion: _expansion,
      activeGlobalIndex: widget.activeGlobalIndex,
      matchCounts: _memoMatchCounts,
      lineCountMemo: _lineCountMemo,
      baseTextStyle: _baseTextStyle,
    );
    lines.replaceRange(
      headerIndex,
      lastIndex + 1,
      flattener.flattenNode(
        node: node,
        path: path,
        indent: header.indentLevel,
        realLine: header.realLineNumber,
        matchOffset: info.matchOffset,
        query: _memoQuery,
      ),
    );
    _updateLineMetrics(lines);
    return true;
  }

  /// Index of the closing bracket line of the expanded node at [headerIndex].
  ///
  /// Every line of the subtree is indented deeper than its header, so the
  /// first following line at the header's level is the closing bracket.
  int? _closingLineIndex(List<JsonLine> lines, int headerIndex) {
    final indent = lines[headerIndex].indentLevel;
    for (var i = headerIndex + 1; i < lines.length; i++) {
      if (lines[i].indentLevel <= indent) return i;
    }
    return null;
  }

  /// Recomputes gutter width and the content width for [lines].
  void _updateLineMetrics(List<JsonLine> lines, {JsonLayout? layout}) {
    final active = widget.activeGlobalIndex == null
        ? -1
        : layout?.activeRow ?? lines.indexWhere((line) => line.hasActiveMatch);
    _activeLine = active < 0 ? null : active;
    if (lines.isEmpty) {
      _memoLineNumberWidth = 0;
      _memoMaxChars = 0;
      return;
    }
    final digits = lines.last.realLineNumber.toString().length;
    _memoLineNumberWidth = digits * _lineNumberDigitWidth + _lineNumberPadding;
    if (layout != null) {
      _memoMaxChars = math.max(_minContentChars, layout.width);
      return;
    }
    var maxLen = _minContentChars;
    for (var i = 0; i < lines.length; i++) {
      final len = lines[i].approximateLength;
      if (len > maxLen) maxLen = len;
    }
    _memoMaxChars = maxLen;
  }

  static const double _lineNumberDigitWidth = 8.0;
  static const double _lineNumberPadding = 8.0;
  static const int _minContentChars = 60;

  void _ensureLines() {
    final query = widget.searchQuery?.toLowerCase().trim();
    final effectiveQuery = (query != null && query.isNotEmpty) ? query : null;
    final brightness = InterceptlyTheme.brightness;
    if (_memoLines != null &&
        identical(_memoData, widget.data) &&
        _memoQuery == effectiveQuery &&
        _memoMatchOffset == widget.matchOffset &&
        _memoActiveGlobalIndex == widget.activeGlobalIndex &&
        _memoBrightness == brightness &&
        !_isComputingLarge) {
      return;
    }
    if (_isComputingLarge &&
        identical(_inFlightData, widget.data) &&
        _inFlightQuery == effectiveQuery) {
      return;
    }
    _lineCountMemo ??= Expando<int>('json_line_counts');
    final count =
        _estimatedLines ??= JsonLineFlattener.estimateLines(widget.data);
    final cachedMatches =
        identical(_memoData, widget.data) && _memoQuery == effectiveQuery
            ? _memoMatchCounts
            : null;
    if (count > JsonViewerMetrics.largeDocLineThreshold) {
      _startAsyncFlatten(
        effectiveQuery: effectiveQuery,
        brightness: brightness,
        analysisMatchCounts: cachedMatches,
        knownLineCount: count,
      );
      return;
    }
    _expansion.forceCollapse = false;
    _memoMatchCounts = effectiveQuery == null
        ? null
        : cachedMatches ??
            JsonLineFlattener.countLinesAndMatches(
                    widget.data, effectiveQuery, _lineCountMemo)
                .matchCounts;

    final flattener = JsonLineFlattener(
      expansion: _expansion,
      activeGlobalIndex: widget.activeGlobalIndex,
      matchCounts: _memoMatchCounts,
      lineCountMemo: _lineCountMemo,
      baseTextStyle: _baseTextStyle,
    );

    final lines = flattener.flatten(
      widget.data,
      query: effectiveQuery,
      matchOffset: widget.matchOffset,
    );

    _memoLines = lines;
    _memoData = widget.data;
    _memoQuery = effectiveQuery;
    _memoMatchOffset = widget.matchOffset;
    _memoActiveGlobalIndex = widget.activeGlobalIndex;
    _memoBrightness = brightness;
    _isComputingLarge = false;
    _updateLineMetrics(lines);
  }

  /// Offloads flattening of large documents to a background isolate.
  ///
  /// Shows the previous content or a skeleton while `flattenAsync` runs,
  /// preventing multi-thousand-line payloads from janking the UI thread.
  void _startAsyncFlatten({
    required String? effectiveQuery,
    required Brightness? brightness,
    required Map<String, int>? analysisMatchCounts,
    required int knownLineCount,
  }) {
    final generation = ++_computeGeneration;
    _isComputingLarge = true;
    _expansion.forceCollapse = true;
    final data = widget.data;
    _inFlightData = data;
    _inFlightQuery = effectiveQuery;
    final matchOffset = widget.matchOffset;
    final activeIndex = widget.activeGlobalIndex;
    final style = _baseTextStyle;
    JsonLineFlattener.layoutAsync(
      data: data,
      expansion: _expansion,
      baseTextStyle: style,
      query: effectiveQuery,
      matchOffset: matchOffset,
      activeGlobalIndex: activeIndex,
      knownLineCount: knownLineCount,
      matchCounts: analysisMatchCounts,
    ).then((layout) {
      final lines = layout.lines;
      if (!mounted || generation != _computeGeneration) return;
      if (!identical(widget.data, data)) return;
      setState(() {
        _memoLines = lines;
        _memoData = data;
        _memoQuery = effectiveQuery;
        _memoMatchOffset = matchOffset;
        _memoActiveGlobalIndex = activeIndex;
        _memoBrightness = brightness;
        _memoMatchCounts = layout.matchCounts;
        for (final path in layout.autoExpanded) {
          _expansion.markAutoExpanded(path);
        }
        _isComputingLarge = false;
        _inFlightData = null;
        _inFlightQuery = null;
        _updateLineMetrics(lines, layout: layout);
      });
    }).catchError((_) {
      if (!mounted || generation != _computeGeneration) return null;
      setState(() {
        _layoutFailed = true;
        _isComputingLarge = false;
        _inFlightData = null;
        _inFlightQuery = null;
      });
      return null;
    });
  }

  void _copyToClipboard() async {
    final source = widget.copySource;
    try {
      final formatted = source == null
          ? await JsonViewer.formatDataAsync(widget.data)
          : await source();
      if (!mounted) return;
      if (formatted == null) {
        ToastNotification.show('Full payload unavailable',
            contextHint: context);
        return;
      }
      await Clipboard.setData(ClipboardData(text: formatted));
      if (mounted) {
        ToastNotification.show('Copied to clipboard', contextHint: context);
      }
    } catch (_) {
      if (mounted) {
        ToastNotification.show('Could not copy payload', contextHint: context);
      }
    }
  }

  TextStyle get _baseTextStyle => InterceptlyTheme.typography.bodyMediumRegular;

  @override
  Widget build(BuildContext context) {
    if (widget.data == null) {
      return Padding(
        padding: const EdgeInsets.all(8.0),
        child: Text(
          'No Data',
          style: _baseTextStyle.copyWith(
            fontStyle: FontStyle.italic,
            color: InterceptlyTheme.textMuted,
          ),
        ),
      );
    }

    if (_layoutFailed) {
      return Center(
          child: TextButton(
              onPressed: () => setState(() {
                    _layoutFailed = false;
                    _memoLines = null;
                  }),
              child: const Text('Could not display JSON. Retry')));
    }
    _ensureLines();
    final lines = _memoLines;
    if (lines == null) {
      return const Padding(
        padding: EdgeInsets.all(16.0),
        child: Center(
          child: CircularProgressIndicator(
            color: InterceptlyTheme.indigo500,
          ),
        ),
      );
    }
    if (lines.isEmpty) return const SizedBox.shrink();

    final lineNumberWidth = _memoLineNumberWidth;

    final contentStyle = _baseTextStyle.copyWith(
      fontFamilyFallback: const ['monospace'],
      fontSize: 12,
      height: 1.5,
    );
    final lineHeight = JsonViewerMetrics.lineHeightOf(context);

    final maxChars = _memoMaxChars;
    final activeLineIndex = _activeLine;

    return MediaQuery.removePadding(
      context: context,
      removeTop: true,
      removeBottom: true,
      removeLeft: true,
      removeRight: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewportHeight = constraints.hasBoundedHeight
              ? constraints.maxHeight
              : (lines.length * lineHeight).clamp(24.0, 500.0);

          final gutterTotalWidth =
              lineNumberWidth + JsonViewerMetrics.foldIconWidth + 8.0;
          final minContentWidth = constraints.hasBoundedWidth
              ? math.max(0.0, constraints.maxWidth - gutterTotalWidth)
              : 0.0;
          var contentWidth = math.max(minContentWidth, maxChars * 8.5 + 60.0);

          if (activeLineIndex != null) {
            final match = JsonScrollCoordinator.measureActive(
                context, lines[activeLineIndex], contentStyle);
            contentWidth = math.max(contentWidth, match.width + 8);
            _scroll.scrollToActive(
              activeLineIndex: activeLineIndex,
              matchCenter: match.center,
              viewportHeight: viewportHeight,
              viewportWidth: minContentWidth,
              lineHeight: lineHeight,
              totalLineCount: lines.length,
              activeGlobalIndex: widget.activeGlobalIndex,
              searchQuery: widget.searchQuery,
              scrollTrigger: widget.scrollTrigger,
              isMounted: () => mounted,
            );
          }

          return SizedBox(
            height: viewportHeight,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                DefaultTextStyle(
                  style: contentStyle,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: gutterTotalWidth,
                        height: viewportHeight,
                        child: Container(
                          padding: const EdgeInsets.only(right: 4.0),
                          decoration: BoxDecoration(
                            border: Border(
                              right: BorderSide(
                                color: InterceptlyTheme.dividerSubtle,
                                width: 1.0,
                              ),
                            ),
                          ),
                          child: ListView.builder(
                            controller: _scroll.gutterScrollController,
                            itemExtent: lineHeight,
                            itemCount: lines.length,
                            addAutomaticKeepAlives: false,
                            physics: const ClampingScrollPhysics(),
                            itemBuilder: (context, index) {
                              return JsonGutterCell(
                                line: lines[index],
                                lineNumberWidth: lineNumberWidth,
                                lineHeight: lineHeight,
                                style: contentStyle,
                                onToggle: (path, count) =>
                                    _toggleNode(path, count, index),
                              );
                            },
                          ),
                        ),
                      ),
                      _buildContent(
                        lines: lines,
                        lineHeight: lineHeight,
                        contentStyle: contentStyle,
                        contentWidth: contentWidth,
                        viewportHeight: viewportHeight,
                      ),
                    ],
                  ),
                ),
                Positioned(
                  top: -10,
                  right: -10,
                  child: Material(
                    color: InterceptlyGlobalColor.transparent,
                    child: IconButton(
                      icon: const Icon(
                        Icons.copy,
                        size: 16,
                        color: InterceptlyTheme.textMuted,
                      ),
                      tooltip: 'Copy JSON',
                      onPressed: _copyToClipboard,
                      splashRadius: 16,
                      constraints: const BoxConstraints.tightFor(
                        width: 24,
                        height: 24,
                      ),
                      padding: EdgeInsets.zero,
                      alignment: Alignment.topCenter,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildContent({
    required List<JsonLine> lines,
    required double lineHeight,
    required TextStyle contentStyle,
    required double contentWidth,
    required double viewportHeight,
  }) {
    return Expanded(
      child: ScrollbarTheme(
        data: ScrollbarThemeData(
          thumbColor: WidgetStateProperty.resolveWith((states) {
            final baseColor = InterceptlyTheme.colors.textTertiary;
            if (states.contains(WidgetState.dragged)) {
              return baseColor.withValues(alpha: 0.6);
            }
            if (states.contains(WidgetState.hovered)) {
              return baseColor.withValues(alpha: 0.5);
            }
            return baseColor.withValues(alpha: 0.35);
          }),
          radius: const Radius.circular(4.0),
          thickness: const WidgetStatePropertyAll(5.0),
          crossAxisMargin: 0.0,
          mainAxisMargin: 0.0,
          interactive: true,
        ),
        child: Scrollbar(
          controller: _scroll.contentScrollController,
          notificationPredicate: (notif) => notif.metrics.axis == Axis.vertical,
          interactive: true,
          thumbVisibility: widget.thumbVisibility,
          child: Scrollbar(
            controller: _scroll.horizontalScrollController,
            notificationPredicate: (notif) =>
                notif.metrics.axis == Axis.horizontal,
            interactive: true,
            thumbVisibility: widget.thumbVisibility,
            child: KeyedSubtree(
              key: _contentViewportKey,
              child: SelectableRegion(
                focusNode: _selectableFocusNode,
                selectionControls: materialTextSelectionControls,
                child: SelectionContainer(
                  delegate: _selectionContainerDelegate,
                  child: SelectionContainer.disabled(
                    child: SingleChildScrollView(
                      controller: _scroll.horizontalScrollController,
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: contentWidth,
                        height: viewportHeight,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 4.0),
                          child: ListView.builder(
                            controller: _scroll.contentScrollController,
                            itemExtent: lineHeight,
                            itemCount: lines.length,
                            addAutomaticKeepAlives: false,
                            physics: const ClampingScrollPhysics(),
                            itemBuilder: (context, index) {
                              final lineWidget = JsonLineView(
                                line: lines[index],
                                lineHeight: lineHeight,
                                style: contentStyle,
                              );
                              return SelectionRegistrarScope(
                                registrar: _selectionContainerDelegate,
                                child: lineWidget,
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
