import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:interceptly/src/ui/interceptly_theme.dart';

import 'json_expansion_state.dart';
import 'json_line.dart';
import 'json_search.dart';
import 'json_viewer_style.dart';

/// A node located inside JSON-like data together with the context needed to
/// flatten it on its own: its [key] in the parent map and whether it [isLast]
/// among its siblings.
typedef JsonNodeLocation = ({dynamic value, String? key, bool isLast});

/// Flattens hierarchical JSON-like data into a sequential list of [JsonLine]s.
///
/// Handles indentation, line numbering in the fully-expanded document,
/// search term highlighting, collapsible region detection and auto-expansion.
class JsonLineFlattener {
  final JsonExpansionState expansion;
  final int? activeGlobalIndex;
  final Map<String, int>? matchCounts;
  final Expando<int>? lineCountMemo;
  final TextStyle baseTextStyle;

  const JsonLineFlattener({
    required this.expansion,
    required this.activeGlobalIndex,
    required this.matchCounts,
    required this.lineCountMemo,
    required this.baseTextStyle,
  });

  /// A move between two complete hits on one row cannot change expansion
  /// or scroll geometry. Boundary-spanning hits still need both rows updated.
  static bool moveWithinRow(List<JsonLine> lines, int row, int next) {
    final line = lines[row];
    if (line is! _SearchLine || !line.hasActiveMatch) return false;
    final old = line.active;
    final firstComplete = line.initial + (line.first < line.start ? 1 : 0);
    if (old == null ||
        old < firstComplete ||
        old >= line.completeEnd ||
        next < firstComplete ||
        next >= line.completeEnd) {
      return false;
    }
    lines[row] = _SearchLine(
      indentLevel: line.indentLevel,
      realLineNumber: line.realLineNumber,
      hasActiveMatch: true,
      keys: line.keys,
      comma: line.comma,
      text: line.text,
      lower: line.lower,
      query: line.query,
      color: line.color,
      start: line.start,
      end: line.end,
      first: line.first,
      initial: line.initial,
      active: next,
      completeEnd: line.completeEnd,
    );
    return true;
  }

  /// Flattens [data] into visual [JsonLine]s.
  List<JsonLine> flatten(
    dynamic data, {
    String? query,
    int matchOffset = 0,
  }) {
    final lines = <JsonLine>[];
    _flatten(
      value: data,
      key: null,
      isLast: true,
      indent: 0,
      path: r'$',
      query: query,
      matchOffset: matchOffset,
      realLine: 1,
      output: lines,
    );
    return lines;
  }

  /// Flattens only the node at [path] into visual [JsonLine]s.
  ///
  /// Produces exactly the lines [flatten] would emit for that node, so a
  /// toggled node can be replaced in place without walking the rest of the
  /// document. [matchOffset] and [realLine] must be the values the node had in
  /// the full flatten ([JsonCollapsibleInfo.matchOffset] and
  /// [JsonLine.realLineNumber] of its header line).
  List<JsonLine> flattenNode({
    required JsonNodeLocation node,
    required String path,
    required int indent,
    required int realLine,
    required int matchOffset,
    String? query,
  }) {
    final lines = <JsonLine>[];
    _flatten(
      value: node.value,
      key: node.key,
      isLast: node.isLast,
      indent: indent,
      path: path,
      query: query,
      matchOffset: matchOffset,
      realLine: realLine,
      output: lines,
    );
    return lines;
  }

  /// Finds the single node whose generated path equals [path] inside [data].
  ///
  /// Viewer-generated paths escape keys. Legacy callers may still supply raw paths.
  static JsonNodeLocation? locateNode(dynamic data, String path,
      {bool escaped = false}) {
    if (!path.startsWith(r'$')) return null;
    final matches = <JsonNodeLocation>[];
    _collectMatches(
      node: data,
      nodePath: r'$',
      key: null,
      isLast: true,
      target: path,
      matches: matches,
      escaped: escaped,
    );
    return matches.length == 1 ? matches.single : null;
  }

