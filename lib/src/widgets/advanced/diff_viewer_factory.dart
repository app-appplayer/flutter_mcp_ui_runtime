import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';
import 'code_editor_factory.dart' show editorPalette;
import 'code_highlighter.dart';

/// Factory for `diffViewer`.
///
/// Separate from `codeEditor` rather than a mode on it, because the input is
/// two documents: a `mode` flag on a single-value widget would leave one of
/// the two with nowhere to bind. Read-only by design — editing a diff means
/// editing one side, which is `codeEditor`'s job.
class DiffViewerFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    final oldText = context.resolve<String?>(properties['oldValue']) ?? '';
    final newText = context.resolve<String?>(properties['newValue']) ?? '';
    final split = context.resolve<bool?>(properties['splitView']) ?? true;
    final showLineNumbers =
        context.resolve<bool?>(properties['showLineNumbers']) ?? true;
    final contextLines =
        context.resolve<num?>(properties['contextLines'])?.toInt();
    final language = context.resolve<String?>(properties['language']);
    final emphasized = {
      for (final line in listOf(properties['highlightLines'], context) ??
          const [])
        if (intOf(line, context) case final int number) number,
    };

    final rows = _diff(oldText.split('\n'), newText.split('\n'));
    final visible =
        contextLines == null ? rows : _withContext(rows, contextLines);

    // The name is the host's word for `a11y.diff` (spec 12 §12.11), with the
    // language beside it; with no word the language alone names the diff,
    // and with neither there is no label.
    final name = context.word('a11y.diff');
    final label = name.isEmpty
        ? language
        : (language == null ? name : '$name ($language)');

    return Semantics(
      label: label,
      child: _Coloured(
        oldLines: _LineRuns(oldText, language),
        newLines: _LineRuns(newText, language),
        emphasized: emphasized,
        child: SingleChildScrollView(
          child: split
              ? _SplitView(rows: visible, showLineNumbers: showLineNumbers)
              : _UnifiedView(rows: visible, showLineNumbers: showLineNumbers),
        ),
      ),
    );
  }

  /// Longest-common-subsequence diff over lines.
  ///
  /// Line-level rather than character-level on purpose: a reviewer reads
  /// changed lines, and a character diff of unrelated text produces noise that
  /// reads as a rewrite.
  static List<_Row> _diff(List<String> a, List<String> b) {
    final n = a.length, m = b.length;
    // Bounded so a large pair degrades to a plain replacement rather than
    // allocating an n*m table.
    if (n * m > 4000000) {
      return [
        for (var i = 0; i < n; i++) _Row(_Kind.removed, a[i], i + 1, null),
        for (var j = 0; j < m; j++) _Row(_Kind.added, b[j], null, j + 1),
      ];
    }

    final lcs = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
    for (var i = n - 1; i >= 0; i--) {
      for (var j = m - 1; j >= 0; j--) {
        lcs[i][j] = a[i] == b[j]
            ? lcs[i + 1][j + 1] + 1
            : (lcs[i + 1][j] > lcs[i][j + 1] ? lcs[i + 1][j] : lcs[i][j + 1]);
      }
    }

    final rows = <_Row>[];
    var i = 0, j = 0;
    while (i < n && j < m) {
      if (a[i] == b[j]) {
        rows.add(_Row(_Kind.same, a[i], i + 1, j + 1));
        i++;
        j++;
      } else if (lcs[i + 1][j] >= lcs[i][j + 1]) {
        rows.add(_Row(_Kind.removed, a[i], i + 1, null));
        i++;
      } else {
        rows.add(_Row(_Kind.added, b[j], null, j + 1));
        j++;
      }
    }
    while (i < n) {
      rows.add(_Row(_Kind.removed, a[i], i + 1, null));
      i++;
    }
    while (j < m) {
      rows.add(_Row(_Kind.added, b[j], null, j + 1));
      j++;
    }
    return rows;
  }

  static List<_Row> _withContext(List<_Row> rows, int contextLines) {
    final keep = List<bool>.filled(rows.length, false);
    for (var i = 0; i < rows.length; i++) {
      if (rows[i].kind == _Kind.same) continue;
      final from = (i - contextLines).clamp(0, rows.length - 1);
      final to = (i + contextLines).clamp(0, rows.length - 1);
      for (var k = from; k <= to; k++) {
        keep[k] = true;
      }
    }
    final out = <_Row>[];
    var elided = false;
    for (var i = 0; i < rows.length; i++) {
      if (keep[i]) {
        out.add(rows[i]);
        elided = false;
      } else if (!elided) {
        out.add(const _Row(_Kind.elision, '…', null, null));
        elided = true;
      }
    }
    return out;
  }
}

/// The highlighted runs of one side, line by line. The side is scanned as one
/// text, so a comment over several lines is one on each of them.
class _LineRuns {
  _LineRuns(String text, String? language) {
    if (language == null) return;
    final runs = highlightCode(text, language);
    if (runs.isEmpty) return;
    var start = 0;
    var first = 0;
    for (final line in text.split('\n')) {
      final end = start + line.length;
      while (first < runs.length && runs[first].end <= start) {
        first++;
      }
      _lines.add([
        for (var i = first; i < runs.length && runs[i].start < end; i++)
          (
            start: math.max(0, runs[i].start - start),
            end: math.min(line.length, runs[i].end - start),
            token: runs[i].token,
          ),
      ]);
      start = end + 1;
    }
  }

