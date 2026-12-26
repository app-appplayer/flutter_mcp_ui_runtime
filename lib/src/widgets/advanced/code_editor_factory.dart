/// Code editor widget factory for MCP UI DSL v1.1
///
/// Provides a code editor with syntax highlighting and line numbers.
library code_editor_factory;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderEditable;
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show DslRule;

import '../../host/host_gate.dart';
import '../../renderer/render_context.dart';
import '../../utils/mcp_logger.dart';
import '../widget_factory.dart';
import 'code_folding.dart';
import 'code_highlighter.dart';

/// An editor theme (spec 10 §10.14): the surface, its text and line
/// numbers, and the colour of each kind of highlighted text.
class EditorPalette {
  const EditorPalette(
      this.background, this.text, this.lineNumber, this.tokens);
  final Color background;
  final Color text;
  final Color lineNumber;
  final Map<CodeToken, Color> tokens;
}

/// The palette [name] names; null where it names none.
EditorPalette? editorPalette(String name) => switch (name) {
      'vsLight' || 'light' => const EditorPalette(Color(0xFFFFFFFF), Color(0xFF1F2328), Color(0xFF6E7681), {
        CodeToken.comment: Color(0xFF008000),
        CodeToken.string: Color(0xFFA31515),
        CodeToken.number: Color(0xFF098658),
        CodeToken.keyword: Color(0xFF0000FF),
        CodeToken.tag: Color(0xFF800000),
        CodeToken.key: Color(0xFF0451A5),
        CodeToken.heading: Color(0xFF800000),
        CodeToken.code: Color(0xFFA31515),
      }),
      'vsDark' || 'dark' => const EditorPalette(Color(0xFF1E1E1E), Color(0xFFD4D4D4), Color(0xFF858585), {
        CodeToken.comment: Color(0xFF6A9955),
        CodeToken.string: Color(0xFFCE9178),
        CodeToken.number: Color(0xFFB5CEA8),
        CodeToken.keyword: Color(0xFF569CD6),
        CodeToken.tag: Color(0xFF569CD6),
        CodeToken.key: Color(0xFF9CDCFE),
        CodeToken.heading: Color(0xFF569CD6),
        CodeToken.code: Color(0xFFCE9178),
      }),
      'monokai' => const EditorPalette(Color(0xFF272822), Color(0xFFF8F8F2), Color(0xFF75715E), {
        CodeToken.comment: Color(0xFF88846F),
        CodeToken.string: Color(0xFFE6DB74),
        CodeToken.number: Color(0xFFAE81FF),
        CodeToken.keyword: Color(0xFFF92672),
        CodeToken.tag: Color(0xFFF92672),
        CodeToken.key: Color(0xFFA6E22E),
        CodeToken.heading: Color(0xFFA6E22E),
        CodeToken.code: Color(0xFFE6DB74),
      }),
      'solarizedLight' => const EditorPalette(Color(0xFFFDF6E3), Color(0xFF586E75), Color(0xFF93A1A1), {
        CodeToken.comment: Color(0xFF93A1A1),
        CodeToken.string: Color(0xFF2AA198),
        CodeToken.number: Color(0xFFD33682),
        CodeToken.keyword: Color(0xFF859900),
        CodeToken.tag: Color(0xFF268BD2),
        CodeToken.key: Color(0xFF268BD2),
        CodeToken.heading: Color(0xFFCB4B16),
        CodeToken.code: Color(0xFF2AA198),
      }),
      'solarizedDark' => const EditorPalette(Color(0xFF002B36), Color(0xFF93A1A1), Color(0xFF586E75), {
        CodeToken.comment: Color(0xFF586E75),
        CodeToken.string: Color(0xFF2AA198),
        CodeToken.number: Color(0xFFD33682),
        CodeToken.keyword: Color(0xFF859900),
        CodeToken.tag: Color(0xFF268BD2),
        CodeToken.key: Color(0xFF268BD2),
        CodeToken.heading: Color(0xFFCB4B16),
        CodeToken.code: Color(0xFF2AA198),
      }),
      'github' => const EditorPalette(Color(0xFFFFFFFF), Color(0xFF24292F), Color(0xFF6E7781), {
        CodeToken.comment: Color(0xFF6E7781),
        CodeToken.string: Color(0xFF0A3069),
        CodeToken.number: Color(0xFF0550AE),
        CodeToken.keyword: Color(0xFFCF222E),
        CodeToken.tag: Color(0xFF116329),
        CodeToken.key: Color(0xFF0550AE),
        CodeToken.heading: Color(0xFF0550AE),
        CodeToken.code: Color(0xFF0A3069),
      }),
      'dracula' => const EditorPalette(Color(0xFF282A36), Color(0xFFF8F8F2), Color(0xFF6272A4), {
        CodeToken.comment: Color(0xFF6272A4),
        CodeToken.string: Color(0xFFF1FA8C),
        CodeToken.number: Color(0xFFBD93F9),
        CodeToken.keyword: Color(0xFFFF79C6),
        CodeToken.tag: Color(0xFFFF79C6),
        CodeToken.key: Color(0xFF8BE9FD),
        CodeToken.heading: Color(0xFFBD93F9),
        CodeToken.code: Color(0xFF50FA7B),
      }),
      _ => null,
    };