  /// Adds every node generating [target] to [matches], stopping once a second
  /// one proves the path ambiguous.
  static void _collectMatches({
    required dynamic node,
    required String nodePath,
    required String? key,
    required bool isLast,
    required String target,
    required List<JsonNodeLocation> matches,
    required bool escaped,
  }) {
    if (matches.length > 1) return;
    if (nodePath.length == target.length) {
      matches.add((value: node, key: key, isLast: isLast));
      return;
    }
    final start = nodePath.length;
    if (node is List) {
      if (!target.startsWith('[', start)) return;
      final end = target.indexOf(']', start);
      if (end < 0) return;
      final indexText = target.substring(start + 1, end);
      final index = int.tryParse(indexText);
      if (index == null || index < 0 || index >= node.length) return;
      if (index.toString() != indexText) return;
      _collectMatches(
        node: node[index],
        nodePath: target.substring(0, end + 1),
        key: null,
        isLast: index == node.length - 1,
        target: target,
        matches: matches,
        escaped: escaped,
      );
      return;
    }
    if (node is Map) {
      if (!target.startsWith('.', start)) return;
      final lastIndex = node.length - 1;
      var index = 0;
      for (final entry in node.entries) {
        final childKey = entry.key.toString();
        final segment = escaped ? JsonSearch.pathKey(childKey) : childKey;
        if (target.startsWith(segment, start + 1)) {
          _collectMatches(
            node: entry.value,
            nodePath: target.substring(0, start + 1 + segment.length),
            key: childKey,
            isLast: index == lastIndex,
            target: target,
            matches: matches,
            escaped: escaped,
          );
        }
        index++;
      }
    }
  }

  /// Computes both fully-expanded line count and search match counts per path
  /// in a single unified traversal over [value].
  static ({int lineCount, Map<String, int> matchCounts}) countLinesAndMatches(
    dynamic value,
    String? lowerQuery, [
    Expando<int>? lineMemo,
  ]) {
    if (lowerQuery == null || lowerQuery.isEmpty) {
      return (
        lineCount: countExpandedLines(value, lineMemo),
        matchCounts: <String, int>{}
      );
    }
    final matchCounts = <String, int>{};

    int walk(dynamic val, String path) {
      int lines = 1;
      int matches = 0;
      if (val is List || val is Map) {
        if (val is List && val.isNotEmpty) {
          lines = 2;
          for (var i = 0; i < val.length; i++) {
            final childPath = '$path[$i]';
            lines += walk(val[i], childPath);
            matches += matchCounts[childPath] ?? 0;
          }
        } else if (val is Map && val.isNotEmpty) {
          lines = 2;
          for (final entry in val.entries) {
            matches += JsonSearch.countIn('"${entry.key}"', lowerQuery);
            final childPath =
                '$path.${JsonSearch.pathKey(entry.key.toString())}';
            lines += walk(entry.value, childPath);
            matches += matchCounts[childPath] ?? 0;
          }
        }
        if (lineMemo != null) lineMemo[val] = lines;
      } else {
        if (val is String) lines = _stringLines(val);
        matches = JsonSearch.countIn(
            val is String ? '"$val"' : val.toString(), lowerQuery);
      }
      if (matches != 0) matchCounts[path] = matches;
      return lines;
    }

    final totalLines = walk(value, r'$');
    return (lineCount: totalLines, matchCounts: matchCounts);
  }

  static const isolateThreshold = 5000;

