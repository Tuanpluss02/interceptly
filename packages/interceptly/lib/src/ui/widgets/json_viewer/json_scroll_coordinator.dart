import 'package:flutter/widgets.dart';

import 'json_line.dart';
import 'json_viewer_style.dart';

/// Coordinates scrolling for the JSON viewer.
///
/// Responsibilities:
/// 1. Synchronizing vertical scroll positions between gutter and content.
/// 2. Animating both vertically and horizontally to the active search match.
/// 3. Retrying scrolling after layout settling when mounted offstage.
/// 4. Deduplicating scroll requests for the same query/index/trigger epoch.
class JsonScrollCoordinator {
  final ScrollController gutterScrollController = ScrollController();
  final ScrollController contentScrollController = ScrollController();
  final ScrollController horizontalScrollController = ScrollController();

  bool _isSyncingScroll = false;

  int? _lastScrolledGlobalIndex;
  String? _lastScrolledQuery;
  int? _lastScrollTrigger;
  int _revision = 0;
  double? _lastCenter;
  double? _lastViewport;

  /// Measure the styled row as one paragraph so glyph shaping, text scaling
  /// and the actual highlighted fragment agree with JsonLineView.
  static ({double center, double width}) measureActive(
      BuildContext context, JsonLine line, TextStyle style) {
    final spans = line.spans;
    var start = 0;
    var end = 0;
    for (final span in spans) {
      end += span.toPlainText().length;
      if (span.style?.backgroundColor == JsonViewerColors.activeHighlight) {
        break;
      }
      start = end;
    }
    final painter = TextPainter(
      text: TextSpan(style: style, children: spans),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    );
    try {
      painter.layout();
      final boxes = painter.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: end),
      );
      final left = JsonViewerMetrics.contentLeftPadding +
          line.indentLevel * JsonViewerMetrics.indentWidth;
      final center = boxes.isEmpty
          ? painter.getOffsetForCaret(TextPosition(offset: start), Rect.zero).dx
          : (boxes.first.left + boxes.first.right) / 2;
      return (center: left + center, width: left + painter.width);
    } finally {
      painter.dispose();
    }
  }

  /// Attaches synchronization listeners between the gutter and content controllers.
  void attach() {
    contentScrollController.addListener(_syncGutter);
    gutterScrollController.addListener(_syncContent);
  }

  /// Removes synchronization listeners and disposes all controllers.
  void dispose() {
    contentScrollController.removeListener(_syncGutter);
    gutterScrollController.removeListener(_syncContent);
    contentScrollController.dispose();
    gutterScrollController.dispose();
    horizontalScrollController.dispose();
  }

  void _syncGutter() {
    if (_isSyncingScroll) return;
    if (gutterScrollController.hasClients &&
        contentScrollController.hasClients) {
      if ((gutterScrollController.offset - contentScrollController.offset)
              .abs() >
          0.01) {
        _isSyncingScroll = true;
        gutterScrollController.jumpTo(contentScrollController.offset);
        _isSyncingScroll = false;
      }
    }
  }

  void _syncContent() {
    if (_isSyncingScroll) return;
    if (gutterScrollController.hasClients &&
        contentScrollController.hasClients) {
      if ((contentScrollController.offset - gutterScrollController.offset)
              .abs() >
          0.01) {
        _isSyncingScroll = true;
        contentScrollController.jumpTo(gutterScrollController.offset);
        _isSyncingScroll = false;
      }
    }
  }

  /// Resets the last scrolled state (e.g. when search query or active match changes).
  void resetLastScrolled({String? query}) {
    _revision++;
    _lastScrolledGlobalIndex = null;
    _lastScrolledQuery = query;
  }

  /// Scrolls both vertically and horizontally to bring the active match at [matchCenter] into view.
  void scrollToActive({
    required int activeLineIndex,
    required double matchCenter,
    required double viewportHeight,
    required double viewportWidth,
    required double lineHeight,
    required int totalLineCount,
    required int? activeGlobalIndex,
    required String? searchQuery,
    required int? scrollTrigger,
    required bool Function() isMounted,
  }) {
    if (_lastScrolledGlobalIndex == activeGlobalIndex &&
        _lastScrolledQuery == searchQuery &&
        _lastScrollTrigger == scrollTrigger &&
        _lastCenter == matchCenter &&
        _lastViewport == viewportWidth) {
      return;
    }

    final revision = ++_revision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isMounted() || revision != _revision) return;
      if (contentScrollController.hasClients) {
        final maxScroll = contentScrollController.position.maxScrollExtent;
        final totalContentHeight = totalLineCount * lineHeight;
        final needsScroll = totalContentHeight > viewportHeight;
        if (needsScroll && maxScroll <= 0) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (isMounted() && revision == _revision) {
              scrollToActive(
                activeLineIndex: activeLineIndex,
                matchCenter: matchCenter,
                viewportHeight: viewportHeight,
                viewportWidth: viewportWidth,
                lineHeight: lineHeight,
                totalLineCount: totalLineCount,
                activeGlobalIndex: activeGlobalIndex,
                searchQuery: searchQuery,
                scrollTrigger: scrollTrigger,
                isMounted: isMounted,
              );
            }
          });
          return;
        }

        _lastScrolledGlobalIndex = activeGlobalIndex;
        _lastScrolledQuery = searchQuery;
        _lastScrollTrigger = scrollTrigger;
        _lastCenter = matchCenter;
        _lastViewport = viewportWidth;

        if (maxScroll > 0) {
          final targetOffset =
              (activeLineIndex * lineHeight - (viewportHeight - lineHeight) / 2)
                  .clamp(0.0, maxScroll);
          if ((contentScrollController.offset - targetOffset).abs() > 1.0) {
            contentScrollController.animateTo(
              targetOffset,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeInOut,
            );
          }
        }

        if (horizontalScrollController.hasClients) {
          final maxHorizontal =
              horizontalScrollController.position.maxScrollExtent;
          if (maxHorizontal > 0) {
            final position = horizontalScrollController.position;
            final targetHorizontal =
                (matchCenter - position.viewportDimension / 2)
                    .clamp(0.0, maxHorizontal);
            if ((position.pixels - targetHorizontal).abs() > 1.0) {
              horizontalScrollController.animateTo(
                targetHorizontal,
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
              );
            } else if (position.isScrollingNotifier.value) {
              horizontalScrollController.jumpTo(targetHorizontal);
            }
          }
        }
      }
    });
  }
}
