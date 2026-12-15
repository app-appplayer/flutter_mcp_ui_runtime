// `theme.fonts` (spec 05 §5.17): a theme registers font files under a family
// name, and text that names the family draws with them — its files loaded,
// its fallbacks after it, its variable axes set from the weight.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/assets/asset_resolver.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/i18n/i18n_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/default_widgets.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/font_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';

/// A real font file the Flutter SDK ships, so loading is exercised for real.
Uint8List fontBytes() {
  final root = Platform.environment['FLUTTER_ROOT'] ??
      File(Platform.resolvedExecutable).parent.parent.parent.parent.parent.path;
  final file = File(
      '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  return file.readAsBytesSync();
}

String dataUri(Uint8List bytes) =>
    'data:font/otf;base64,${base64Encode(bytes)}';

void main() {
  late String fontUri;

  setUpAll(() {
    fontUri = dataUri(fontBytes());
  });

  setUp(() => FontRegistry.instance.reset());

  group('declaration', () {
    test('a declared family maps to its engine name, fallbacks and axes', () {
      final theme = ThemeManager.scoped()
        ..setTheme({
          'fonts': {
            'Brand': {
              'weights': {'400': fontUri},
              'variableAxes': [
                {'tag': 'wght', 'min': 100, 'max': 700, 'default': 400},
                {'tag': 'opsz', 'min': 14, 'max': 32, 'default': 16},
              ],
              'fallbacks': ['NotoSansKR'],
            },
          },
        });

      final style = theme.applyFonts(
        const TextStyle(fontFamily: 'Brand', fontWeight: FontWeight.w900),
      )!;

      expect(style.fontFamily, startsWith('Brand#'));
      expect(style.fontFamilyFallback, ['NotoSansKR']);
      // wght follows the weight, clamped to the axis; opsz takes its default.
      expect(style.fontVariations, const [
        FontVariation('wght', 700),
        FontVariation('opsz', 16),
      ]);
    });

    test('a family no layer declares is left as written', () {
      final theme = ThemeManager.scoped()..setTheme({'fonts': {}});
      const style = TextStyle(fontFamily: 'Roboto');
      expect(theme.applyFonts(style), same(style));
      expect(theme.applyFonts(null), isNull);
    });

    test('same name with different files never shares an engine family', () {
      final a = ThemeManager.scoped()
        ..setTheme({
          'fonts': {
            'Brand': {
              'weights': {'400': 'bundle://fonts/a.ttf'},
            },
          },
        });
      final b = ThemeManager.scoped()
        ..setTheme({
          'fonts': {
            'Brand': {
              'weights': {'400': 'bundle://fonts/b.ttf'},
            },
          },
        });
      expect(a.fontFor('Brand')!.engineFamily,
          isNot(b.fontFor('Brand')!.engineFamily));
      // The same files are one family.
      final c = ThemeManager.scoped()
        ..setTheme({
          'fonts': {
            'Brand': {
              'weights': {'400': 'bundle://fonts/a.ttf'},
            },
          },
        });
      expect(
          c.fontFor('Brand')!.engineFamily, a.fontFor('Brand')!.engineFamily);
    });

    test('a declaration without files keeps its name and loads nothing', () {
      final theme = ThemeManager.scoped()
        ..setTheme({
          'fonts': {
            'Inter': {
              'variableAxes': [
                {'tag': 'wght', 'min': 100, 'max': 900},
              ],
            },
          },
        });
      final style = theme.applyFonts(const TextStyle(fontFamily: 'Inter'))!;
      expect(style.fontFamily, 'Inter');
      expect(style.fontVariations, const [FontVariation('wght', 400)]);
      expect(FontRegistry.instance.isRequested('Inter'), isFalse);
    });

    test('an embedded layer declares its own, else reads the layer above', () {
      final top = ThemeManager.scoped()
        ..setTheme({
          'fonts': {
            'Brand': {
              'weights': {'400': 'bundle://top.ttf'},
            },
            'Mono': {
              'weights': {'400': 'bundle://mono.ttf'},
            },
          },
        });
      final embedded = ThemeManager.embedded(
        parent: top,
        theme: {
          'fonts': {
            'Brand': {
              'weights': {'400': 'bundle://own.ttf'},
            },
          },
        },
      );
      expect(embedded.fontFor('Brand')!.engineFamily,
          isNot(top.fontFor('Brand')!.engineFamily));
      expect(embedded.fontFor('Mono')!.engineFamily,
          top.fontFor('Mono')!.engineFamily);

      // A page the embedded application moves to brings its own fonts.
      embedded.setLayerTheme({
        'fonts': {
          'Mono': {
            'weights': {'400': 'bundle://page.ttf'},
          },
        },
      });
      expect(embedded.fontFor('Mono')!.engineFamily,
          isNot(top.fontFor('Mono')!.engineFamily));
      expect(embedded.fontFor('Brand')!.engineFamily,
          top.fontFor('Brand')!.engineFamily);
    });

    test('typography roles draw with the declared family', () {
      final theme = ThemeManager.scoped()
        ..setTheme({
          'typography': {
            'bodyLarge': {'fontFamily': 'Brand', 'fontSize': 16},
          },
          'fonts': {
            'Brand': {
              'weights': {'400': fontUri},
            },
          },
        });
      final engine = theme.fontFor('Brand')!.engineFamily;
      expect(theme.getTextStyleValue('bodyLarge')!.fontFamily, engine);
      expect(theme.toFlutterTheme().textTheme.bodyLarge!.fontFamily, engine);
    });
  });

  group('loading', () {
    test('a declared file loads once through the asset resolver', () async {
      var reads = 0;
      final resolver = AssetResolver(bundleReader: (path) async {
        reads++;
        return path == 'fonts/brand.otf' ? fontBytes() : null;
      });
      final theme = ThemeManager.scoped()
        ..fontAssetSource = (() => resolver)
        ..setTheme({
          'fonts': {
            'Brand': {
              'weights': {'400': 'bundle://fonts/brand.otf'},
            },
          },
        });
      final font = theme.fontFor('Brand')!;

      theme.applyFonts(const TextStyle(fontFamily: 'Brand'));
      theme.applyFonts(const TextStyle(fontFamily: 'Brand'));
      expect(FontRegistry.instance.isRequested(font.engineFamily), isTrue);
      expect(await FontRegistry.instance.ensureLoaded(font, resolver), isTrue);
      expect(reads, 1);
    });

    test('an embedded layer reads files through the layer above', () async {
      var reads = 0;
      final top = ThemeManager.scoped()
        ..fontAssetSource = (() => AssetResolver(bundleReader: (path) async {
              reads++;
              return fontBytes();
            }));
      final embedded = ThemeManager.embedded(parent: top, theme: {
        'fonts': {
          'Own': {
            'weights': {'400': 'bundle://own.otf'},
          },
        },
      });
      embedded.applyFonts(const TextStyle(fontFamily: 'Own'));
      final font = embedded.fontFor('Own')!;
      expect(
        await FontRegistry.instance.ensureLoaded(font, AssetResolver.builtin),
        isTrue,
      );
      expect(reads, 1);
    });

    test('an unreadable file leaves the family on its fallbacks', () async {
      final theme = ThemeManager.scoped()
        ..setTheme({
          'fonts': {
            'Gone': {
              'weights': {'400': 'bundle://fonts/missing.ttf'},
            },
          },
        });
      final font = theme.fontFor('Gone')!;
      // No bundle reader is wired: the file cannot be read.
      expect(
        await FontRegistry.instance.ensureLoaded(font, AssetResolver.builtin),
        isFalse,
      );
    });

    test('an http file is fetched over the network', () async {
      final asked = <Uri>[];
      final previous = FontRegistry.networkReader;
      FontRegistry.networkReader = (uri) async {
        asked.add(uri);
        return fontBytes();
      };
      addTearDown(() => FontRegistry.networkReader = previous);
      final theme = ThemeManager.scoped()
        ..setTheme({
          'fonts': {
            'Web': {
              'weights': {'400': 'https://fonts.example/web.otf'},
            },
          },
        });
      final font = theme.fontFor('Web')!;
      expect(
        await FontRegistry.instance.ensureLoaded(font, AssetResolver.builtin),
        isTrue,
      );
      expect(asked, [Uri.parse('https://fonts.example/web.otf')]);
    });
  });

  group('text widget', () {
    late Renderer renderer;

    setUp(() {
      final registry = WidgetRegistry();
      DefaultWidgets.registerAll(registry);
      renderer = Renderer(
        widgetRegistry: registry,
        stateManager: StateManager(),
        bindingEngine: BindingEngine(),
        actionHandler: ActionHandler(),
      )
        ..themeManager = (ThemeManager.scoped()
          ..setTheme({
            'mode': 'light',
            'fonts': {
              'Brand': {
                'weights': {'400': fontUri},
                'fallbacks': ['NotoSansKR'],
              },
            },
          }))
        ..i18nManager = I18nManager.scoped();
    });

    Future<TextStyle> styleOf(
        WidgetTester tester, Map<String, dynamic> text) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) =>
                  renderer.renderWidget(text, renderer.createRootContext(ctx)),
            ),
          ),
        ),
      );
      await tester.pump();
      final widget = tester.widget<Text>(find.text('Hello'));
      // Let the declared file finish loading; the engine then relayouts text.
      await tester.runAsync(() async {
        final font = renderer.themeManager.fontFor('Brand')!;
        await FontRegistry.instance.ensureLoaded(font, AssetResolver.builtin);
      });
      await tester.pumpAndSettle();
      return widget.style!;
    }

    testWidgets('style.fontFamily draws with the declared files',
        (tester) async {
      final style = await styleOf(tester, {
        'type': 'text',
        'content': 'Hello',
        'style': {'fontFamily': 'Brand'},
      });
      final engine = renderer.themeManager.fontFor('Brand')!.engineFamily;
      expect(style.fontFamily, engine);
      expect(style.fontFamilyFallback, ['NotoSansKR']);
      expect(FontRegistry.instance.isRequested(engine), isTrue);
    });

    testWidgets('a fontFamily list is the family and its fallback chain',
        (tester) async {
      final style = await styleOf(tester, {
        'type': 'text',
        'content': 'Hello',
        'style': {
          'fontFamily': ['Brand', 'serif'],
        },
      });
      expect(style.fontFamily,
          renderer.themeManager.fontFor('Brand')!.engineFamily);
      expect(style.fontFamilyFallback, ['serif', 'NotoSansKR']);
    });

    testWidgets('an undeclared family is drawn as written', (tester) async {
      final style = await styleOf(tester, {
        'type': 'text',
        'content': 'Hello',
        'style': {'fontFamily': 'Courier'},
      });
      expect(style.fontFamily, 'Courier');
    });
  });
}