  /// Stop as soon as the isolate threshold is exceeded. Never cache partial
  /// subtree sizes as real line numbers.
  static int estimateLines(Object? data) {
    var remainingChars = 256 * 1024;
    int visit(Object? node, int budget) {
      if (node is String) {
        remainingChars -= node.length;
        if (remainingChars < 0) return budget + 1;
      }
      if (node is! List && node is! Map) return 1;
      final Iterable<Object?> children =
          node is Map ? node.values : node as List;
      if (node is Map && node.length <= budget) {
        for (final key in node.keys) {
          if (key is String) remainingChars -= key.length;
          if (remainingChars < 0) return budget + 1;
        }
      }
      if (children.isEmpty) return 1;
      if (children.length + 2 > budget) return budget + 1;
      var total = 2;
      for (final child in children) {
        total += visit(child, budget - total);
        if (total > budget) break;
      }
      return total;
    }

    return visit(data, isolateThreshold);
  }

  /// Asynchronously flattens large JSON data (>5000 lines) using an isolate.
  static Future<List<JsonLine>> flattenAsync({
    required dynamic data,
    required JsonExpansionState expansion,
    required TextStyle baseTextStyle,
    String? query,
    int matchOffset = 0,
    int? activeGlobalIndex,
    int? knownLineCount,
    Map<String, int>? matchCounts,
  }) async =>
      (await layoutAsync(
              data: data,
              expansion: expansion,
              baseTextStyle: baseTextStyle,
              query: query,
              matchOffset: matchOffset,
              activeGlobalIndex: activeGlobalIndex,
              knownLineCount: knownLineCount,
              matchCounts: matchCounts))
          .lines;

  static Future<JsonLayout> layoutAsync({
    required Object? data,
    required JsonExpansionState expansion,
    required TextStyle baseTextStyle,
    String? query,
    int matchOffset = 0,
    int? activeGlobalIndex,
    int? knownLineCount,
    Map<String, int>? matchCounts,
  }) async {
    final lineCount = knownLineCount ?? estimateLines(data);
    final params = _FlattenWorkerParams(
      data: data,
      query: query,
      matchOffset: matchOffset,
      activeGlobalIndex: activeGlobalIndex,
      forceCollapse: expansion.forceCollapse,
      collapsedPaths: expansion.userCollapsedPaths,
      explicitState: expansion.explicitState,
      baseTextStyle: baseTextStyle,
      matchCounts: matchCounts,
    );
    return lineCount > isolateThreshold
        ? compute(_flattenWorker, params)
        : _flattenWorker(params);
  }

  /// Counts how many lines [value] would occupy when **fully expanded**.
  ///
  /// Used to assign correct real line numbers when a collapsible node
  /// is folded — the line numbers skip the hidden range, matching
  /// VSCode behavior.
  static int countExpandedLines(
    dynamic value, [
    Expando<int>? memo,
  ]) {
    if (value is String) return _stringLines(value);
    if (value == null || value is bool || value is num) {
      return 1;
    }
    if (memo != null && (value is List || value is Map)) {
      final cached = memo[value];
      if (cached != null) return cached;
    }

    int count = 1;
    if (value is List) {
      if (value.isEmpty) {
        count = 1;
      } else {
        int total = 2;
        for (final item in value) {
          total += countExpandedLines(item, memo);
        }
        count = total;
      }
    } else if (value is Map) {
      if (value.isEmpty) {
        count = 1;
      } else {
        int total = 2;
        for (final child in value.values) {
          total += countExpandedLines(child, memo);
        }
        count = total;
      }
    }

    if (memo != null && (value is List || value is Map)) {
      memo[value] = count;
    }
    return count;
  }

  TextSpan _bracketSpan(String text) => TextSpan(
        text: text,
        style: baseTextStyle.copyWith(color: JsonViewerColors.punctuation),
      );