  final List<List<CodeRun>> _lines = [];

  List<CodeRun> of(int line) =>
      line <= _lines.length ? _lines[line - 1] : const [];
}

/// Hands the rows the colours of their text and the lines to stand out.
class _Coloured extends InheritedWidget {
  const _Coloured({
    required this.oldLines,
    required this.newLines,
    required this.emphasized,
    required super.child,
  });

  final _LineRuns oldLines;
  final _LineRuns newLines;
  final Set<int> emphasized;

  static _Coloured of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Coloured>()!;

  bool emphasizes(_Row row) => emphasized.contains(row.newLine);

  /// The text of [row], coloured for the theme it is on.
  Widget text(BuildContext context, _Row row) {
    const style = TextStyle(fontFamily: 'monospace');
    final runs = row.newLine != null
        ? newLines.of(row.newLine!)
        : row.oldLine != null
            ? oldLines.of(row.oldLine!)
            : const <CodeRun>[];
    if (runs.isEmpty) return Text(row.text, style: style);
    final colors = editorPalette(
            Theme.of(context).brightness == Brightness.dark
                ? 'vsDark'
                : 'vsLight')!
        .tokens;
    var at = 0;
    return Text.rich(
      TextSpan(children: [
        for (final run in runs) ...[
          if (run.start > at) TextSpan(text: row.text.substring(at, run.start)),
          TextSpan(
            text: row.text.substring(run.start, at = run.end),
            style: TextStyle(color: colors[run.token]),
          ),
        ],
        if (at < row.text.length) TextSpan(text: row.text.substring(at)),
      ]),
      style: style,
    );
  }

  /// The mark of a line to stand out: a bar at its edge over a tint.
  BoxDecoration decoration(BuildContext context, _Row row, {bool shown = true}) {
    final background = shown ? _background(context, row.kind) : null;
    if (!shown || !emphasizes(row)) return BoxDecoration(color: background);
    final accent = Theme.of(context).colorScheme.primary;
    return BoxDecoration(
      color: Color.alphaBlend(accent.withValues(alpha: 0.18),
          background ?? Colors.transparent),
      border: BorderDirectional(start: BorderSide(color: accent, width: 3)),
    );
  }

  @override
  bool updateShouldNotify(_Coloured old) => true;
}

enum _Kind { same, added, removed, elision }

@immutable
class _Row {
  const _Row(this.kind, this.text, this.oldLine, this.newLine);
  final _Kind kind;
  final String text;
  final int? oldLine;
  final int? newLine;
}

Color? _background(BuildContext context, _Kind kind) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  switch (kind) {
    case _Kind.added:
      return dark ? const Color(0xFF1B3A24) : const Color(0xFFE6FFEC);
    case _Kind.removed:
      return dark ? const Color(0xFF3A1B1B) : const Color(0xFFFFEBE9);
    case _Kind.same:
    case _Kind.elision:
      return null;
  }
}

class _UnifiedView extends StatelessWidget {
  const _UnifiedView({required this.rows, required this.showLineNumbers});

  final List<_Row> rows;
  final bool showLineNumbers;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final row in rows)
          Container(
            decoration: _Coloured.of(context).decoration(context, row),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
            child: Row(
              children: [
                if (showLineNumbers)
                  SizedBox(
                    width: 64,
                    child: Text(
                      '${row.oldLine ?? ''}  ${row.newLine ?? ''}',
                      style: const TextStyle(
                          fontFamily: 'monospace', fontSize: 11),
                    ),
                  ),
                Text(
                  row.kind == _Kind.added
                      ? '+ '
                      : row.kind == _Kind.removed
                          ? '- '
                          : '  ',
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
                Expanded(
                  child: _Coloured.of(context).text(context, row),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SplitView extends StatelessWidget {
  const _SplitView({required this.rows, required this.showLineNumbers});

  final List<_Row> rows;
  final bool showLineNumbers;

  @override
  Widget build(BuildContext context) {
    Widget side(_Row row, bool left) {
      final show = row.kind == _Kind.same ||
          row.kind == _Kind.elision ||
          (left ? row.kind == _Kind.removed : row.kind == _Kind.added);
      return Container(
        decoration: _Coloured.of(context)
            .decoration(context, row, shown: show && !(left && row.newLine != null)),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
        child: Row(
          children: [
            if (showLineNumbers)
              SizedBox(
                width: 36,
                child: Text(
                  '${(left ? row.oldLine : row.newLine) ?? ''}',
                  style:
                      const TextStyle(fontFamily: 'monospace', fontSize: 11),
                ),
              ),
            Expanded(
              child: show
                  ? _Coloured.of(context).text(context, row)
                  : const Text('', style: TextStyle(fontFamily: 'monospace')),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final row in rows)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: side(row, true)),
                const VerticalDivider(width: 1),
                Expanded(child: side(row, false)),
              ],
            ),
          ),
      ],
    );
  }
}