final MCPLogger _logger = MCPLogger('CodeEditorWidgetFactory');
final Set<String> _warned = {};

/// Says once that [value] is none [property] takes and what stands for it.
/// An editor is built again with every change around it.
void _warnUnknown(String property, String value, String fallback) {
  if (_warned.add('$property=$value')) {
    _logger.warning(
        'codeEditor: "$value" is not a $property; using $fallback');
  }
}

/// Copies [text] through the host's clipboard part (spec 06 §6.6). The
/// person pressing the control is the consent, so the request is the
/// widget's own, not a `client.clipboard` action. With no part, or where the
/// host refuses, the failure goes to the host and nothing is drawn.
Future<void> _copy(String text, RenderContext context) async {
  try {
    await context.hostGate.call(
      HostOperation(
        'codeEditor.copy',
        scope: context.documentScope,
        userInitiated: true,
        surface: context.liveBuildContext,
        reports: true,
      ),
      context.capabilities.clipboard,
      (clipboard, request) => clipboard.write(request, text),
    );
  } on Exception catch (_) {
    // Reported by the gate; the press ends here.
  }
}

/// Factory for Code Editor widgets
class CodeEditorWidgetFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    // Extract properties — binding shorthand: when `code` is
    // omitted, read from the `binding` state path.
    final binding = stringOf(properties['binding'], context);
    final rawCode = properties['code'] != null
        ? context.resolve(properties['code'])
        : (binding != null ? context.getState(binding) : '');
    final code = rawCode?.toString() ?? '';
    final rawLang = readEnum(properties['language'], context) ?? 'plaintext';
    // `plain` is another spelling of `plaintext`. A language not named by
    // the spec is shown as plain text (§10.14).
    var language = rawLang == 'plain' ? 'plaintext' : rawLang;
    if (!codeLanguages.contains(language)) {
      _warnUnknown('language', language, 'plaintext');
      language = 'plaintext';
    }
    final readOnly = boolOf(properties['readOnly'], context) ?? false;
    final showLineNumbers = boolOf(properties['showLineNumbers'], context) ?? true;
    final fontSize = (dimensionOf(properties['fontSize'], context))?.toDouble() ?? 14.0;
    // `theme` selects light / dark palette. Defaults to
    // `vsDark` — the same palette the legacy `dark` spelling resolves to, and
    // the canonical name. A default has to be a value the spec advertises;
    // `dark` is accepted but no longer offered.
    final theme = readEnum(properties['theme'], context) ?? 'vsDark';
    // Read and discarded before: pressing Tab in an editor that declared
    // `tabSize: 4` moved focus out of the field instead of indenting.
    final tabSize = (dimensionOf(properties['tabSize'], context))?.toInt() ?? 2;
    final lineHeight = (dimensionOf(properties['lineHeight'], context))?.toDouble() ?? 1.5;
    final width = (dimensionOf(properties['width'], context))?.toDouble();
    final height = (dimensionOf(properties['height'], context))?.toDouble() ?? 300.0;

    // Theme palette — author-supplied properties win, then the
    // `theme` prop selects a named palette (one of
    // `vsLight` / `vsDark` / `monokai` / `solarizedLight` /
    // `solarizedDark` / `github` / `dracula`). Legacy `light` / `dark`
    // strings are accepted as aliases of `vsLight` / `vsDark`.
    //
    // An unknown name is `vsLight` (§10.14). A document that declares a
    // version before 1.5 is drawn in the default theme, as it always was.
    var palette = editorPalette(theme);
    if (palette == null) {
      final fallback = DslRule.editorThemeFallback
              .holds(context.documentScope.dslVersion)
          ? 'vsLight'
          : 'vsDark';
      _warnUnknown('theme', theme, fallback);
      palette = editorPalette(fallback)!;
    }
    final defaultBg = palette.background;
    final defaultText = palette.text;
    final defaultLineNum = palette.lineNumber;
    final backgroundColor =
        parseColor(properties['backgroundColor'], context) ?? defaultBg;
    final textColor =
        parseColor(properties['textColor'], context) ?? defaultText;
    final lineNumberColor =
        parseColor(properties['lineNumberColor'], context) ?? defaultLineNum;

    // Action handlers
    final onChange = actionOf(properties['onChange'] ?? properties['change'], context);

    // `copyable` offers a copy-to-clipboard control over the editor surface.
    final copyable = context.resolve<bool>(properties['copyable'] ?? false);

    // An earlier document sees every line, as it always did.
    final folds = CodeFolding.applies(language) &&
        DslRule.codeFolding.holds(context.documentScope.dslVersion);

    Widget editor = _CodeEditor(
      folds: folds,
      expandAll: boolOf(properties['expandAll'], context) ?? true,
      code: code,
      language: language,
      tokenColors: palette.tokens,
      copyable: copyable,
      readOnly: readOnly,
      tabSize: tabSize,
      showLineNumbers: showLineNumbers,
      fontSize: fontSize,
      lineHeight: lineHeight,
      backgroundColor: backgroundColor,
      textColor: textColor,
      lineNumberColor: lineNumberColor,
      onChange: onChange,
      context: context,
    );

    editor = SizedBox(
      width: width,
      height: height,
      child: editor,
    );

    return applyCommonWrappers(editor, properties, context);
  }
}