  /// Recursively flatten [value] into sequential [JsonLine] objects.
  ({int matchOffset, int nextRealLine}) _flatten({
    required dynamic value,
    required String? key,
    required bool isLast,
    required int indent,
    required String path,
    required String? query,
    required int matchOffset,
    required int realLine,
    required List<JsonLine> output,
  }) {
    // Offscreen rows need only geometry and toggle metadata. Keep chunked
    // strings and highlighted rows on the normal multi-span path.
    if (expansion.forceCollapse &&
        (query == null ||
            (matchCounts != null &&
                matchCounts![path] == null &&
                (key == null || JsonSearch.countIn('"$key"', query) == 0))) &&
        !(value is String && (value.length > 2000 || value.contains('\n')))) {
      final size = switch (value) {
        List list => list.length,
        Map map => map.length,
        _ => 0,
      };
      if (size == 0 || !expansion.isExpanded(path, size)) {
        final folded = size > 0;
        output.add(_PlainLine(
          indentLevel: indent,
          realLineNumber: realLine,
          key: key,
          isLast: isLast,
          base: baseTextStyle,
          text: switch (value) {
            Map() => folded ? '{' : '{}',
            List() => folded ? '[' : '[]',
            String() => '"$value"',
            _ => value.toString(),
          },
          color: switch (value) {
            String() => JsonViewerColors.string,
            num() => JsonViewerColors.number,
            bool() => JsonViewerColors.boolean,
            null => JsonViewerColors.nullValue,
            _ => JsonViewerColors.punctuation,
          },
          collapsible: folded
              ? JsonCollapsibleInfo(
                  path: path,
                  childCount: size,
                  isExpanded: false,
                  matchOffset: matchOffset)
              : null,
        ));
        return (
          matchOffset: matchOffset,
          nextRealLine:
              realLine + (folded ? countExpandedLines(value, lineCountMemo) : 1)
        );
      }
    }

    int currentOffset = matchOffset;

    final keySpans = <TextSpan>[];
    if (key != null) {
      final keyText = '"$key"';
      if (query != null) {
        keySpans.addAll(
          JsonSearch.buildHighlightedSpans(
            keyText,
            query,
            currentOffset,
            activeGlobalIndex,
            JsonViewerColors.key,
          ),
        );
        currentOffset += JsonSearch.countIn(keyText, query);
      } else {
        keySpans.add(TextSpan(
          text: keyText,
          style: baseTextStyle.copyWith(color: JsonViewerColors.key),
        ));
      }
      keySpans.add(TextSpan(
        text: ': ',
        style: baseTextStyle.copyWith(color: JsonViewerColors.punctuation),
      ));
    }

    final commaSpan = isLast
        ? null
        : TextSpan(
            text: ',',
            style: baseTextStyle.copyWith(color: JsonViewerColors.punctuation),
          );

    if (value == null) {
      return _emitLeaf(
          output,
          indent,
          keySpans,
          'null',
          JsonViewerColors.nullValue,
          currentOffset,
          query,
          commaSpan,
          realLine);
    }
    if (value is bool) {
      return _emitLeaf(output, indent, keySpans, value.toString(),
          JsonViewerColors.boolean, currentOffset, query, commaSpan, realLine);
    }
    if (value is num) {
      return _emitLeaf(output, indent, keySpans, value.toString(),
          JsonViewerColors.number, currentOffset, query, commaSpan, realLine);
    }
    if (value is String) {
      if (value.contains('\n') || value.length > 2000) {
        return _emitChunkedString(
          output: output,
          indent: indent,
          keySpans: keySpans,
          value: value,
          commaSpan: commaSpan,
          currentOffset: currentOffset,
          query: query,
          realLine: realLine,
        );
      }
      return _emitLeaf(output, indent, keySpans, '"$value"',
          JsonViewerColors.string, currentOffset, query, commaSpan, realLine);
    }

    if (value is List) {
      if (value.isEmpty) {
        output.add(JsonLine(
          indentLevel: indent,
          realLineNumber: realLine,
          spans: [
            ...keySpans,
            _bracketSpan('[]'),
            if (commaSpan != null) commaSpan,
          ],
        ));
        return (matchOffset: currentOffset, nextRealLine: realLine + 1);
      }
      return _emitCollapsible(
        output: output,
        indent: indent,
        keySpans: keySpans,
        nodeMatchOffset: matchOffset,
        openBracket: '[',
        closeBracket: ']',
        commaSpan: commaSpan,
        path: path,
        childCount: value.length,
        query: query,
        matchOffset: currentOffset,
        realLine: realLine,
        rawValue: value,
        children: value.asMap().entries.map(
              (e) => _ChildEntry(
                key: null,
                value: e.value,
                isLast: e.key == value.length - 1,
                childPath: '$path[${e.key}]',
              ),
            ),
      );
    }

    if (value is Map) {
      if (value.isEmpty) {
        output.add(JsonLine(
          indentLevel: indent,
          realLineNumber: realLine,
          spans: [
            ...keySpans,
            _bracketSpan('{}'),
            if (commaSpan != null) commaSpan,
          ],
        ));
        return (matchOffset: currentOffset, nextRealLine: realLine + 1);
      }
      var index = 0;
      return _emitCollapsible(
        output: output,
        indent: indent,
        keySpans: keySpans,
        nodeMatchOffset: matchOffset,
        openBracket: '{',
        closeBracket: '}',
        commaSpan: commaSpan,
        path: path,
        childCount: value.length,
        query: query,
        matchOffset: currentOffset,
        realLine: realLine,
        rawValue: value,
        children: value.entries.map(
          (e) => _ChildEntry(
            key: e.key.toString(),
            value: e.value,
            isLast: ++index == value.length,
            childPath: '$path.${JsonSearch.pathKey(e.key.toString())}',
          ),
        ),
      );
    }

    return _emitLeaf(
        output,
        indent,
        keySpans,
        value.toString(),
        JsonViewerColors.punctuation,
        currentOffset,
        query,
        commaSpan,
        realLine);
  }

