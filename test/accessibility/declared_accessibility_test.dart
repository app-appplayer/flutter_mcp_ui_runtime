import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// 13 — the `accessibility` object, its shorthand and older names, default
/// roles, focus rules, and the keys each widget answers.
void main() {
  late MCPUIRuntime runtime;

  Map<String, dynamic> set(String binding, Object? value) => {
        'type': 'state',
        'action': 'set',
        'binding': binding,
        'value': value,
      };
  Object? read(String path) => runtime.stateManager.get<Object?>(path);

  Future<void> show(WidgetTester tester, Map<String, dynamic> content,
      {Map<String, dynamic> state = const {}}) async {
    runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'page',
      'state': {'initial': state},
      'content': content,
    });
    addTearDown(runtime.destroy);
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
  }

  Map<String, dynamic> text(String content) =>
      {'type': 'text', 'content': content};
  Map<String, dynamic> column(List<Object> children) =>
      {'type': 'linear', 'direction': 'vertical', 'children': children};
  Map<String, dynamic> button(String id, [Map<String, dynamic>? spoken]) => {
        'type': 'button',
        'label': id,
        'testId': id,
        'onTap': set('tapped', id),
        if (spoken != null) 'accessibility': spoken,
      };

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  /// Which of [ids] the focus is inside.
  String? focused(Iterable<String> ids) {
    final at = FocusManager.instance.primaryFocus?.context;
    String? found;
    at?.visitAncestorElements((element) {
      final key = element.widget.key;
      if (key is ValueKey<String> && ids.contains(key.value)) {
        found = key.value;
      }
      return found == null;
    });
    return found;
  }

  group('what is spoken', () {
    testWidgets('label, hint and live from the object', (tester) async {
      final handle = tester.ensureSemantics();
      await show(tester, {
        ...text('3'),
        'accessibility': {
          'label': '{{name}}',
          'hint': 'counts up',
          'live': 'polite'
        },
      }, state: {
        'name': 'Unread'
      });
      expect(
          tester.getSemantics(find.bySemanticsLabel('Unread')),
          matchesSemantics(
              label: 'Unread', hint: 'counts up', isLiveRegion: true));
      handle.dispose();
    });

    testWidgets('the object wins over the shorthand and older names',
        (tester) async {
      final handle = tester.ensureSemantics();
      await show(
          tester,
          column([
            {
              'type': 'icon',
              'icon': 'home',
              'semanticLabel': 'short',
              'accessibility': {'label': 'object'},
            },
            {'type': 'icon', 'icon': 'home', 'aria-label': 'older'},
          ]));
      expect(find.bySemanticsLabel('object'), findsOneWidget);
      expect(find.bySemanticsLabel('short'), findsNothing);
      expect(find.bySemanticsLabel('older'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('excludeFromSemantics takes the subtree out', (tester) async {
      final handle = tester.ensureSemantics();
      await show(
          tester,
          column([
            {
              ...text('ornament'),
              'accessibility': {'excludeFromSemantics': true}
            },
            text('body'),
          ]));
      expect(find.text('ornament'), findsOneWidget);
      expect(find.bySemanticsLabel('ornament'), findsNothing);
      expect(find.bySemanticsLabel('body'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('a declared role reaches the platform tree', (tester) async {
      final handle = tester.ensureSemantics();
      await show(
          tester,
          column([
            {
              ...text('Chapter'),
              'accessibility': {'role': 'heading'}
            },
            {
              'type': 'box',
              'child': text('Saved'),
              'accessibility': {'role': 'status'}
            },
          ]));
      expect(tester.getSemantics(find.bySemanticsLabel('Chapter')),
          isSemantics(isHeader: true));
      expect(
          find.byWidgetPredicate((widget) =>
              widget is Semantics &&
              widget.properties.role == SemanticsRole.status),
          findsOneWidget);
      handle.dispose();
    });
  });

  testWidgets('default roles of the interactive widgets', (tester) async {
    final handle = tester.ensureSemantics();
    await show(
        tester,
        column([
          button('go'),
          {'type': 'checkbox', 'label': 'agree', 'binding': 'agree'},
          {'type': 'toggle', 'label': 'wifi', 'binding': 'wifi'},
          {'type': 'slider', 'binding': 'level', 'min': 0, 'max': 10},
          {'type': 'textInput', 'label': 'name', 'binding': 'name'},
        ]),
        state: {'agree': true, 'wifi': false, 'level': 5, 'name': ''});
    SemanticsNode of(Finder finder) => tester.getSemantics(finder);
    expect(of(find.bySemanticsLabel('go')), isSemantics(isButton: true));
    expect(of(find.byType(Checkbox)),
        isSemantics(hasCheckedState: true, isChecked: true));
    expect(of(find.byType(Switch)),
        isSemantics(hasToggledState: true, isToggled: false));
    expect(
        find.byWidgetPredicate((widget) => widget is Slider), findsOneWidget);
    expect(of(find.byType(EditableText)), isSemantics(isTextField: true));
    handle.dispose();
  });

  group('focus', () {
    const ids = ['a', 'b', 'c'];

    testWidgets('document order without focusOrder', (tester) async {
      await show(tester, column([for (final id in ids) button(id)]));
      final order = <String?>[];
      for (var i = 0; i < 3; i++) {
        await press(tester, LogicalKeyboardKey.tab);
        order.add(focused(ids));
      }
      expect(order, ids);
    });

    testWidgets('focusOrder comes first', (tester) async {
      await show(
          tester,
          column([
            button('a', {'focusOrder': 3}),
            button('b', {'focusOrder': 1}),
            button('c', {'focusOrder': 2}),
          ]));
      final order = <String?>[];
      for (var i = 0; i < 3; i++) {
        await press(tester, LogicalKeyboardKey.tab);
        order.add(focused(ids));
      }
      expect(order, ['b', 'c', 'a']);
    });

    testWidgets('focusable: false is passed over', (tester) async {
      await show(
          tester,
          column([
            button('a', {'focusable': false}),
            button('b'),
          ]));
      await press(tester, LogicalKeyboardKey.tab);
      expect(focused(ids), 'b');
    });

    testWidgets('initialFocus names a widget; a trap keeps Tab inside',
        (tester) async {
      await show(
          tester,
          column([
            button('a'),
            {
              ...column([button('b'), button('c')]),
              'accessibility': {'focusTrap': true, 'initialFocus': 'c'},
            },
          ]));
      expect(focused(ids), 'c');
      await press(tester, LogicalKeyboardKey.tab);
      expect(focused(ids), 'b');
      await press(tester, LogicalKeyboardKey.tab);
      expect(focused(ids), 'c');
    });

    testWidgets('restoreFocus gives the focus back', (tester) async {
      await show(
          tester,
          column([
            button('a'),
            {
              'type': 'conditional',
              'condition': '{{open}}',
              'then': {
                ...column([button('b')]),
                'accessibility': {'focusTrap': true, 'initialFocus': true},
              },
            },
          ]),
          state: {'open': false});
      await press(tester, LogicalKeyboardKey.tab);
      expect(focused(ids), 'a');
      runtime.stateManager.set('open', true);
      await tester.pumpAndSettle();
      expect(focused(ids), 'b');
      runtime.stateManager.set('open', false);
      await tester.pumpAndSettle();
      expect(focused(ids), 'a');
    });
  });

  group('keys (13 §13.4.3)', () {
    for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.space]) {
      testWidgets('${key.keyLabel} activates a button', (tester) async {
        await show(tester, button('a'));
        await press(tester, LogicalKeyboardKey.tab);
        await press(tester, key);
        expect(read('tapped'), 'a');
      });

      testWidgets('${key.keyLabel} activates an iconButton', (tester) async {
        await show(tester, {
          'type': 'iconButton',
          'icon': 'home',
          'onTap': set('tapped', 'icon'),
        });
        await press(tester, LogicalKeyboardKey.tab);
        await press(tester, key);
        expect(read('tapped'), 'icon');
      });
    }

    for (final type in ['checkbox', 'toggle']) {
      testWidgets('Space turns a $type', (tester) async {
        await show(tester, {'type': type, 'label': 'x', 'binding': 'on'},
            state: {'on': false});
        await press(tester, LogicalKeyboardKey.tab);
        await press(tester, LogicalKeyboardKey.space);
        expect(read('on'), isTrue);
      });
    }

    testWidgets('arrows move the choice of a radioGroup', (tester) async {
      await show(tester, {
        'type': 'radioGroup',
        'binding': 'pick',
        'options': [
          {'value': 'a', 'label': 'A'},
          {'value': 'b', 'label': 'B'},
        ],
      }, state: {
        'pick': 'a'
      });
      await press(tester, LogicalKeyboardKey.tab);
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(read('pick'), 'b');
      await press(tester, LogicalKeyboardKey.arrowUp);
      expect(read('pick'), 'a');
    });

    testWidgets('arrows and Enter choose in a select', (tester) async {
      await show(tester, {
        'type': 'select',
        'binding': 'pick',
        'options': [
          {'value': 'a', 'label': 'A'},
          {'value': 'b', 'label': 'B'},
        ],
      }, state: {
        'pick': 'a'
      });
      await press(tester, LogicalKeyboardKey.tab);
      await press(tester, LogicalKeyboardKey.enter);
      await press(tester, LogicalKeyboardKey.arrowDown);
      await press(tester, LogicalKeyboardKey.enter);
      expect(read('pick'), 'b');
    });

    testWidgets('arrows step a slider', (tester) async {
      await show(tester, {
        'type': 'slider',
        'binding': 'level',
        'min': 0,
        'max': 10,
        'divisions': 10,
      }, state: {
        'level': 5
      });
      await press(tester, LogicalKeyboardKey.tab);
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(read('level'), 6);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(read('level'), 5);
    });

    testWidgets('arrows step a rangeSlider', (tester) async {
      await show(tester, {
        'type': 'rangeSlider',
        'binding': 'range',
        'min': 0,
        'max': 10,
        'divisions': 10,
      }, state: {
        'range': {'start': 2, 'end': 8}
      });
      await press(tester, LogicalKeyboardKey.tab);
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect((read('range') as Map)['start'], 3);
    });

    testWidgets('arrows switch the tabs of a tabBar', (tester) async {
      await show(tester, {
        'type': 'tabBar',
        'selectedIndex': '{{tab}}',
        'tabs': [
          {'label': 'One'},
          {'label': 'Two'},
        ],
        'onChange': set('tab', '{{event.value}}'),
      }, state: {
        'tab': 0
      });
      await press(tester, LogicalKeyboardKey.tab);
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(read('tab'), 1);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(read('tab'), 0);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(read('tab'), 0);
    });

    testWidgets('the second thumb of a rangeSlider has a stop of its own',
        (tester) async {
      await show(tester, {
        'type': 'rangeSlider',
        'binding': 'range',
        'min': 0,
        'max': 10,
        'divisions': 10,
      }, state: {
        'range': {'start': 2, 'end': 8}
      });
      await press(tester, LogicalKeyboardKey.tab);
      await press(tester, LogicalKeyboardKey.tab);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(read('range'), {'start': 2.0, 'end': 7.0});
    });

    for (final type in ['list', 'grid']) {
      testWidgets('arrows move between the items of a $type', (tester) async {
        await show(tester, {
          'type': type,
          if (type == 'grid') 'columns': 1,
          'children': [button('a'), button('b')],
        });
        await press(tester, LogicalKeyboardKey.tab);
        expect(focused(['a', 'b']), 'a');
        await press(tester, LogicalKeyboardKey.arrowDown);
        expect(focused(['a', 'b']), 'b');
      });
    }

    testWidgets('Escape dismisses a dialog', (tester) async {
      await show(tester, {
        'type': 'button',
        'label': 'open',
        'onTap': {
          'type': 'dialog',
          'dialog': {'type': 'alertDialog', 'title': 'Sure?'},
        },
      });
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Sure?'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.escape);
      expect(find.text('Sure?'), findsNothing);
    });
  });
}
