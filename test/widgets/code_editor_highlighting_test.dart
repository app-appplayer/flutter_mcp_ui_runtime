// `codeEditor` (10 §10.14): the languages it colours, what an unknown name
// falls back to, and what its copy control copies.

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/code_highlighter.dart';
import 'package:flutter_test/flutter_test.dart';

class _Clipboard implements ClipboardPort {
  String? held;
  @override
  Future<String?> read(HostRequest request) async => held;
  @override
  Future<void> write(HostRequest request, String text) async => held = text;
}

void main() {
  Future<MCPUIRuntime> show(WidgetTester tester, Map<String, dynamic> editor,
      {String version = '1.5',
      RuntimeCapabilities parts = RuntimeCapabilities.none}) async {
    final runtime = MCPUIRuntime();
    runtime.engine.capabilities = parts;
    await runtime.initialize({
      'type': 'page',
      'title': 'P',
      'version': version,
      'state': {
        'initial': {'theme': 'neon'}
      },
      'content': {'type': 'codeEditor', ...editor},
    }, useCache: false);
    addTearDown(runtime.destroy);
    await tester
        .pumpWidget(MaterialApp(home: Scaffold(body: runtime.buildUI())));
    await tester.pumpAndSettle();
    return runtime;
  }

  /// Text → token of every run of [code].
  Map<String, CodeToken> tokens(String code, String language) => {
        for (final run in highlightCode(code, language))
          code.substring(run.start, run.end).trim(): run.token,
      };

  test('every language the spec names is known', () {
    expect(codeLanguages, {
      'plaintext', 'javascript', 'typescript', 'dart', 'python', 'java', //
      'kotlin', 'swift', 'go', 'rust', 'c', 'cpp', 'csharp', 'ruby', 'php',
      'sql', 'json', 'yaml', 'xml', 'html', 'css', 'markdown', 'shell',
    });
  });

  group('tokens', () {
    test('code', () {
      final found = tokens('''
/* two
lines */
final x1 = 0x1F; // rest
return "a \\" b";
''', 'dart');
      expect(found, {
        '/* two\nlines */': CodeToken.comment,
        'final': CodeToken.keyword,
        '0x1F': CodeToken.number,
        '// rest': CodeToken.comment,
        'return': CodeToken.keyword,
        '"a \\" b"': CodeToken.string,
      });
    });

    test('a comment mark in a string is text, and the reverse', () {
      expect(tokens('x = "http://a"', 'javascript'),
          {'"http://a"': CodeToken.string});
      expect(tokens('# don\'t', 'python'), {"# don't": CodeToken.comment});
      expect(tokens(r'echo $# a#b "x" # c', 'shell'), {
        'echo': CodeToken.keyword,
        r'$#': CodeToken.key,
        '"x"': CodeToken.string,
        '# c': CodeToken.comment,
      });
    });

    test('a Rust lifetime is not a string', () {
      expect(tokens("fn f<'a>(x: &'a str) { 'c' }", 'rust'), {
        'fn': CodeToken.keyword,
        'str': CodeToken.keyword,
        "'c'": CodeToken.string,
      });
    });

    test('SQL keywords in any case', () {
      expect(tokens("select a FROM t where b = 'x' -- c", 'sql'), {
        'select': CodeToken.keyword,
        'FROM': CodeToken.keyword,
        'where': CodeToken.keyword,
        "'x'": CodeToken.string,
        '-- c': CodeToken.comment,
      });
    });

    test('data', () {
      expect(tokens('{"a": "b", "n": -1.5, "t": true}', 'json'), {
        '"a"': CodeToken.key,
        '"b"': CodeToken.string,
        '"n"': CodeToken.key,
        '-1.5': CodeToken.number,
        '"t"': CodeToken.key,
        'true': CodeToken.keyword,
      });
      expect(
          tokens('name: app # c\nlist:\n  - id: 3\n  - url: http://x\non: yes',
              'yaml'),
          {
            'name': CodeToken.key,
            '# c': CodeToken.comment,
            'list': CodeToken.key,
            '- id': CodeToken.key,
            '3': CodeToken.number,
            '- url': CodeToken.key,
            'on': CodeToken.key,
            'yes': CodeToken.keyword,
          });
    });

    test('markup and style', () {
      expect(tokens('<!-- c --><a href="x">say "hi"</a>', 'html'), {
        '<!-- c -->': CodeToken.comment,
        '<a': CodeToken.tag,
        'href': CodeToken.key,
        '="x"': CodeToken.string,
        '>': CodeToken.tag,
        '</a': CodeToken.tag,
      });
      expect(tokens('a:hover { color: #fff; width: 10px } /* c */', 'css'), {
        'a': CodeToken.tag,
        'hover': CodeToken.tag,
        'color': CodeToken.key,
        '#fff': CodeToken.number,
        'width': CodeToken.key,
        '10px': CodeToken.number,
        '/* c */': CodeToken.comment,
      });
      expect(tokens('# Title\ntext `x` y\n```\n# code\n```\n', 'markdown'), {
        '# Title': CodeToken.heading,
        '`x`': CodeToken.code,
        '```\n# code\n```': CodeToken.code,
      });
    });

    test('runs are in order and apart in every language, whatever the text',
        () {
      const text = '''
"open 'mixed` /* <a b="c # -- {{ }} \\
key: "v" #! @x 1.2.3e
''' "```\n# h\n'''\"\"\"";
      for (final language in codeLanguages) {
        var at = 0;
        for (final run in highlightCode(text * 3, language)) {
          expect(run.start, greaterThanOrEqualTo(at), reason: language);
          expect(run.end, greaterThan(run.start), reason: language);
          at = run.end;
        }
      }
    });

    test('a long text does not hold the frame, and a longer one is plain', () {
      for (final language in codeLanguages) {
        for (final unit in ['a', '"', "'", 'a: ', 'word ', '/', '<a ', '#']) {
          final text = (unit * maxHighlightedLength)
              .substring(0, maxHighlightedLength ~/ 4);
          final watch = Stopwatch()..start();
          highlightCode(text, language);
          expect(watch.elapsedMilliseconds, lessThan(2000),
              reason: '$language over a run of "$unit"');
        }
      }
      expect(highlightCode('1' * (maxHighlightedLength + 1), 'dart'), isEmpty);
    });
  });

  group('in the editor', () {
    /// Colour of [text] as the field draws it.
    Color? colorOf(WidgetTester tester, String text) {
      final editable = tester.state<EditableTextState>(find.byType(EditableText));
      Color? found;
      editable.renderEditable.text!.visitChildren((span) {
        if (span is TextSpan && span.text == text) found = span.style?.color;
        return found == null;
      });
      return found;
    }

    Color? background(WidgetTester tester) {
      final box = tester.widget<Container>(find
          .ancestor(of: find.byType(Row), matching: find.byType(Container))
          .first);
      return (box.decoration! as BoxDecoration).color;
    }

    testWidgets('the text is coloured from the theme and stays editable',
        (tester) async {
      await show(tester, {
        'code': 'return 1;',
        'language': 'dart',
        'theme': 'vsDark',
      });
      expect(colorOf(tester, 'return'), const Color(0xFF569CD6));
      expect(colorOf(tester, '1'), const Color(0xFFB5CEA8));

      await tester.enterText(find.byType(EditableText), 'const x = "s";');
      await tester.pump();
      expect(colorOf(tester, 'const'), const Color(0xFF569CD6));
      expect(colorOf(tester, '"s"'), const Color(0xFFCE9178));
      final editable =
          tester.state<EditableTextState>(find.byType(EditableText));
      expect(editable.renderEditable.text!.toPlainText(), 'const x = "s";');
    });

    testWidgets('text being composed keeps its underline', (tester) async {
      await show(tester, {'code': '', 'language': 'dart'});
      await tester.showKeyboard(find.byType(EditableText));
      tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: 'return x',
        selection: TextSelection.collapsed(offset: 8),
        composing: TextRange(start: 3, end: 8),
      ));
      await tester.pump();
      final underlined = StringBuffer();
      tester
          .state<EditableTextState>(find.byType(EditableText))
          .renderEditable
          .text!
          .visitChildren((span) {
        if (span is TextSpan &&
            span.style?.decoration == TextDecoration.underline) {
          underlined.write(span.text);
        }
        return true;
      });
      expect('$underlined', 'urn x');
    });

    testWidgets('plaintext and an unknown language are not coloured',
        (tester) async {
      for (final language in ['plaintext', 'cobol']) {
        await show(tester, {'code': 'return 1;', 'language': language});
        expect(colorOf(tester, 'return'), isNull);
        expect(find.text('return 1;'), findsOneWidget);
      }
    });

    testWidgets('an unknown bound theme is vsLight from 1.5', (tester) async {
      const editor = {'code': 'x', 'theme': '{{theme}}'};
      await show(tester, editor);
      expect(background(tester), const Color(0xFFFFFFFF));
      await show(tester, editor, version: '1.4');
      expect(background(tester), const Color(0xFF1E1E1E));
    });

    testWidgets('an unknown literal opens the document', (tester) async {
      await show(tester, {'code': 'x', 'theme': 'neon', 'language': 'cobol'});
      expect(tester.takeException(), isNull);
      expect(background(tester), const Color(0xFFFFFFFF));
    });

    testWidgets('copy takes what the editor holds', (tester) async {
      final clipboard = _Clipboard();
      await show(tester, {'code': 'before', 'copyable': true},
          parts: RuntimeCapabilities(clipboard: clipboard));
      await tester.enterText(find.byType(EditableText), 'after');
      await tester.tap(find.byIcon(Icons.copy));
      await tester.pump();
      expect(clipboard.held, 'after');
    });
  });
}