  /// Emit a single leaf line (scalar value).
  ({int matchOffset, int nextRealLine}) _emitLeaf(
    List<JsonLine> output,
    int indent,
    List<TextSpan> keySpans,
    String valueText,
    Color valueColor,
    int matchOffset,
    String? query,
    TextSpan? commaSpan,
    int realLine,
  ) {
    if (query != null && query.isNotEmpty) {
      return _searchRows(output, indent, keySpans, valueText, valueColor,
          matchOffset, query, commaSpan, realLine, [(0, valueText.length)]);
    }
    output.add(JsonLine(indentLevel: indent, realLineNumber: realLine, spans: [
      ...keySpans,
      TextSpan(
          text: valueText, style: baseTextStyle.copyWith(color: valueColor)),
      if (commaSpan != null) commaSpan,
    ]));
    return (matchOffset: matchOffset, nextRealLine: realLine + 1);
  }

  static int _stringLines(String value) =>
      value.length <= 2000 && !value.contains('\n') ? 1 : _chunks(value).length;

  /// Coordinates include the surrounding quotes. Never split a UTF-16 pair.
  static Iterable<(int, int)> _chunks(String value) sync* {
    var start = 0;
    while (true) {
      final newline = value.indexOf('\n', start);
      final end = newline < 0 ? value.length : newline;
      while (end - start > 1000) {
        var cut = start + 1000;
        if (value.codeUnitAt(cut - 1) & 0xfc00 == 0xd800) cut--;
        yield (start == 0 ? 0 : start + 1, cut + 1);
        start = cut;
      }
      yield (start == 0 ? 0 : start + 1, end + (newline < 0 ? 2 : 1));
      if (newline < 0) break;
      start = newline + 1;
    }
  }

