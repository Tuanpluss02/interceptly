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
  /// Paths are not escaped, so a map key containing `.` or `[` can make two
  /// nodes share a path. Returns `null` when no node or more than one node
  /// produces [path], since such a node cannot be addressed on its own.
  static JsonNodeLocation? locateNode(dynamic data, String path) {
    if (!path.startsWith(r'$')) return null;
    final matches = <JsonNodeLocation>[];
    _collectMatches(
      node: data,
      nodePath: r'$',
      key: null,
      isLast: true,
      target: path,
      matches: matches,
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
      );
      return;
    }
    if (node is Map) {
      if (!target.startsWith('.', start)) return;
      final lastIndex = node.length - 1;
      var index = 0;
      for (final entry in node.entries) {
        final childKey = entry.key.toString();
        if (target.startsWith(childKey, start + 1)) {
          _collectMatches(
            node: entry.value,
            nodePath: target.substring(0, start + 1 + childKey.length),
            key: childKey,
            isLast: index == lastIndex,
            target: target,
            matches: matches,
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
    final matchCounts = <String, int>{};
    final hasQuery = lowerQuery != null && lowerQuery.isNotEmpty;

    int walk(dynamic val, String path) {
      if (val == null || val is bool || val is num || val is String) {
        if (hasQuery) {
          final str = val == null
              ? 'null'
              : val is String
                  ? '"$val"'
                  : val.toString();
          final matches = JsonSearch.countIn(str, lowerQuery);
          matchCounts[path] = matches;
        }
        return 1;
      }

      if (lineMemo != null && (val is List || val is Map)) {
        final cached = lineMemo[val];
        if (cached != null && !hasQuery) return cached;
      }

      int lines = 1;
      int subtreeMatches = 0;

      if (val is List) {
        if (val.isEmpty) {
          lines = 1;
        } else {
          int total = 2;
          for (var i = 0; i < val.length; i++) {
            final childPath = '$path[$i]';
            total += walk(val[i], childPath);
            if (hasQuery) {
              subtreeMatches += matchCounts[childPath] ?? 0;
            }
          }
          lines = total;
        }
      } else if (val is Map) {
        if (val.isEmpty) {
          lines = 1;
        } else {
          int total = 2;
          for (final entry in val.entries) {
            final keyStr = '"${entry.key}"';
            if (hasQuery) {
              subtreeMatches += JsonSearch.countIn(keyStr, lowerQuery);
            }
            final childPath = '$path.${entry.key}';
            total += walk(entry.value, childPath);
            if (hasQuery) {
              subtreeMatches += matchCounts[childPath] ?? 0;
            }
          }
          lines = total;
        }
      }

      if (hasQuery) {
        matchCounts[path] = subtreeMatches;
      }
      if (lineMemo != null && (val is List || val is Map)) {
        lineMemo[val] = lines;
      }
      return lines;
    }

    final totalLines = walk(value, r'$');
    return (lineCount: totalLines, matchCounts: matchCounts);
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
  }) async {
    final lineCount = knownLineCount ?? countExpandedLines(data);
    if (lineCount > 5000) {
      return compute(
        _flattenWorker,
        _FlattenWorkerParams(
          data: data,
          query: query,
          matchOffset: matchOffset,
          activeGlobalIndex: activeGlobalIndex,
          forceCollapse: expansion.forceCollapse,
          collapsedPaths: expansion.userCollapsedPaths,
          explicitState: expansion.explicitState,
          baseTextStyle: baseTextStyle,
          matchCounts: matchCounts,
        ),
      );
    }
    final effectiveMatchCounts = matchCounts ??
        (query != null && query.isNotEmpty
            ? countLinesAndMatches(data, query).matchCounts
            : null);
    final flattener = JsonLineFlattener(
      expansion: expansion,
      activeGlobalIndex: activeGlobalIndex,
      matchCounts: effectiveMatchCounts,
      lineCountMemo: null,
      baseTextStyle: baseTextStyle,
    );
    return flattener.flatten(data, query: query, matchOffset: matchOffset);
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
    if (value == null || value is bool || value is num || value is String) {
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
        for (final entry in value.entries) {
          total += countExpandedLines(entry.value, memo);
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
      final entries = value.entries.toList();
      return _emitCollapsible(
        output: output,
        indent: indent,
        keySpans: keySpans,
        nodeMatchOffset: matchOffset,
        openBracket: '{',
        closeBracket: '}',
        commaSpan: commaSpan,
        path: path,
        childCount: entries.length,
        query: query,
        matchOffset: currentOffset,
        realLine: realLine,
        rawValue: value,
        children: entries.asMap().entries.map(
              (e) => _ChildEntry(
                key: e.value.key.toString(),
                value: e.value.value,
                isLast: e.key == entries.length - 1,
                childPath: '$path.${e.value.key}',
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
    final spans = <TextSpan>[...keySpans];
    bool hasActiveMatch = false;

    if (query != null) {
      final valueSpans = JsonSearch.buildHighlightedSpans(
        valueText,
        query,
        matchOffset,
        activeGlobalIndex,
        valueColor,
      );
      final activeInValue = valueSpans.any(
        (s) => s.style?.backgroundColor == JsonViewerColors.activeHighlight,
      );
      final activeInKey = keySpans.any(JsonSearch.spanHasActiveHighlight);
      hasActiveMatch = activeInValue || activeInKey;
      spans.addAll(valueSpans);
      matchOffset += JsonSearch.countIn(valueText, query);
    } else {
      spans.add(TextSpan(
        text: valueText,
        style: baseTextStyle.copyWith(color: valueColor),
      ));
    }

    if (commaSpan != null) spans.add(commaSpan);

    output.add(JsonLine(
      indentLevel: indent,
      realLineNumber: realLine,
      spans: spans,
      hasActiveMatch: hasActiveMatch,
    ));

    return (matchOffset: matchOffset, nextRealLine: realLine + 1);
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
    final splitLines = value.split('\n');
    final rawLines = <String>[];
    const maxLineLen = 1000;
    for (final l in splitLines) {
      if (l.length <= maxLineLen) {
        rawLines.add(l);
      } else {
        for (int i = 0; i < l.length; i += maxLineLen) {
          rawLines.add(l.substring(i, math.min(i + maxLineLen, l.length)));
        }
      }
    }

    int lineNum = realLine;
    int offset = currentOffset;

    for (int i = 0; i < rawLines.length; i++) {
      final lineStr = rawLines[i];
      final isFirst = i == 0;
      final isLastLine = i == rawLines.length - 1;

      final chunkSpans = <TextSpan>[
        if (isFirst) ...keySpans,
      ];

      final prefix = isFirst ? '"' : '';
      final suffix = isLastLine ? '"' : '';
      final displayText = '$prefix$lineStr$suffix';

      bool hasActiveMatch = false;
      if (query != null) {
        final highlighted = JsonSearch.buildHighlightedSpans(
          displayText,
          query,
          offset,
          activeGlobalIndex,
          JsonViewerColors.string,
        );
        final activeInText = highlighted.any(
          (s) => s.style?.backgroundColor == JsonViewerColors.activeHighlight,
        );
        final activeInKey =
            isFirst && keySpans.any(JsonSearch.spanHasActiveHighlight);
        hasActiveMatch = activeInText || activeInKey;
        chunkSpans.addAll(highlighted);
        offset += JsonSearch.countIn(displayText, query);
      } else {
        chunkSpans.add(TextSpan(
          text: displayText,
          style: baseTextStyle.copyWith(color: JsonViewerColors.string),
        ));
      }

      if (isLastLine && commaSpan != null) {
        chunkSpans.add(commaSpan);
      }

      output.add(JsonLine(
        indentLevel: isFirst ? indent : indent + 1,
        realLineNumber: lineNum,
        spans: chunkSpans,
        hasActiveMatch: hasActiveMatch,
      ));

      lineNum++;
    }

    return (matchOffset: offset, nextRealLine: lineNum);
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

List<JsonLine> _flattenWorker(_FlattenWorkerParams params) {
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
  return flattener.flatten(
    params.data,
    query: params.query,
    matchOffset: params.matchOffset,
  );
}
