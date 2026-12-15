// Language over the layer chain (spec 06 §6.11.5, 12 §12.10).
//
// The active locale and each key are items: own first, else the layer above,
// enforcing layers before both. The active locale is tried in every layer
// before any layer's default locale.

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/src/i18n/i18n_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';

Future<I18nManager> top(Map<String, dynamic> i18n,
    {List<String> preferred = const []}) async {
  final m = I18nManager.scoped();
  await m.loadDefinition(i18n, preferredLocales: preferred);
  return m;
}

I18nManager below(
  I18nManager parent, [
  Map<String, dynamic>? i18n,
  bool embedderFirst = false,
  StateManager? state,
]) =>
    I18nManager.embedded(
      parent: parent,
      i18n: i18n,
      embedderFirst: embedderFirst,
      stateManager: state,
    );

void main() {
  test('an embedded document reads its own table — no more "!!key"', () async {
    final app = await top({
      'defaultLocale': 'en',
      'text': {
        'en': {'title': 'Home'},
      },
    });
    final board = below(app, {
      'defaultLocale': 'en',
      'text': {
        'en': {'indoorAir': 'Indoor air'},
        'ko': {'indoorAir': '실내 공기'},
      },
    });

    expect(app.translate('indoorAir'), '!!indoorAir');
    expect(board.translate('indoorAir'), 'Indoor air');
    // A key it does not carry comes from the layer above.
    expect(board.translate('title'), 'Home');
  });

  test('the active locale comes from above, in the layer\'s own spelling',
      () async {
    final app = await top({
      'defaultLocale': 'en',
      'locales': ['en', 'ko'],
    }, preferred: [
      'ko'
    ]);
    final board = below(app, {
      'defaultLocale': 'en-US',
      'text': {
        'en-US': {'lvGood': 'Good'},
        'ko-KR': {'lvGood': '좋음'},
      },
    });

    expect(app.currentLocale, 'ko');
    expect(board.currentLocale, 'ko-KR');
    expect(board.translate('lvGood'), '좋음');

    app.setLocale('en');
    expect(board.currentLocale, 'en-US');
    expect(board.translate('lvGood'), 'Good');
  });

  test('the right language from another layer beats the own default language',
      () async {
    final app = await top({
      'defaultLocale': 'en',
      'text': {
        'ko': {'ok': '확인'},
      },
    }, preferred: [
      'ko'
    ]);
    final tile = below(app, {
      'defaultLocale': 'en',
      'text': {
        'en': {'ok': 'OK'},
      },
    });

    expect(tile.translate('ok'), '확인');
  });

  test('a document\'s own i18n.locale comes before the layer above', () async {
    final app = await top({
      'defaultLocale': 'en',
      'locales': ['en', 'ko'],
    }, preferred: [
      'ko'
    ]);
    final tile = below(app, {
      'defaultLocale': 'en',
      'locale': 'ja',
      'text': {
        'ja': {'hello': 'こんにちは'},
        'ko': {'hello': '안녕하세요'},
      },
    });

    expect(tile.currentLocale, 'ja');
    expect(tile.translate('hello'), 'こんにちは');
  });

  test('i18n.locale bound to state is the document\'s settings screen',
      () async {
    final state = StateManager()..set('language', 'ko');
    final app = I18nManager.scoped()..setStateManager(state);
    await app.loadDefinition({
      'defaultLocale': 'en',
      'locale': '{{app.language}}',
      'text': {
        'en': {'hi': 'Hi'},
        'ko': {'hi': '안녕'},
      },
    }, preferredLocales: [
      'en'
    ]);

    expect(app.translate('hi'), '안녕');
    state.set('language', 'en');
    expect(app.translate('hi'), 'Hi');
    // No value yet is no choice: the host's language.
    state.set('language', '');
    app.setLocale('ko');
    expect(app.currentLocale, 'ko');
  });

  test('view "inherit": the embedder\'s text and locale first', () async {
    final app = await top({
      'defaultLocale': 'en',
      'locale': 'en',
      'text': {
        'en': {'title': 'Air'},
      },
    });
    final tile = below(
        app,
        {
          'defaultLocale': 'en',
          'locale': 'ko',
          'text': {
            'ko': {'title': '공기', 'only': '타일'},
            'en': {'title': 'Tile', 'only': 'Tile only'},
          },
        },
        true);

    expect(tile.currentLocale, 'en');
    expect(tile.translate('title'), 'Air');
    expect(tile.translate('only'), 'Tile only');
  });

  test('i18n.enforce reaches every layer below; the higher of two wins',
      () async {
    final app = await top({
      'defaultLocale': 'en',
      'locale': 'en',
      'enforce': true,
    });
    final board = below(app, {
      'defaultLocale': 'en',
      'locale': 'ja',
      'enforce': true,
    });
    final page = below(board, {
      'defaultLocale': 'en',
      'locale': 'ko',
    });

    expect(board.currentLocale, 'en');
    expect(page.currentLocale, 'en');
  });

  test('an enforced host locale comes before every document\'s choice',
      () async {
    final app = await top({
      'defaultLocale': 'en',
      'locale': 'en',
      'locales': ['en', 'ko'],
    });
    final tile = below(app, {'defaultLocale': 'en', 'locale': 'ja'});
    app.setLocale('ko');

    expect(app.currentLocale, 'en');
    expect(tile.currentLocale, 'ja');

    app.enforceHostLocale(true);
    expect(app.currentLocale, 'ko');
    expect(tile.currentLocale, 'ko');
  });

  test('formats and plurals resolve in the layer that carries the key',
      () async {
    final app = await top({'defaultLocale': 'en'});
    final tile = below(app, {
      'defaultLocale': 'en',
      'pluralization': {
        'en': {
          'items': {'one': '{count} item', 'other': '{count} items'},
        },
      },
      'numberFormat': {
        'en': {
          'pct': {'style': 'percent'},
        },
      },
    });

    expect(tile.resolveBinding('items', named: {'count': 2}), '2 items');
    expect(tile.resolveBinding('pct', positional: [0.5]), '50%');
  });

  test('a change above tells the layer below; detach stops it', () async {
    final app = await top({'defaultLocale': 'en'});
    final tile = below(app);
    var told = 0;
    tile.addListener(() => told++);

    app.setLocale('ko');
    expect(told, 1);
    tile.detach();
    app.setLocale('en');
    expect(told, 1);
  });
}