  /// Scan the complete value once. Each row remembers where to resume
  /// highlighting, including a match that started on the preceding row.
  ({int matchOffset, int nextRealLine}) _searchRows(
    List<JsonLine> output,
    int indent,
    List<TextSpan> keys,
    String text,
    Color color,
    int offset,
    String query,
    TextSpan? comma,
    int line,
    Iterable<(int, int)> chunks,
  ) {
    final lower = text.toLowerCase();
    int next = lower.indexOf(query);
    for (final (start, end) in chunks) {
      final first = next;
      final initial = offset;
      while (next >= 0 && next + query.length <= end) {
        offset++;
        next = lower.indexOf(query, next + query.length);
      }
      final last = offset + (next >= 0 && next < end ? 1 : 0);
      final active = activeGlobalIndex;
      output.add(_SearchLine(
          indentLevel: start == 0 ? indent : indent + 1,
          realLineNumber: line++,
          keys: start == 0 ? keys : const [],
          comma: end == text.length ? comma : null,
          text: text,
          lower: lower,
          query: query,
          color: color,
          start: start,
          end: end,
          first: first,
          initial: initial,
          completeEnd: offset,
          active: active,
          hasActiveMatch:
              (start == 0 && keys.any(JsonSearch.spanHasActiveHighlight)) ||
                  (active != null && active >= initial && active < last)));
    }
    return (matchOffset: offset, nextRealLine: line);
  }

  ({int matchOffset, int nextRealLine}) _emitChunkedString({
    required List<JsonLine> output,
    required int indent,
    required List<TextSpan> keySpans,
    required String value,
    required TextSpan? commaSpan,
    required int currentOffset,
    required String? query,
    required int realLine,
  }) {
    final text = '"$value"';
    if (query != null && query.isNotEmpty) {
      return _searchRows(
          output,
          indent,
          keySpans,
          text,
          JsonViewerColors.string,
          currentOffset,
          query,
          commaSpan,
          realLine,
          _chunks(value));
    }
    for (final (start, end) in _chunks(value)) {
      final display = text.substring(start, end);
      if (start == 0 && keySpans.isNotEmpty) {
        output.add(
            JsonLine(indentLevel: indent, realLineNumber: realLine++, spans: [
          ...keySpans,
          TextSpan(
              text: display,
              style: baseTextStyle.copyWith(color: JsonViewerColors.string)),
          if (end == text.length && commaSpan != null) commaSpan,
        ]));
      } else {
        output.add(_PlainLine(
            indentLevel: start == 0 ? indent : indent + 1,
            realLineNumber: realLine++,
            key: null,
            isLast: end != text.length || commaSpan == null,
            base: baseTextStyle,
            text: display,
            color: JsonViewerColors.string,
            collapsible: null));
      }
    }
    return (matchOffset: currentOffset, nextRealLine: realLine);
  }