class _CodeEditor extends StatefulWidget {
  /// Whether regions can be folded at all.
  final bool folds;

  /// Whether every region is open on load.
  final bool expandAll;
  final String code;
  final String language;
  final Map<CodeToken, Color> tokenColors;
  final bool copyable;
  final bool readOnly;

  /// Spaces inserted when Tab is pressed.
  final int tabSize;
  final bool showLineNumbers;
  final double fontSize;
  final double lineHeight;
  final Color backgroundColor;
  final Color textColor;
  final Color lineNumberColor;
  final Map<String, dynamic>? onChange;
  final RenderContext context;

  const _CodeEditor({
    required this.folds,
    required this.expandAll,
    required this.code,
    required this.language,
    required this.tokenColors,
    required this.copyable,
    required this.readOnly,
    this.tabSize = 2,
    required this.showLineNumbers,
    required this.fontSize,
    required this.lineHeight,
    required this.backgroundColor,
    required this.textColor,
    required this.lineNumberColor,
    this.onChange,
    required this.context,
  });

  @override
  State<_CodeEditor> createState() => _CodeEditorState();
}

class _CodeEditorState extends State<_CodeEditor> {
  late HighlightingController _controller;
  late ScrollController _scrollController;
  late ScrollController _lineNumberScrollController;
  late final CodeFolding _folding = CodeFolding(tabSize: widget.tabSize);
  final GlobalKey _field = GlobalKey();

  /// How tall each line is drawn; a long one takes several rows.
  List<double> _heights = const [];
  Object? _measured;

  /// The text the regions were last read from.
  String? _read;

