/// Syntax highlighting for `codeEditor` (spec 10 §10.14).
///
/// A scan for the parts of a text that carry colour — comments, strings,
/// numbers, keywords, tags, keys, headings and code — and not a parser: it
/// reads a document that is being typed, so it answers for text no parser
/// of the language would accept.
library code_highlighter;

import 'package:flutter/widgets.dart';

/// What a highlighted run of a text is.
enum CodeToken { comment, string, number, keyword, tag, key, heading, code }

/// A highlighted run: the characters from [start] up to [end].
typedef CodeRun = ({int start, int end, CodeToken token});

/// The languages `codeEditor.language` names, `plaintext` among them.
Set<String> get codeLanguages => {'plaintext', ..._languages.keys};

/// A longer text is drawn without colour. It is scanned again with every
/// keystroke, and past this length that is felt.
const int maxHighlightedLength = 200000;

/// The highlighted runs of [text] in [language], in order and not
/// overlapping. Empty for `plaintext` and for a language not known here.
List<CodeRun> highlightCode(String text, String language) {
  final syntax = _languages[language];
  if (syntax == null || text.length > maxHighlightedLength) return const [];
  return syntax.scan(text);
}

/// A text controller that colours its text in [language].
class HighlightingController extends TextEditingController {
  HighlightingController({
    super.text,
    required this.language,
    required this.colors,
  });

  String language;
  Map<CodeToken, Color> colors;

  /// The parts not shown. Their characters stay in the text and are drawn
  /// with no height, so an offset means the same with and without them.
  List<TextRange> hidden = const [];

  static const TextStyle _gone =
      TextStyle(fontSize: 0.01, height: 1, color: Color(0x00000000));

  String? _scannedText;
  String? _scannedLanguage;
  List<CodeRun> _runs = const [];

  List<CodeRun> _runsOf(String text) {
    if (_scannedText != text || _scannedLanguage != language) {
      _runs = highlightCode(text, language);
      _scannedText = text;
      _scannedLanguage = language;
    }
    return _runs;
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final text = value.text;
    final runs = _runsOf(text);
    if (runs.isEmpty && hidden.isEmpty) {
      return super.buildTextSpan(
          context: context, style: style, withComposing: withComposing);
    }

    final composing =
        withComposing && value.isComposingRangeValid && !value.composing.isCollapsed
            ? value.composing
            : TextRange.empty;
    final spans = <TextSpan>[];

    // Text being composed is underlined, as an input method expects, and
    // keeps the colour it stands in.
    void add(int start, int end, Color? color) {
      if (start >= end) return;
      for (final edge in [composing.start, composing.end]) {
        if (edge > start && edge < end) {
          add(start, edge, color);
          add(edge, end, color);
          return;
        }
      }
      for (final range in hidden) {
        if (range.end <= start || range.start >= end) continue;
        add(start, range.start, color);
        final from = start > range.start ? start : range.start;
        final to = end < range.end ? end : range.end;
        spans.add(TextSpan(text: text.substring(from, to), style: _gone));
        add(range.end, end, color);
        return;
      }
      final composed = start >= composing.start && end <= composing.end;
      spans.add(TextSpan(
        text: text.substring(start, end),
        style: color == null && !composed
            ? null
            : TextStyle(
                color: color,
                decoration: composed ? TextDecoration.underline : null),
      ));
    }

    var at = 0;
    for (final run in runs) {
      add(at, run.start, null);
      add(run.start, run.end, colors[run.token]);
      at = run.end;
    }
    add(at, text.length, null);
    return TextSpan(style: style, children: spans);
  }
}

/// Reads a word by what follows it, for the languages where that is what
/// tells a key from a value. One is made for each scan.
typedef _Reader = CodeToken? Function(String text, String word, int end);

/// How one language is scanned: a pattern whose named groups say what they
/// matched, and the words that are keywords in it.
///
/// A scan takes time in proportion to the text. A pattern therefore looks
/// ahead only past what it has matched, and a [reader] past what no word
/// before it has looked at.
class _Syntax {
  _Syntax(String pattern,
      {String keywords = '', this.anyCase = false, this.reader})
      : _source = pattern,
        _keywords = keywords.isEmpty ? const {} : keywords.split(' ').toSet();

  final String _source;
  final Set<String> _keywords;
  final bool anyCase;
  final _Reader Function()? reader;

  late final RegExp _pattern = RegExp(_source, multiLine: true);
  late final Map<String, CodeToken> _groups = {
    for (final entry in _names.entries)
      if (_source.contains('(?<${entry.key}>')) entry.key: entry.value,
  };
  late final bool _hasWords = _source.contains('(?<word>');

