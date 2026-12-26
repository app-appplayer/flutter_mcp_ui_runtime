import 'package:flutter/cupertino.dart' show DefaultCupertinoLocalizations;
import 'package:flutter/material.dart';

/// Carries what the host's application gives the toolkit's own controls — the
/// name of a back button, a date chooser, the menu of a text selection — into
/// an application the runtime builds under it, which would otherwise start
/// over in English (12 §12.11).
class HostLocalizations extends StatelessWidget {
  const HostLocalizations({
    super.key,
    required this.host,
    required this.locale,
    required this.child,
  });

  /// Where the runtime stands in the host's tree.
  final BuildContext host;

  /// The language of the document; null follows the host's own.
  final Locale? locale;
  final Widget child;

  static bool _speaks(
          List<LocalizationsDelegate<dynamic>> delegates, Locale locale) =>
      delegates.any((it) =>
          it.type == MaterialLocalizations && it.isSupported(locale));

  @override
  Widget build(BuildContext context) {
    if (!host.mounted) return child;
    final own = Localizations.maybeLocaleOf(host);
    final given = host.findAncestorWidgetOfExactType<Localizations>();
    if (own == null || given == null) return child;
    final wanted = locale;
    // A language the host has no such text in stays the host's.
    final used =
        wanted != null && _speaks(given.delegates, wanted) ? wanted : own;
    return Localizations(
      locale: used,
      delegates: [
        ...given.delegates,
        // Where the host gave one kind of text and not the other, a control
        // that needs the other still draws.
        const _AnyLanguage(DefaultMaterialLocalizations.delegate),
        const _AnyLanguage(DefaultCupertinoLocalizations.delegate),
        const _AnyLanguage(DefaultWidgetsLocalizations.delegate),
      ],
      child: child,
    );
  }
}

/// The toolkit's built-in text, whatever the language.
class _AnyLanguage<T> extends LocalizationsDelegate<T> {
  const _AnyLanguage(this.own);

  final LocalizationsDelegate<T> own;

  @override
  Type get type => own.type;

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<T> load(Locale locale) => own.load(const Locale('en'));

  @override
  bool shouldReload(_AnyLanguage<T> old) => false;
}