  /// Reads the regions again after the text or the caret has moved.
  void _follow() {
    final text = _controller.text;
    final loaded = (_read ?? '').isEmpty && text.isNotEmpty;
    var changed = _read != text;
    if (changed) {
      _folding
        ..tabSize = widget.tabSize
        ..update(text);
      _read = text;
    }
    if (loaded && widget.folds && !widget.expandAll) _folding.foldAll();
    final caret = _controller.selection.extentOffset;
    // What the caret goes to is shown, so nothing is edited out of sight.
    if (caret >= 0 && _folding.reveal(caret)) changed = true;
    if (!changed) return;
    _controller.hidden = widget.folds ? _folding.hidden : const [];
    // The text may be pushed while the tree is built.
    if (WidgetsBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      setState(() {});
    }
  }

  void _toggle(int line) {
    _folding.toggle(line);
    final caret = _controller.selection.extentOffset;
    final hidden = _folding.hidden;
    if (hidden.any((range) => caret >= range.start && caret <= range.end) &&
        _folding.isFolded(line)) {
      _controller.selection =
          TextSelection.collapsed(offset: _folding.endOf(line));
    }
    setState(() => _controller.hidden = hidden);
  }

  /// Reads from the drawn text how tall its lines are.
  void _measure() {
    if (!mounted) return;
    RenderEditable? found;
    void find(RenderObject node) {
      if (node is RenderEditable) {
        found = node;
      } else if (found == null) {
        node.visitChildren(find);
      }
    }

    final field = _field.currentContext?.findRenderObject();
    if (field == null) return;
    find(field);
    final text = found;
    if (text == null || !text.hasSize) return;
    final key = (
      _controller.text,
      _controller.hidden,
      text.size.width,
      text.textScaler,
      text.text?.style,
    );
    if (key == _measured) return;
    _measured = key;
    final painter = TextPainter(
      text: text.text,
      textDirection: text.textDirection,
      textScaler: text.textScaler,
      strutStyle: text.strutStyle,
      locale: text.locale,
      textHeightBehavior: text.textHeightBehavior,
      textWidthBasis: text.textWidthBasis,
    )..layout(
        // The room a field keeps for its caret.
        maxWidth: (text.size.width - text.cursorWidth - 1)
            .clamp(0, double.infinity));
    final heights = <double>[];
    var height = 0.0;
    for (final row in painter.computeLineMetrics()) {
      height += row.height;
      if (row.hardBreak) {
        heights.add(height);
        height = 0;
      }
    }
    painter.dispose();
    if (listEquals(heights, _heights)) return;
    setState(() => _heights = heights);
  }

  @override
  void initState() {
    super.initState();
    _controller = HighlightingController(
      text: widget.code,
      language: widget.language,
      colors: widget.tokenColors,
    );
    _follow();
    _controller.addListener(_follow);
    _scrollController = ScrollController();
    _lineNumberScrollController = ScrollController();

    // Sync scroll between line numbers and code
    _scrollController.addListener(_syncScroll);
  }

