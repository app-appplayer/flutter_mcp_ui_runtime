import 'package:flutter_mcp_ui_runtime/src/i18n/i18n_loader.dart';
import 'package:flutter_mcp_ui_runtime/src/i18n/i18n_manager.dart';
import 'package:flutter_test/flutter_test.dart';

/// Spec 12 §12.1: `text` is a map of locale to a map of key to translated
/// string, so a key such as `nav.home` is one entry. Only nested objects used
/// to resolve.
void main() {
  late I18nManager manager;

  setUp(() {
    manager = I18nManager.instance;
    manager.clear();
    manager.setLocale('en');
    manager.setFallbackLocale('en');
  });

  test('a flat dotted key resolves', () async {
    await I18nLoader.loadFromMap({
      'en': {'nav.home': 'Home', 'common.cancel': 'Cancel'},
    });
    expect(manager.translate('nav.home'), 'Home');
    expect(manager.translate('common.cancel'), 'Cancel');
  });

  test('a nested key still resolves', () async {
    await I18nLoader.loadFromMap({
      'en': {
        'nav': {'home': 'Home'},
      },
    });
    expect(manager.translate('nav.home'), 'Home');
  });

  test('flat and nested may be mixed', () async {
    await I18nLoader.loadFromMap({
      'en': {
        'nav': {'a.b': 'Mixed'},
        'x.y': {'z': 'Deep'},
      },
    });
    expect(manager.translate('nav.a.b'), 'Mixed');
    expect(manager.translate('x.y.z'), 'Deep');
  });

  test('the default locale is used when the active one lacks a flat key',
      () async {
    await I18nLoader.loadFromMap({
      'en': {'nav.home': 'Home'},
      'ko': {'other': 'x'},
    });
    manager.setLocale('ko');
    expect(manager.translate('nav.home'), 'Home');
  });
}