  static const Map<String, CodeToken> _names = {
    'comment': CodeToken.comment,
    'string': CodeToken.string,
    'number': CodeToken.number,
    'keyword': CodeToken.keyword,
    'tag': CodeToken.tag,
    'key': CodeToken.key,
    'heading': CodeToken.heading,
    'code': CodeToken.code,
  };

  List<CodeRun> scan(String text) {
    final runs = <CodeRun>[];
    final read = reader?.call();
    for (final match in _pattern.allMatches(text)) {
      if (match.start == match.end) continue;
      final token = _tokenOf(text, match, read);
      if (token != null) {
        runs.add((start: match.start, end: match.end, token: token));
      }
    }
    return runs;
  }

  CodeToken? _tokenOf(String text, RegExpMatch match, _Reader? read) {
    for (final entry in _groups.entries) {
      if (match.namedGroup(entry.key) != null) return entry.value;
    }
    final word = _hasWords ? match.namedGroup('word') : null;
    if (word == null) return null;
    if (read != null) return read(text, word, match.end);
    return _keywords.contains(anyCase ? word.toLowerCase() : word)
        ? CodeToken.keyword
        : null;
  }
}

int _pastSpaces(String text, int at) {
  while (at < text.length && text.codeUnitAt(at) <= 0x20) {
    at++;
  }
  return at;
}

/// An attribute is a name with `=` and a quoted value behind it; any other
/// word is the text between the tags.
CodeToken? _readMarkup(String text, String word, int end) {
  final equals = _pastSpaces(text, end);
  if (equals >= text.length || text[equals] != '=') return null;
  final quote = _pastSpaces(text, equals + 1);
  return quote < text.length && (text[quote] == '"' || text[quote] == "'")
      ? CodeToken.key
      : null;
}

/// A word before a `{` belongs to a selector, and one before a `:` that a
/// declaration ends is a property.
_Reader _readStyle() {
  final edges = RegExp('[;{}]');
  final color = RegExp(r'^#[0-9a-fA-F]{3,8}$');
  var edge = -1;
  return (text, word, end) {
    if (edge < end) {
      final next = text.indexOf(edges, end);
      edge = next < 0 ? text.length : next;
    }
    if (edge < text.length && text[edge] == '{') return CodeToken.tag;
    if (color.hasMatch(word)) return CodeToken.number;
    final colon = _pastSpaces(text, end);
    return colon < text.length && text[colon] == ':' ? CodeToken.key : null;
  };
}

// The end of the text. `$` is the end of a line here.
const String _end = r'(?![\s\S])';

const String _slashComment = r'//.*';
const String _blockComment = '/\\*[\\s\\S]*?(?:\\*/|$_end)';
const String _hashComment = r'#.*';

// An opened string that is not closed ends with its line.
const String _double = r'"[^"\\\n]*(?:\\.[^"\\\n]*)*"?';
const String _single = r"'[^'\\\n]*(?:\\.[^'\\\n]*)*'?";
const String _backtick = '`[^`\\\\]*(?:\\\\[\\s\\S][^`\\\\]*)*(?:`|$_end)';
const String _tripleDouble = '"""[\\s\\S]*?(?:"""|$_end)';
const String _tripleSingle = "'''[\\s\\S]*?(?:'''|$_end)";

// One character, closed: an apostrophe also begins a Rust lifetime.
const String _character = r"'(?:\\[^\n']+|[^\\'\n])'";

const String _number =
    r'(?<number>0[xX][0-9a-fA-F_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?[a-zA-Z]*)';
const String _word = r'(?<word>[A-Za-z_$@][\w$]*)';

String _code(List<String> comments, List<String> strings,
        {String before = ''}) =>
    '(?<comment>${comments.join('|')})|(?<string>${strings.join('|')})|'
    '$before$_number|$_word';

