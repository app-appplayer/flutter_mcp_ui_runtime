import 'package:flutter/cupertino.dart'
    show CupertinoLocalizations, DefaultCupertinoLocalizations;
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

class _Material extends DefaultMaterialLocalizations {
  const _Material(this.language);
  final String language;
  @override
  String get backButtonTooltip => 'back-$language';
  @override
  String get openAppDrawerTooltip => 'drawer-$language';
  @override
  String get datePickerHelpText => 'date-$language';
}

class _Widgets extends DefaultWidgetsLocalizations {
  const _Widgets(this.textDirection);
  @override
  final TextDirection textDirection;
}

class _Texts extends LocalizationsDelegate<MaterialLocalizations> {
  const _Texts();
  @override
  bool isSupported(Locale locale) =>
      const {'ko', 'ja', 'ar'}.contains(locale.languageCode);
  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      SynchronousFuture(_Material(locale.languageCode));
  @override
  bool shouldReload(_Texts old) => false;
}

class _Cupertino extends LocalizationsDelegate<CupertinoLocalizations> {
  const _Cupertino();
  @override
  bool isSupported(Locale locale) => true;
  @override
  Future<CupertinoLocalizations> load(Locale locale) =>
      DefaultCupertinoLocalizations.load(locale);
  @override
  bool shouldReload(_Cupertino old) => false;
}

class _Directions extends LocalizationsDelegate<WidgetsLocalizations> {
  const _Directions();
  @override
  bool isSupported(Locale locale) => true;
  @override
  Future<WidgetsLocalizations> load(Locale locale) =>
      SynchronousFuture(_Widgets(locale.languageCode == 'ar'
          ? TextDirection.rtl
          : TextDirection.ltr));
  @override
  bool shouldReload(_Directions old) => false;
}

/// The toolkit's own text is the host's (12 §12.11).
void main() {
  Future<MCPUIRuntime> show(WidgetTester tester,
      {String host = 'ko',
      bool gives = true,
      bool drawer = false,
      Map<String, dynamic>? i18n}) async {
    final runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    await runtime.initialize({
      'type': 'application',
      'title': 'a',
      'version': '1.5',
      'initialRoute': '/',
      if (i18n != null) 'i18n': i18n,
      if (drawer)
        'navigation': {
          'type': 'drawer',
          'items': [
            {'title': 'Home', 'route': '/'},
            {'title': 'Next', 'route': '/next'},
          ],
        },
      'routes': {'/': 'ui://home', '/next': 'ui://next'},
    }, pageLoader: (uri) async => {
          'type': 'page',
          'title': uri,
          'content': uri == 'ui://home'
              ? {
                  'type': 'button',
                  'label': 'go',
                  'onTap': {
                    'type': 'navigation',
                    'action': 'push',
                    'route': '/next',
                  },
                }
              : {'type': 'datePicker', 'binding': 'day', 'label': 'pick'},
        });
    await tester.pumpWidget(MaterialApp(
      locale: gives ? Locale(host) : null,
      supportedLocales: gives
          ? const [Locale('ko'), Locale('ja'), Locale('ar')]
          : const [Locale('en')],
      localizationsDelegates: gives ? const [_Texts(), _Cupertino(), _Directions()] : null,
      home: runtime.buildUI(),
    ));
    await tester.pumpAndSettle();
    return runtime;
  }

  testWidgets('a back button and a date chooser', (tester) async {
    await show(tester);
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('back-ko'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.calendar_today));
    await tester.pumpAndSettle();
    expect(find.text('date-ko'), findsOneWidget);
  });

  testWidgets('the menu of an application with a drawer', (tester) async {
    await show(tester, drawer: true);
    expect(find.byTooltip('drawer-ko'), findsOneWidget);
  });

  for (final (declared, drawn) in [('ja', 'ja'), ('fr', 'ko')]) {
    testWidgets('a document in $declared', (tester) async {
      await show(tester, drawer: true, i18n: {
        'defaultLocale': declared,
        'locale': declared,
        'translations': {
          declared: {'a': 'a'}
        },
      });
      expect(find.byTooltip('drawer-$drawn'), findsOneWidget);
    });
  }

  testWidgets('without `i18n` the direction is the host\'s', (tester) async {
    await show(tester, host: 'ar');
    expect(Directionality.of(tester.element(find.text('go'))),
        TextDirection.rtl);
  });

  testWidgets('a host that gives none', (tester) async {
    await show(tester, gives: false, drawer: true);
    expect(find.byTooltip('Open navigation menu'), findsOneWidget);
  });
}