  /// Emit lines for a collapsible Map or List.
  ///
  /// When expanded: header + children + closing bracket.
  /// When collapsed: single line with `{ … }` / `[ … ]`.
  ///
  /// Collapsed nodes advance [realLine] by the number of lines the
  /// fully-expanded subtree would occupy so siblings get correct
  /// real line numbers.
  ///
  /// [matchOffset] is the offset after the node's key, while
  /// [nodeMatchOffset] is the offset before it, recorded on the header line.
  ({int matchOffset, int nextRealLine}) _emitCollapsible({
    required List<JsonLine> output,
    required int indent,
    required List<TextSpan> keySpans,
    required int nodeMatchOffset,
    required String openBracket,
    required String closeBracket,
    required TextSpan? commaSpan,
    required String path,
    required int childCount,
    required String? query,
    required int matchOffset,
    required int realLine,
    required dynamic rawValue,
    required Iterable<_ChildEntry> children,
  }) {
    int currentOffset = matchOffset;

    if (query != null &&
        activeGlobalIndex != null &&
        !expansion.isUserCollapsed(path)) {
      final totalValueMatches = matchCounts?[path] ?? 0;
      if (totalValueMatches > 0 &&
          activeGlobalIndex! >= currentOffset &&
          activeGlobalIndex! < currentOffset + totalValueMatches) {
        if (!expansion.isExpanded(path, childCount)) {
          expansion.markAutoExpanded(path);
        }
      }
    }

    final expanded = expansion.isExpanded(path, childCount);
    final activeInKey = keySpans.any(JsonSearch.spanHasActiveHighlight);

    if (expanded) {
      output.add(JsonLine(
        indentLevel: indent,
        realLineNumber: realLine,
        spans: [...keySpans, _bracketSpan(openBracket)],
        collapsible: JsonCollapsibleInfo(
          path: path,
          childCount: childCount,
          isExpanded: true,
          matchOffset: nodeMatchOffset,
        ),
        hasActiveMatch: activeInKey,
      ));

      int nextLine = realLine + 1;

      for (final child in children) {
        final result = _flatten(
          value: child.value,
          key: child.key,
          isLast: child.isLast,
          indent: indent + 1,
          path: child.childPath,
          query: query,
          matchOffset: currentOffset,
          realLine: nextLine,
          output: output,
        );
        currentOffset = result.matchOffset;
        nextLine = result.nextRealLine;
      }

      output.add(JsonLine(
        indentLevel: indent,
        realLineNumber: nextLine,
        spans: [
          _bracketSpan(closeBracket),
          if (commaSpan != null) commaSpan,
        ],
      ));

      return (matchOffset: currentOffset, nextRealLine: nextLine + 1);
    } else {
      final expandedLineCount = countExpandedLines(rawValue, lineCountMemo);

      output.add(JsonLine(
        indentLevel: indent,
        realLineNumber: realLine,
        spans: [
          ...keySpans,
          _bracketSpan(openBracket),
          TextSpan(
            text: ' … ',
            style: baseTextStyle.copyWith(
              color: InterceptlyTheme.textMuted,
              fontSize: 10,
            ),
          ),
          _bracketSpan(closeBracket),
          if (commaSpan != null) commaSpan,
        ],
        collapsible: JsonCollapsibleInfo(
          path: path,
          childCount: childCount,
          isExpanded: false,
          matchOffset: nodeMatchOffset,
        ),
        hasActiveMatch: activeInKey,
      ));

      if (query != null) {
        currentOffset += matchCounts?[path] ?? 0;
      }

      return (
        matchOffset: currentOffset,
        nextRealLine: realLine + expandedLineCount,
      );
    }
  }
}

/// A child entry passed to [JsonLineFlattener._emitCollapsible] for iteration.
class _ChildEntry {
  final String? key;
  final dynamic value;
  final bool isLast;

  /// Path string for this child (e.g. `$.items[0]` or `$.data.name`).
  final String childPath;

  const _ChildEntry({
    this.key,
    required this.value,
    this.isLast = false,
    required this.childPath,
  });
}

class _FlattenWorkerParams {
  final dynamic data;
  final String? query;
  final int matchOffset;
  final int? activeGlobalIndex;
  final bool forceCollapse;
  final Set<String> collapsedPaths;
  final Map<String, bool> explicitState;
  final TextStyle baseTextStyle;
  final Map<String, int>? matchCounts;

  const _FlattenWorkerParams({
    required this.data,
    required this.query,
    required this.matchOffset,
    required this.activeGlobalIndex,
    required this.forceCollapse,
    required this.collapsedPaths,
    required this.explicitState,
    required this.baseTextStyle,
    this.matchCounts,
  });
}

typedef JsonLayout = ({
  List<JsonLine> lines,
  Map<String, int>? matchCounts,
  Set<String> autoExpanded,
  int width,
  int activeRow,
});

JsonLayout _flattenWorker(_FlattenWorkerParams params) {
  final expansion = JsonExpansionState()..forceCollapse = params.forceCollapse;
  for (final path in params.collapsedPaths) {
    expansion.markUserCollapsed(path);
  }
  for (final entry in params.explicitState.entries) {
    expansion.setExplicitState(entry.key, entry.value);
  }
  final matchCounts = params.matchCounts ??
      (params.query != null && params.query!.isNotEmpty
          ? JsonLineFlattener.countLinesAndMatches(
              params.data,
              params.query,
            ).matchCounts
          : null);
  final flattener = JsonLineFlattener(
    expansion: expansion,
    activeGlobalIndex: params.activeGlobalIndex,
    matchCounts: matchCounts,
    lineCountMemo: null,
    baseTextStyle: params.baseTextStyle,
  );
  final lines = flattener.flatten(
    params.data,
    query: params.query,
    matchOffset: params.matchOffset,
  );
  var width = 0;
  var activeRow = -1;
  for (var i = 0; i < lines.length; i++) {
    width = math.max(width, lines[i].approximateLength);
    if (activeRow < 0 && lines[i].hasActiveMatch) activeRow = i;
  }
  return (
    width: width,
    activeRow: activeRow,
    lines: lines,
    matchCounts: matchCounts,
    autoExpanded: expansion.autoExpandedPaths
  );
}

