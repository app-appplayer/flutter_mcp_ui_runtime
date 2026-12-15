// Theme over the layer chain (spec 06 §6.11.5, 05 §5.2.1).
//
// An embedded document is a layer of its own: its own tokens first, the layer
// above for what it does not declare, an enforcing layer above before both,
// the higher of two enforcing layers winning. A color scheme is one unit, and
// mode is an item.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';

ThemeManager top(Map<String, dynamic> theme) =>
    ThemeManager.scoped()..setTheme(theme);

ThemeManager below(
  ThemeManager parent, [
  Map<String, dynamic>? theme,
  bool embedderFirst = false,
  StateManager? state,
]) =>
    ThemeManager.embedded(
      parent: parent,
      theme: theme,
      embedderFirst: embedderFirst,
      stateManager: state,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('own first, else the layer above', () {
    test('a declared token is the layer\'s own; a missing one comes from above',
        () {
      final app = top({
        'mode': 'light',
        'spacing': {'md': 16, 'lg': 24},
      });
      final tile = below(app, {
        'spacing': {'md': 4},
      });

      expect(tile.getSpacing('md'), 4);
      expect(tile.getSpacing('lg'), 24);
      expect(app.getSpacing('md'), 16);
    });

    test('a layer without a theme resolves to exactly its embedder\'s', () {
      final app = top({
        'mode': 'light',
        'color': {'primary': '#FF112233'},
      });
      final tile = below(app);

      expect(tile.declaresOwnTheme, isFalse);
      expect(tile.getColor('primary'), app.getColor('primary'));
    });
  });

  group('a color scheme is one unit', () {
    test('a layer declaring only a seed takes no role from the layer above',
        () {
      final app = top({
        'mode': 'light',
        'color': {'primary': '#FFFF0000', 'secondary': '#FF00FF00'},
      });
      final tile = below(app, {
        'color': {'seed': '#FF0000FF'},
      });

      expect(tile.getColor('secondary'), isNot('#FF00FF00'));
      expect(tile.getColorValue('primary'), isNot(const Color(0xFFFF0000)));
    });

    test('a layer with no color keeps the whole scheme of the layer above', () {
      final app = top({
        'mode': 'light',
        'color': {'primary': '#FFFF0000', 'secondary': '#FF00FF00'},
      });
      final tile = below(app, {
        'spacing': {'md': 4},
      });

      expect(tile.getColor('primary'), '#FFFF0000');
      expect(tile.getColor('secondary'), '#FF00FF00');
    });
  });

  group('enforcing', () {
    test('view "inherit": the embedder\'s tokens first, the tile\'s fill in',
        () {
      final app = top({
        'mode': 'light',
        'spacing': {'md': 16},
      });
      final tile = below(
          app,
          {
            'spacing': {'md': 4, 'sm': 2},
          },
          true);

      expect(tile.getSpacing('md'), 16);
      expect(tile.getSpacing('sm'), 2);
    });

    test('theme.enforce reaches every layer below, not only the next', () {
      final app = top({
        'mode': 'light',
        'enforce': true,
        'spacing': {'md': 16},
      });
      final board = below(app, {
        'spacing': {'md': 8},
      });
      final page = below(board, {
        'spacing': {'md': 4},
      });

      expect(board.getSpacing('md'), 16);
      expect(page.getSpacing('md'), 16);
    });

    test(
        'of two enforcing layers the higher wins; the lower still beats '
        'the layers below it for what the higher leaves out', () {
      final app = top({
        'mode': 'light',
        'enforce': true,
        'spacing': {'md': 16},
      });
      final board = below(app, {
        'enforce': true,
        'spacing': {'md': 8, 'lg': 30},
      });
      final page = below(board, {
        'spacing': {'md': 4, 'lg': 40, 'sm': 1},
      });

      expect(page.getSpacing('md'), 16);
      expect(page.getSpacing('lg'), 30);
      expect(page.getSpacing('sm'), 1);
    });

    test('a view cannot release its subtree from an enforcing layer above', () {
      final app = top({
        'mode': 'light',
        'enforce': true,
        'spacing': {'md': 16},
      });
      // An own-first view inside the enforced subtree.
      final tile = below(app, {
        'spacing': {'md': 4},
      });

      expect(tile.getSpacing('md'), 16);
    });
  });

  group('mode is an item', () {
    test('an embedded document\'s own mode comes first', () {
      final app = top({'mode': 'light'});
      final tile = below(app, {'mode': 'dark'});

      expect(app.effectiveMode, 'light');
      expect(tile.effectiveMode, 'dark');
      expect(tile.toFlutterTheme().brightness, Brightness.dark);
    });

    test('system or none follows the layer above', () {
      final app = top({'mode': 'dark'});
      expect(below(app).effectiveMode, 'dark');
      expect(below(app, {'mode': 'system'}).effectiveMode, 'dark');
    });

    test('a mode bound to the embedded scope\'s own state', () {
      final app = top({'mode': 'light'});
      final state = StateManager()..set('scheme', 'dark');
      final tile = below(app, {'mode': '{{scheme}}'}, false, state);

      expect(tile.effectiveMode, 'dark');
      state.set('scheme', 'system');
      expect(tile.effectiveMode, 'light');
    });

    test('an enforced host brightness comes before every document\'s mode', () {
      final app = top({'mode': 'light'});
      final tile = below(app, {'mode': 'light'});
      app.setHostBrightness(Brightness.dark);

      expect(app.effectiveMode, 'light');
      expect(tile.effectiveMode, 'light');

      app.enforceHostBrightness(true);
      expect(app.effectiveMode, 'dark');
      expect(tile.effectiveMode, 'dark');
      // A later brightness update keeps the setting.
      app.setHostBrightness(Brightness.light);
      expect(app.hostBrightnessEnforced, isTrue);
    });
  });

  test('a change above reaches the layer below and tells its listeners', () {
    final app = top({
      'mode': 'light',
      'spacing': {'lg': 24},
    });
    final tile = below(app);
    var told = 0;
    tile.addListener(() => told++);

    app.setTheme({
      'mode': 'light',
      'spacing': {'lg': 48},
    });

    expect(tile.getSpacing('lg'), 48);
    expect(told, 1);

    tile.detach();
    app.setTheme({
      'mode': 'light',
      'spacing': {'lg': 12},
    });
    expect(told, 1);
  });
}