  @override
  void didUpdateWidget(_CodeEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller
      ..language = widget.language
      ..colors = widget.tokenColors;
    // Keep the editor in sync when the bound `code` prop changes after
    // the first build (e.g. state is hydrated asynchronously). Only push
    // the new text when it actually differs — rewriting the same string
    // would clobber the caret position.
    if (widget.code != _controller.text && widget.code != oldWidget.code) {
      final selection = _controller.selection;
      _controller.text = widget.code;
      if (selection.start <= widget.code.length &&
          selection.end <= widget.code.length) {
        _controller.selection = selection;
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    _lineNumberScrollController.dispose();
    super.dispose();
  }

  void _syncScroll() {
    if (_lineNumberScrollController.hasClients) {
      _lineNumberScrollController.jumpTo(_scrollController.offset);
    }
  }

  void _onChanged(String value) {
    if (widget.onChange != null) {
      final eventContext = widget.context.createChildContext(
        variables: {
          'event': {
            'value': value,
            'lineCount': value.split('\n').length,
          }
        },
      );
      widget.context.actionHandler.execute(widget.onChange!, eventContext);
    }
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final lineCount = _folding.lines.length;
    final hidden = _controller.hidden;
    final row = widget.fontSize * widget.lineHeight;
    double heightOf(int line) => line < _heights.length &&
            _heights.length == lineCount
        ? _heights[line]
        : _folding.isHidden(line, hidden)
            ? 0
            : row;

    final surface = Container(
      decoration: BoxDecoration(
        color: widget.backgroundColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: widget.lineNumberColor.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Line numbers, and the controls of the regions
          if (widget.showLineNumbers || widget.folds)
            Container(
              width: (widget.showLineNumbers ? 50 : 0) +
                  (widget.folds ? 20 : 0),
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                border: Border(
                  right: BorderSide(
                    color: widget.lineNumberColor.withValues(alpha: 0.3),
                  ),
                ),
              ),
              child: ListView.builder(
                // An inner list takes no device inset (§2.4.13).
                padding: EdgeInsets.zero,
                controller: _lineNumberScrollController,
                itemCount: lineCount,
                itemExtentBuilder: (index, _) =>
                    index < lineCount ? heightOf(index) : null,
                itemBuilder: (context, index) =>
                    _folding.isHidden(index, hidden)
                        ? const SizedBox.shrink()
                        : _gutterLine(index, row),
              ),
            ),
          // Code editor
          Expanded(
            child: SingleChildScrollView(
              controller: _scrollController,
              padding: const EdgeInsets.all(12),
              child: CallbackShortcuts(
                bindings: <ShortcutActivator, VoidCallback>{
                  const SingleActivator(LogicalKeyboardKey.tab): _insertTab,
                },
                child: TextField(
                key: _field,
                controller: _controller,
                // A line drawn with no height keeps none. A disabled strut
                // still gives each line the default font's.
                strutStyle: hidden.isEmpty
                    ? null
                    : const StrutStyle(fontSize: 0.01, height: 1),
                readOnly: widget.readOnly,
                maxLines: null,
                onChanged: _onChanged,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: widget.fontSize,
                  height: widget.lineHeight,
                  color: widget.textColor,
                ),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.zero,
                  isDense: true,
                ),
              ),
              ),
            ),
          ),
        ],
      ),
    );
    if (!widget.copyable) return surface;
    return Stack(
      children: [
        Positioned.fill(child: surface),
        Positioned(
          top: 4,
          right: 4,
          child: IconButton(
            tooltip: widget.context.wordOrNull('action.copy'),
            iconSize: 18,
            icon: const Icon(Icons.copy),
            // What the editor holds now, edits included.
            onPressed: () => _copy(_controller.text, widget.context),
          ),
        ),
      ],
    );
  }

  Widget _gutterLine(int line, double row) {
    final number = Text(
      '${line + 1}',
      textAlign: TextAlign.right,
      style: TextStyle(
        fontFamily: 'monospace',
        fontSize: widget.fontSize,
        height: widget.lineHeight,
        color: widget.lineNumberColor,
      ),
    );
    final folded = _folding.isFolded(line);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showLineNumbers) Expanded(child: number),
        if (widget.folds)
          SizedBox(
            width: 20,
            height: row,
            child: !_folding.regions.containsKey(line)
                ? null
                : Semantics(
                    button: true,
                    expanded: !folded,
                    label: widget.context.wordOrNull(
                        folded ? 'codeEditor.unfold' : 'codeEditor.fold'),
                    child: InkWell(
                      onTap: () => _toggle(line),
                      child: Icon(
                        folded ? Icons.chevron_right : Icons.expand_more,
                        size: row < 16 ? row : 16,
                        color: folded
                            ? widget.textColor
                            : widget.lineNumberColor,
                      ),
                    ),
                  ),
          ),
      ],
    );
  }

  /// Indents by [tabSize] spaces at the caret. Without this, Tab in a code
  /// editor moves focus to the next widget — the one thing an editor must
  /// not do with that key.
  void _insertTab() {
    if (widget.readOnly) return;
    final selection = _controller.selection;
    final text = _controller.text;
    final start = selection.start < 0 ? text.length : selection.start;
    final end = selection.end < 0 ? text.length : selection.end;
    final indent = ' ' * widget.tabSize;
    final updated = text.replaceRange(start, end, indent);
    _controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: start + indent.length),
    );
    _onChanged(updated);
  }
}