/// A single unhighlighted row. Spans live only as long as the visible widget.
class _PlainLine extends JsonLine {
  final String? key;
  final bool isLast;
  final TextStyle base;
  final String text;
  final Color color;

  const _PlainLine({
    required super.indentLevel,
    required super.realLineNumber,
    required super.collapsible,
    required this.key,
    required this.isLast,
    required this.base,
    required this.text,
    required this.color,
  }) : super(spans: const []);

  @override
  int get approximateLength =>
      indentLevel * 2 +
      (key == null ? 0 : key!.length + 4) +
      text.length +
      (collapsible == null ? 0 : 4) +
      (isLast ? 0 : 1);

  @override
  List<TextSpan> get spans {
    final punctuation = base.copyWith(color: JsonViewerColors.punctuation);
    return [
      if (key != null) ...[
        TextSpan(
            text: '"$key"', style: base.copyWith(color: JsonViewerColors.key)),
        TextSpan(text: ': ', style: punctuation),
      ],
      TextSpan(text: text, style: base.copyWith(color: color)),
      if (collapsible != null) ...[
        TextSpan(
            text: ' … ',
            style:
                base.copyWith(color: InterceptlyTheme.textMuted, fontSize: 10)),
        TextSpan(text: text == '{' ? '}' : ']', style: punctuation),
      ],
      if (!isLast) TextSpan(text: ',', style: punctuation),
    ];
  }
}

class _SearchLine extends JsonLine {
  final String text, lower, query;
  final int start, end, first, initial, completeEnd;
  final int? active;
  final Color color;
  final List<TextSpan> keys;
  final TextSpan? comma;
  const _SearchLine(
      {required super.indentLevel,
      required super.realLineNumber,
      required super.hasActiveMatch,
      required this.text,
      required this.lower,
      required this.query,
      required this.color,
      required this.start,
      required this.end,
      required this.first,
      required this.initial,
      required this.completeEnd,
      required this.active,
      required this.keys,
      required this.comma})
      : super(spans: const []);

  @override
  int get approximateLength =>
      indentLevel * 2 +
      end -
      start +
      (comma == null ? 0 : 1) +
      keys.fold<int>(0, (n, k) => n + (k.text?.length ?? 0));

  @override
  List<TextSpan> get spans {
    final result = <TextSpan>[...keys];
    var cursor = start;
    var index = initial;
    var pos = first;
    void emit(int until, [Color? background]) {
      if (until <= cursor) return;
      result.add(TextSpan(
          text: text.substring(cursor, until),
          style: TextStyle(color: color, backgroundColor: background)));
      cursor = until;
    }

    while (pos >= 0 && pos < end) {
      emit(pos);
      final selected = index == active;
      var until = pos + query.length;
      index++;
      // Adjacent hits with identical paint can share one span.
      while (!selected &&
          index != active &&
          until < end &&
          lower.startsWith(query, until)) {
        until += query.length;
        index++;
      }
      emit(
          math.min(end, until),
          selected
              ? JsonViewerColors.activeHighlight
              : JsonViewerColors.highlight);
      if (cursor >= end) break;
      pos = lower.indexOf(query, until);
    }
    emit(end);
    if (comma != null) result.add(comma!);
    return result;
  }
}
