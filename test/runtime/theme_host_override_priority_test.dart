/// Mode precedence (spec §5.2): the document's mode — a bound one read
/// from state, else the state key `theme.mode`, else the declared literal;
/// `system` resolves against the host's brightness, else the platform's. One rule feeds the colour tokens, `flutterThemeMode` and
/// the renderer's cache key (`fingerprint`, which ends with the effective
/// mode), so the two paths can never pick different brightnesses.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode, WidgetsFlutterBinding;
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show ThemeDefinition;
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  setUp(() => ThemeManager.instance.reset());
  tearDown(() => ThemeManager.instance.reset());

  group('host brightness resolves only `system`', () {
    test('explicit dark bundle keeps dark under a light host', () {
      final tm = ThemeManager.instance;
      tm.setThemeDefinition(ThemeDefinition.defaultDark());
      tm.setThemeMode('dark');
      tm.setHostBrightness(Brightness.light);

      expect(tm.effectiveMode, 'dark');
      expect(tm.fingerprint, endsWith('|dark'));
    });

    test('explicit light bundle keeps light under a dark host', () {
      final tm = ThemeManager.instance;
      tm.setThemeMode('light');
      tm.setHostBrightness(Brightness.dark);

      expect(tm.effectiveMode, 'light');
    });

    test('system bundle follows the host both ways', () {
      final tm = ThemeManager.instance;
      tm.setThemeMode('system');
      tm.setHostBrightness(Brightness.dark);
      expect(tm.effectiveMode, 'dark');
      tm.setHostBrightness(Brightness.light);
      expect(tm.effectiveMode, 'light');
    });
  });

  group('state `theme.mode`', () {
    test('wins over the declared mode, for colours too', () {
      final tm = ThemeManager.instance;
      final state = StateManager();
      tm.setStateManager(state);
      tm.setThemeMode('light');
      tm.setHostBrightness(Brightness.light);

      state.set('theme.mode', 'dark');
      expect(tm.effectiveMode, 'dark');
      expect(tm.fingerprint, endsWith('|dark'));
    });

    test('`system` in state hands the choice back to the host', () {
      final tm = ThemeManager.instance;
      final state = StateManager();
      tm.setStateManager(state);
      tm.setThemeMode('light');
      tm.setHostBrightness(Brightness.dark);

      state.set('theme.mode', 'system');
      expect(tm.effectiveMode, 'dark');
    });
  });

  group('a declared mode bound to state (`{{app.themeMode}}`)', () {
    test('follows the state value and re-resolves when it changes', () {
      final tm = ThemeManager.instance;
      final state = StateManager()..set('themeMode', 'dark');
      tm.setStateManager(state);
      tm.setTheme({'mode': '{{app.themeMode}}'});
      tm.setHostBrightness(Brightness.light);

      expect(tm.effectiveMode, 'dark',
          reason: 'the bound value takes the declared mode\'s place');
      expect(tm.flutterThemeMode, ThemeMode.dark);

      state.set('themeMode', 'light');
      expect(tm.effectiveMode, 'light');
    });

    test('`system` or an unknown value defers to the host', () {
      final tm = ThemeManager.instance;
      final state = StateManager()..set('themeMode', 'sepia');
      tm.setStateManager(state);
      expect(() => tm.setTheme({'mode': '{{app.themeMode}}'}), returnsNormally);
      tm.setHostBrightness(Brightness.dark);
      expect(tm.effectiveMode, 'dark');

      state.set('themeMode', 'system');
      tm.setHostBrightness(Brightness.light);
      expect(tm.effectiveMode, 'light');
    });

    test('the binding wins over the state key `theme.mode`', () {
      final tm = ThemeManager.instance;
      final state = StateManager()
        ..set('themeMode', 'dark')
        ..set('theme.mode', 'light');
      tm.setStateManager(state);
      tm.setTheme({'mode': '{{app.themeMode}}'});
      expect(tm.effectiveMode, 'dark',
          reason: 'the binding names the document\'s own state');
    });

    test('a literal mode set afterwards drops the binding', () {
      final tm = ThemeManager.instance;
      final state = StateManager()..set('themeMode', 'dark');
      tm.setStateManager(state);
      tm.setTheme({'mode': '{{app.themeMode}}'});
      tm.setThemeMode('light');
      expect(tm.effectiveMode, 'light');
    });
  });

  group('notification', () {
    test('repeated identical host brightness is a no-op', () {
      final tm = ThemeManager.instance;
      tm.setHostBrightness(Brightness.dark);

      var fired = 0;
      void listener() => fired++;
      tm.addListener(listener);
      tm.setHostBrightness(Brightness.dark);
      tm.removeListener(listener);

      expect(fired, 0);
    });

    test('fingerprint changes when a `system` bundle flips with the host', () {
      final tm = ThemeManager.instance;
      tm.setThemeMode('system');
      tm.setHostBrightness(Brightness.dark);
      final before = tm.fingerprint;
      tm.setHostBrightness(Brightness.light);
      expect(tm.fingerprint, isNot(equals(before)));
    });
  });
}
