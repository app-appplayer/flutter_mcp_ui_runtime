import 'package:flutter/widgets.dart' show TextRange;

/// The regions of a text that can be folded (10 §10.14): a line and the lines
/// after it that are indented deeper.
class CodeFolding {
  CodeFolding({required this.tabSize});

  int tabSize;

  /// Where the lines of the folded regions start that stay in view.
  final Set<int> _folded = {};

  String _text = '';

  /// Where each line starts.
  List<int> lines = const [0];

  /// The last line of the region each line opens; absent where it opens none.
  Map<int, int> regions = const {};

  /// Languages whose indentation says what belongs together.
  static bool applies(String language) =>
      language != 'plaintext' && language != 'markdown';

  bool isFolded(int line) =>
      regions.containsKey(line) && _folded.contains(lines[line]);

  /// Takes [text], keeping what is folded where the text around it stays.
  void update(String text) {
    if (text == _text && lines.length > 1) return;
    final old = _text;
    var head = 0;
    final shorter = old.length < text.length ? old.length : text.length;
    while (head < shorter && old.codeUnitAt(head) == text.codeUnitAt(head)) {
      head++;
    }
    var tail = 0;
    while (tail < shorter - head &&
        old.codeUnitAt(old.length - 1 - tail) ==
            text.codeUnitAt(text.length - 1 - tail)) {
      tail++;
    }
    final kept = {
      for (final start in _folded)
        if (start <= head)
          start
        else if (start >= old.length - tail)
          start + text.length - old.length,
    };
    _text = text;
    _read();
    final opening = {for (final line in regions.keys) lines[line]};
    _folded
      ..clear()
      ..addAll(kept.intersection(opening));
  }

  void _read() {
    lines = [0];
    for (var at = _text.indexOf('\n'); at >= 0; at = _text.indexOf('\n', at + 1)) {
      lines.add(at + 1);
    }
    final found = <int, int>{};
    // The lines still open to deeper ones, the deepest last.
    final open = <({int line, int indent})>[];
    var last = -1;
    void close(int indent) {
      while (open.isNotEmpty && open.last.indent >= indent) {
        final region = open.removeLast();
        if (last > region.line) found[region.line] = last;
      }
    }

    for (var line = 0; line < lines.length; line++) {
      final indent = _indentOf(line);
      if (indent == null) continue;
      close(indent);
      open.add((line: line, indent: indent));
      last = line;
    }
    close(-1);
    regions = found;
  }

  /// How far [line] is indented; null for a blank one.
  int? _indentOf(int line) {
    final end = line + 1 < lines.length ? lines[line + 1] : _text.length;
    var width = 0;
    for (var at = lines[line]; at < end; at++) {
      switch (_text[at]) {
        case ' ':
          width++;
        case '\t':
          width += tabSize;
        case '\n' || '\r':
          return null;
        default:
          return width;
      }
    }
    return null;
  }

  void foldAll() => _folded
    ..clear()
    ..addAll(regions.keys.map((line) => lines[line]));

  void toggle(int line) {
    final start = lines[line];
    if (!_folded.remove(start)) _folded.add(start);
  }

  /// Opens every region that hides [offset]; whether there was one.
  bool reveal(int offset) {
    final hiding = [
      for (final MapEntry(key: line, value: last) in regions.entries)
        if (isFolded(line) &&
            offset >= lines[line + 1] &&
            (last + 1 == lines.length || offset < lines[last + 1]))
          lines[line],
    ];
    _folded.removeAll(hiding);
    return hiding.isNotEmpty;
  }

  /// The end of [line], where a caret stands that was in its region.
  int endOf(int line) => lines[line + 1] - 1;

  /// The hidden parts, in order, none within another.
  List<TextRange> get hidden {
    final ranges = <TextRange>[];
    for (final line in regions.keys.toList()..sort()) {
      if (!isFolded(line)) continue;
      final start = lines[line + 1];
      final last = regions[line]!;
      final end = last + 1 < lines.length ? lines[last + 1] : _text.length;
      if (ranges.isEmpty || start >= ranges.last.end) {
        ranges.add(TextRange(start: start, end: end));
      }
    }
    return ranges;
  }

  bool isHidden(int line, List<TextRange> hidden) => hidden.any(
      (range) => lines[line] >= range.start && lines[line] < range.end);
}
