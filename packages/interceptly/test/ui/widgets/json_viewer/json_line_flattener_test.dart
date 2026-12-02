import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interceptly/src/ui/widgets/json_viewer/json_expansion_state.dart';
import 'package:interceptly/src/ui/widgets/json_viewer/json_line.dart';
import 'package:interceptly/src/ui/widgets/json_viewer/json_line_flattener.dart';
import 'package:interceptly/src/ui/widgets/json_viewer/json_search.dart';

void main() {
  const baseStyle = TextStyle(fontSize: 12, height: 1.5);

  group('JsonLineFlattener.countExpandedLines', () {
    test('scalars return 1', () {
      expect(JsonLineFlattener.countExpandedLines('hello'), 1);
      expect(JsonLineFlattener.countExpandedLines(123), 1);
      expect(JsonLineFlattener.countExpandedLines(true), 1);
      expect(JsonLineFlattener.countExpandedLines(null), 1);
    });

    test('empty list and map return 1', () {
      expect(JsonLineFlattener.countExpandedLines([]), 1);
      expect(JsonLineFlattener.countExpandedLines({}), 1);
    });

    test('calculates correct line count for nested structures', () {
      final data = {
        'a': [1, 2],
        'b': {'c': 3},
      };
      expect(JsonLineFlattener.countExpandedLines(data), 9);
    });
  });

  group('JsonExpansionState', () {
    test('defaults: <= 20 children expanded, > 20 children collapsed', () {
      final state = JsonExpansionState();
      expect(state.isExpanded(r'$.small', 5), isTrue);
      expect(state.isExpanded(r'$.exact', 20), isTrue);
      expect(state.isExpanded(r'$.large', 21), isFalse);
    });

    test('forceCollapse collapses everything except root', () {
      final state = JsonExpansionState()..forceCollapse = true;
      expect(state.isExpanded(r'$', 50), isTrue);
      expect(state.isExpanded(r'$.child', 5), isFalse);
    });

    test('toggle flips state and records user collapse', () {
      final state = JsonExpansionState();
      expect(state.isExpanded(r'$.node', 5), isTrue);

      state.toggle(r'$.node', 5);
      expect(state.isExpanded(r'$.node', 5), isFalse);
      expect(state.isUserCollapsed(r'$.node'), isTrue);

      state.toggle(r'$.node', 5);
      expect(state.isExpanded(r'$.node', 5), isTrue);
      expect(state.isUserCollapsed(r'$.node'), isFalse);
    });
  });

  group('JsonLineFlattener.flatten', () {
    test('advances realLine correctly when collapsing a node', () {
      final data = {
        'folded': [1, 2, 3],
        'next': 'hello',
      };
      final expansion = JsonExpansionState()..toggle(r'$.folded', 3);

      final flattener = JsonLineFlattener(
        expansion: expansion,
        activeGlobalIndex: null,
        matchCounts: null,
        lineCountMemo: null,
        baseTextStyle: baseStyle,
      );

      final lines = flattener.flatten(data);
      expect(lines.length, 4);
      expect(lines[0].realLineNumber, 1);
      expect(lines[1].realLineNumber, 2);
      expect(lines[1].collapsible?.isExpanded, isFalse);
      expect(lines[2].realLineNumber, 7);
      expect(lines[3].realLineNumber, 8);
    });

    test('auto-expands collapsed node containing active search match', () {
      final data = {
        'items': List.generate(25, (i) => 'item_$i'),
      };
      final expansion = JsonExpansionState();
      const query = 'item_10';
      final matchCounts = JsonSearch.matchCountsByPath(data, query);

      final flattener = JsonLineFlattener(
        expansion: expansion,
        activeGlobalIndex: 0,
        matchCounts: matchCounts,
        lineCountMemo: null,
        baseTextStyle: baseStyle,
      );

      final lines = flattener.flatten(data, query: query);
      expect(expansion.isExpanded(r'$.items', 25), isTrue);
      expect(expansion.explicitState[r'$.items'], isNull);

      final matchLine = lines.firstWhere((l) => l.hasActiveMatch);
      expect(matchLine.spans.any((s) => s.text?.contains('item_10') ?? false),
          isTrue);
    });

    test('does NOT auto-expand node explicitly collapsed by user', () {
      final data = {
        'items': ['val1', 'val2'],
      };
      final expansion = JsonExpansionState()..toggle(r'$.items', 2);
      expect(expansion.isUserCollapsed(r'$.items'), isTrue);

      const query = 'val1';
      final matchCounts = JsonSearch.matchCountsByPath(data, query);

      final flattener = JsonLineFlattener(
        expansion: expansion,
        activeGlobalIndex: 0,
        matchCounts: matchCounts,
        lineCountMemo: null,
        baseTextStyle: baseStyle,
      );

      final lines = flattener.flatten(data, query: query);
      expect(expansion.isExpanded(r'$.items', 2), isFalse);
      expect(lines.length, 3);
    });

    test('splits multiline string into separate JsonLines', () {
      final data = {'text': 'line1\nline2\nline3'};
      final expansion = JsonExpansionState();
      final flattener = JsonLineFlattener(
        expansion: expansion,
        activeGlobalIndex: null,
        matchCounts: null,
        lineCountMemo: null,
        baseTextStyle: baseStyle,
      );

      final lines = flattener.flatten(data);
      expect(lines.length, 5);
    });
  });

  group('JsonLineFlattener.locateNode', () {
    final data = {
      'a': {
        'list': [
          {'x': 1},
          {'y': 2},
        ],
      },
      'a.b': 'dotted',
      'last': [1],
    };

    test('returns the root for the root path', () {
      final node = JsonLineFlattener.locateNode(data, r'$');
      expect(identical(node?.value, data), isTrue);
      expect(node?.key, isNull);
      expect(node?.isLast, isTrue);
    });

    test('resolves nested map and list segments with sibling position', () {
      final first = JsonLineFlattener.locateNode(data, r'$.a.list[0]');
      expect(first?.value, {'x': 1});
      expect(first?.key, isNull);
      expect(first?.isLast, isFalse);

      final second = JsonLineFlattener.locateNode(data, r'$.a.list[1]');
      expect(second?.value, {'y': 2});
      expect(second?.isLast, isTrue);

      final last = JsonLineFlattener.locateNode(data, r'$.last');
      expect(last?.key, 'last');
      expect(last?.isLast, isTrue);
    });

    test('resolves a key that contains a dot', () {
      final node = JsonLineFlattener.locateNode(data, r'$.a.b');
      expect(node?.value, 'dotted');
      expect(node?.key, 'a.b');
    });

    test('resolves a literal key containing a zero-padded list index', () {
      final payload = {
        'items': ['first', 'second'],
        'items[01]': {'id': 1},
      };
      final node = JsonLineFlattener.locateNode(payload, r'$.items[01]');
      expect(node?.key, 'items[01]');
      expect(node?.value, same(payload['items[01]']));
    });

    test('returns null when two nodes share the same path', () {
      final ambiguous = {
        'a': {
          'b': {'inner': 1},
        },
        'a.b': {'outer': 2},
      };
      expect(JsonLineFlattener.locateNode(ambiguous, r'$.a.b'), isNull);
      expect(
        JsonLineFlattener.locateNode(ambiguous, r'$.a')?.value,
        ambiguous['a'],
      );
    });

    test('returns null for a path no node produces', () {
      expect(JsonLineFlattener.locateNode(data, r'$.missing'), isNull);
      expect(JsonLineFlattener.locateNode(data, r'$.a.list[5]'), isNull);
      expect(JsonLineFlattener.locateNode(data, r'$.last.x'), isNull);
    });
  });

  group('JsonLineFlattener.flattenNode', () {
    final data = {
      'meta': {'id': 7, 'note': 'alpha beta'},
      'items': [
        {'name': 'alpha', 'tags': List.generate(25, (i) => 'tag_$i')},
        {'name': 'beta', 'tags': <String>[]},
      ],
      'tail': 'alpha',
    };

    String render(JsonLine line) {
      final text = line.spans.map((s) => s.text ?? '').join();
      final highlights = line.spans
          .map((s) => s.style?.backgroundColor == null ? '.' : '#')
          .join();
      final fold = line.collapsible;
      return '${line.indentLevel}|${line.realLineNumber}|$text|$highlights|'
          '${line.hasActiveMatch}|${fold?.path}|${fold?.isExpanded}|'
          '${fold?.matchOffset}';
    }

    int closingIndex(List<JsonLine> lines, int headerIndex) {
      final indent = lines[headerIndex].indentLevel;
      return lines.indexWhere((l) => l.indentLevel <= indent, headerIndex + 1);
    }

    void expectReplacementMatchesFullFlatten({
      required String path,
      String? query,
      int? activeGlobalIndex,
    }) {
      final matchCounts =
          query == null ? null : JsonSearch.matchCountsByPath(data, query);
      final expansion = JsonExpansionState();
      JsonLineFlattener build() => JsonLineFlattener(
            expansion: expansion,
            activeGlobalIndex: activeGlobalIndex,
            matchCounts: matchCounts,
            lineCountMemo: null,
            baseTextStyle: baseStyle,
          );

      final lines = build().flatten(data, query: query);
      final headerIndex = lines.indexWhere((l) => l.collapsible?.path == path);
      expect(headerIndex, isNonNegative);
      final header = lines[headerIndex];
      final info = header.collapsible!;
      final lastIndex =
          info.isExpanded ? closingIndex(lines, headerIndex) : headerIndex;

      expansion.toggle(path, info.childCount);
      lines.replaceRange(
        headerIndex,
        lastIndex + 1,
        build().flattenNode(
          node: JsonLineFlattener.locateNode(data, path)!,
          path: path,
          indent: header.indentLevel,
          realLine: header.realLineNumber,
          matchOffset: info.matchOffset,
          query: query,
        ),
      );

      final expected = build().flatten(data, query: query);
      expect(lines.map(render).toList(), expected.map(render).toList());
    }

    test('collapsing an expanded node equals a full flatten', () {
      expectReplacementMatchesFullFlatten(path: r'$.items');
      expectReplacementMatchesFullFlatten(path: r'$.meta');
    });

    test('expanding a collapsed node equals a full flatten', () {
      expectReplacementMatchesFullFlatten(path: r'$.items[0].tags');
    });

    test('keeps search highlights and match offsets aligned', () {
      expectReplacementMatchesFullFlatten(
        path: r'$.items',
        query: 'alpha',
        activeGlobalIndex: 2,
      );
      expectReplacementMatchesFullFlatten(
        path: r'$.items[0]',
        query: 'alpha',
        activeGlobalIndex: 1,
      );
      expectReplacementMatchesFullFlatten(
        path: r'$.meta',
        query: 'alpha',
        activeGlobalIndex: 0,
      );
    });
  });
}