final Map<String, _Syntax> _languages = {
  'javascript': _Syntax(
    _code([_slashComment, _blockComment], [_double, _single, _backtick]),
    keywords: _javascript,
  ),
  'typescript': _Syntax(
    _code([_slashComment, _blockComment], [_double, _single, _backtick]),
    keywords: '$_javascript abstract any as boolean declare enum implements '
        'interface is keyof namespace never number object private protected '
        'public readonly satisfies string symbol type unknown',
  ),
  'dart': _Syntax(
    _code([_slashComment, _blockComment],
        [_tripleDouble, _tripleSingle, _double, _single]),
    keywords: 'abstract as assert async await base bool break case catch '
        'class const continue covariant default deferred do double dynamic '
        'else enum export extends extension external factory false final '
        'finally for Function get hide if implements import in int interface '
        'is late library mixin new null num on operator part required '
        'rethrow return sealed set show static String super switch sync this '
        'throw true try typedef var void when while with yield',
  ),
  'python': _Syntax(
    _code([_hashComment], [_tripleDouble, _tripleSingle, _double, _single]),
    keywords: 'and as assert async await break case class continue def del '
        'elif else except False finally for from global if import in is '
        'lambda match None nonlocal not or pass raise return self True try '
        'while with yield',
  ),
  'java': _Syntax(
    _code([_slashComment, _blockComment], [_tripleDouble, _double, _single]),
    keywords: 'abstract assert boolean break byte case catch char class '
        'const continue default do double else enum extends false final '
        'finally float for if implements import instanceof int interface '
        'long native new null package permits private protected public '
        'record return sealed short static strictfp super switch '
        'synchronized this throw throws transient true try var void volatile '
        'while yield',
  ),
  'kotlin': _Syntax(
    _code([_slashComment, _blockComment], [_tripleDouble, _double, _single]),
    keywords: 'abstract actual annotation as break by catch class companion '
        'const constructor continue crossinline data do else enum expect '
        'external false final finally for fun get if import in infix init '
        'inline inner interface internal is lateinit noinline null object '
        'open operator out override package private protected public reified '
        'return sealed set super suspend tailrec this throw true try '
        'typealias val var vararg when where while',
  ),
  'swift': _Syntax(
    _code([_slashComment, _blockComment], [_tripleDouble, _double]),
    keywords: 'actor any as associatedtype async await break case catch '
        'class continue convenience default defer deinit do else enum '
        'extension fallthrough false fileprivate final for func get guard if '
        'import in indirect init inout internal is lazy let mutating nil '
        'nonmutating open operator optional override private protocol public '
        'repeat required rethrows return self Self set some static struct '
        'subscript super switch throw throws true try typealias unowned var '
        'weak where while',
  ),
  'go': _Syntax(
    _code([_slashComment, _blockComment],
        ['`[^`]*(?:`|$_end)', _double, _single]),
    keywords: 'any bool break byte case chan const continue default defer '
        'else error fallthrough false float32 float64 for func go goto if '
        'import int int16 int32 int64 int8 interface iota map nil package '
        'range return rune select string struct switch true type uint uint16 '
        'uint32 uint64 uint8 uintptr var',
  ),
  'rust': _Syntax(
    _code([_slashComment, _blockComment], [_double, _character]),
    keywords: 'as async await bool break char const continue crate dyn else '
        'enum extern f32 f64 false fn for i128 i16 i32 i64 i8 if impl in '
        'isize let loop match mod move mut pub ref return self Self static '
        'str struct super trait true type u128 u16 u32 u64 u8 union unsafe '
        'use usize where while',
  ),
  'c': _Syntax(
    _code([_slashComment, _blockComment], [_double, _single],
        before: _directive),
    keywords: _c,
  ),
  'cpp': _Syntax(
    _code([_slashComment, _blockComment], [_double, _single],
        before: _directive),
    keywords: '$_c alignas alignof and bool catch class concept consteval '
        'constexpr constinit const_cast co_await co_return co_yield decltype '
        'delete dynamic_cast explicit export false final friend mutable '
        'namespace new noexcept not nullptr operator or override private '
        'protected public reinterpret_cast requires static_assert '
        'static_cast template this thread_local throw true try typeid '
        'typename using virtual wchar_t xor',
  ),
  'csharp': _Syntax(
    _code([_slashComment, _blockComment], [_tripleDouble, _double, _single],
        before: _directive),
    keywords: 'abstract as async await base bool break byte case catch char '
        'checked class const continue decimal default delegate do double '
        'else enum event explicit extern false finally fixed float for '
        'foreach get if implicit in init int interface internal is lock long '
        'namespace new null object operator out override params private '
        'protected public readonly record ref required return sbyte sealed '
        'set short sizeof stackalloc static string struct switch this throw '
        'true try typeof uint ulong unchecked unsafe ushort using var '
        'virtual void volatile when where while with yield',
  ),
  'ruby': _Syntax(
    _code([_hashComment], [_double, _single]),
    keywords: 'alias and begin break case class def defined do else elsif '
        'end ensure extend false for if in include module next nil not or '
        'private protected public raise redo require require_relative rescue '
        'retry return self super then true undef unless until when while '
        'yield',
  ),
  'php': _Syntax(
    _code([_slashComment, _hashComment, _blockComment], [_double, _single],
        before: r'(?<keyword><\?(?:php|=)?|\?>)|'),
    keywords: 'abstract and array as bool break callable case catch class '
        'clone const continue declare default do echo else elseif empty enum '
        'extends false final finally float fn for foreach function global if '
        'implements include include_once instanceof int interface isset list '
        'match mixed namespace new null or print private protected public '
        'readonly require require_once return self static string switch '
        'throw trait true try unset use var void while yield',
  ),
  'sql': _Syntax(
    _code([r'--.*', _blockComment],
        [r"'[^']*(?:''[^']*)*(?:'|" '$_end)', _double]),
    anyCase: true,
    keywords: 'add all alter and any as asc begin between bigint blob '
        'boolean by case cast char check column commit constraint create '
        'cross current_date current_timestamp database date decimal default '
        'delete desc distinct double drop else end except exists false float '
        'foreign from full function grant group having if in index inner '
        'insert int integer intersect into is join key left like limit not '
        'null numeric offset on or order outer over partition primary '
        'procedure real references returning revoke right rollback select '
        'set smallint table text then time timestamp transaction trigger '
        'true truncate union unique update using values varchar view when '
        'where with',
  ),
  'json': _Syntax(
    '(?<comment>$_slashComment|$_blockComment)|'
    '(?<key>$_double(?=\\s*:))|(?<string>$_double)|'
    r'(?<number>-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)|(?<word>[A-Za-z]+)',
    keywords: 'true false null',
  ),
  // A `#` opens a comment only where a word does not hold it.
  'yaml': _Syntax(
    '(?<comment>$_hashComment)|'
    '(?<key>(?:$_double|$_single)(?=[ \\t]*:(?:\\s|$_end))|'
    r'^[ \t]*(?:-[ \t]+)*'
    '[^\\s#\'"&*!|>%@`{\\[\\]},:-][^:#\\n]*(?=:(?:\\s|$_end)))|'
    '(?<string>$_double|$_single)|'
    r'(?<keyword>^(?:---|\.\.\.)[ \t]*$|[&*!][\w!/.-]+)|'
    r'(?<number>-?\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?(?![^\s,\]}]))|'
    r'''(?<word>[^\s"'#,\[\]{}][^\s,\[\]{}]*)''',
    anyCase: true,
    keywords: 'true false null yes no on off ~',
  ),
  'xml': _Syntax(_markup, reader: () => _readMarkup),
  'html': _Syntax(_markup, reader: () => _readMarkup),
  'css': _Syntax(
    '(?<comment>$_blockComment)|(?<string>$_double|$_single)|'
    r'(?<keyword>@[\w-]+|![ \t]*important\b)|'
    r'(?<number>-?(?:\d+\.?\d*|\.\d+)(?:%|[a-zA-Z]+)?)|'
    r'(?<word>[.#]?[A-Za-z0-9_-]+)',
    reader: _readStyle,
  ),
  'markdown': _Syntax(
    '(?<code>^[ \\t]*(?:```[\\s\\S]*?(?:^[ \\t]*```|$_end)|'
    '~~~[\\s\\S]*?(?:^[ \\t]*~~~|$_end))|`[^`\\n]+`)|'
    r'(?<heading>^#{1,6}[ \t].*)|'
    '(?<comment><!--[\\s\\S]*?(?:-->|$_end))|'
    r'(?<keyword>^[ \t]*(?:[-*+]|\d+[.)])(?=[ \t]))|'
    r'(?<string>\]\([^()\n]*\))',
  ),
  'shell': _Syntax(
    '(?<comment>$_hashComment)|'
    "(?<string>\"[^\"\\\\]*(?:\\\\[\\s\\S][^\"\\\\]*)*(?:\"|$_end)|"
    "'[^']*(?:'|$_end))|"
    r'(?<key>\$(?:\{[^}\n]*\}?|\w+|[#?@*!$-]))|'
    r'(?<number>\d+(?![^\s;|&()<>]))|'
    r'''(?<word>[^\s"'#$;|&()<>][^\s"'$;|&()<>]*)''',
    keywords: 'alias break case cd continue do done echo elif else esac eval '
        'exec exit export false fi for function if in local printf read '
        'readonly return select set shift source test then trap true unset '
        'until while',
  ),
};

const String _javascript =
    'async await break case catch class const continue debugger default '
    'delete do else export extends false finally for from function get if '
    'import in instanceof let new null of return set static super switch '
    'this throw true try typeof undefined var void while with yield';

const String _c =
    'auto break case char const continue default do double else enum extern '
    'float for goto if inline int long register restrict return short signed '
    'sizeof static struct switch typedef union unsigned void volatile while';

const String _directive = r'(?<keyword>^[ \t]*#[ \t]*[a-z]+)|';

// An attribute's value is a string only behind its `=`: quotes in the text
// between tags are text.
const String _markup = '(?<comment><!--[\\s\\S]*?(?:-->|$_end))|'
    r'(?<keyword><[!?][^>]*>?|&#?\w+;)|'
    r'(?<tag></?[A-Za-z][\w:.-]*|/?>)|'
    r'(?<string>=\s*(?:"[^"]*"|' "'[^']*'))|"
    r'(?<word>[\w:@.-]+)';
