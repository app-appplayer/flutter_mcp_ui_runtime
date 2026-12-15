// Entry behaviour of `numberField` and `otpInput` under typing and external
// change (DDD core-widgets §6.8, §6.22), with a calibration screen's fields:
//
// - numberField rebuilt its text controller from the bound value on every
//   build: `-` emptied the field, `3` turned into `3.0` while typing, and a
//   field with no decimal places showed `200.0`.
// - otpInput never took a bound value after its first build, and ran
//   `onComplete` again for every key pressed on a full code.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';

void main() {
  final live = <MCPUIRuntime>[];
  tearDown(() {
    for (final r in live) {
      r.destroy();
    }
    live.clear();
  });

  Future<MCPUIRuntime> pump(WidgetTester tester, Map<String, dynamic> content,
      Map<String, dynamic> initial) async {
    final runtime = MCPUIRuntime();
    live.add(runtime);
    await runtime.initialize({
      'type': 'page',
      'state': {'initial': initial},
      'content': content,
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SizedBox(width: 600, child: runtime.buildUI())),
    ));
    await tester.pump();
    return runtime;
  }

  TextEditingController cell(WidgetTester tester, int i) =>
      tester.widget<TextField>(find.byType(TextField).at(i)).controller!;

  group('numberField', () {
    const co2 = {
      'type': 'numberField',
      'binding': 'co2',
      'min': -500,
      'max': 500,
      'step': 10,
      'decimalPlaces': 0,
      'suffix': 'ppm',
    };
    const temp = {
      'type': 'numberField',
      'binding': 'temp',
      'min': -15,
      'max': 15,
      'step': 0.1,
      'decimalPlaces': 1,
      'suffix': '°C',
    };

    testWidgets('"-" stays while typing and leaves the binding alone',
        (tester) async {
      final r = await pump(tester, temp, {'temp': 2.0});
      await tester.enterText(find.byType(TextField), '-');
      await tester.pump();
      expect(cell(tester, 0).text, '-');
      expect(r.stateManager.get('temp'), 2.0);

      await tester.enterText(find.byType(TextField), '-3');
      await tester.pump();
      expect(cell(tester, 0).text, '-3');
      expect(r.stateManager.get('temp'), -3.0);
    });

    testWidgets('"3" stays "3" while focused and shows "3.0" after leaving',
        (tester) async {
      final r = await pump(tester, temp, {});
      await tester.enterText(find.byType(TextField), '3');
      await tester.pump();
      expect(cell(tester, 0).text, '3');
      expect(r.stateManager.get('temp'), 3.0);

      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      expect(cell(tester, 0).text, '3.0');
    });

    testWidgets('a field left on "-" falls back to the bound value',
        (tester) async {
      await pump(tester, temp, {'temp': 2.0});
      await tester.enterText(find.byType(TextField), '-');
      await tester.pump();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      expect(cell(tester, 0).text, '2.0');
    });

    testWidgets('no decimal places shows an integer for a double value',
        (tester) async {
      await pump(tester, co2, {'co2': 200.0});
      expect(cell(tester, 0).text, '200');
    });

    testWidgets('stepping with no decimal places writes integers',
        (tester) async {
      final r = await pump(tester, co2, {'co2': 0});
      await tester.tap(find.byIcon(Icons.remove));
      await tester.pump();
      expect(cell(tester, 0).text, '-10');
      expect(r.stateManager.get('co2'), -10);
      expect(r.stateManager.get('co2'), isA<int>());
    });

    testWidgets('stepping by 0.1 writes the rounded value', (tester) async {
      final r = await pump(tester, temp, {'temp': 0.2});
      await tester.tap(find.byIcon(Icons.add));
      await tester.pump();
      expect(cell(tester, 0).text, '0.3');
      expect(r.stateManager.get('temp'), 0.3);
    });

    testWidgets('a value changed from outside replaces typed text',
        (tester) async {
      final r = await pump(tester, temp, {'temp': 1.0});
      await tester.enterText(find.byType(TextField), '4');
      await tester.pump();
      r.stateManager.set('temp', 7.5);
      await tester.pump();
      expect(cell(tester, 0).text, '7.5');
    });

    testWidgets('clearing the field writes null', (tester) async {
      final r = await pump(tester, temp, {'temp': 1.0});
      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      expect(r.stateManager.get('temp'), isNull);
    });
  });

  group('otpInput', () {
    const otp = {
      'type': 'otpInput',
      'binding': 'pin',
      'length': 4,
      'inputType': 'numeric',
      'masked': true,
      'autofill': false,
      'onComplete': {
        'type': 'state',
        'action': 'increment',
        'binding': 'tries',
      },
    };

    Future<void> fill(WidgetTester tester, [String code = '1234']) async {
      for (var i = 0; i < code.length; i++) {
        await tester.enterText(find.byType(TextField).at(i), code[i]);
        await tester.pump();
      }
    }

    List<String> cells(WidgetTester tester) =>
        [for (var i = 0; i < 4; i++) cell(tester, i).text];

    testWidgets('onComplete runs once when the code fills', (tester) async {
      final r = await pump(tester, otp, {'pin': '', 'tries': 0});
      await fill(tester);
      expect(r.stateManager.get('pin'), '1234');
      expect(r.stateManager.get('tries'), 1);
    });

    testWidgets('keys pressed on a full code do not run onComplete again',
        (tester) async {
      final r = await pump(tester, otp, {'pin': '', 'tries': 0});
      await fill(tester);
      await tester.enterText(find.byType(TextField).at(3), '45');
      await tester.pump();
      await tester.enterText(find.byType(TextField).at(3), '56');
      await tester.pump();
      expect(r.stateManager.get('tries'), 1);
      // The key pressed takes the cell.
      expect(cells(tester), ['1', '2', '3', '6']);
      expect(r.stateManager.get('pin'), '1236');
    });

    testWidgets('a cleared binding clears the cells, and a new code completes',
        (tester) async {
      final r = await pump(tester, otp, {'pin': '', 'tries': 0});
      await fill(tester);
      r.stateManager.set('pin', '');
      await tester.pump();
      expect(cells(tester), ['', '', '', '']);

      await fill(tester, '5678');
      expect(r.stateManager.get('pin'), '5678');
      expect(r.stateManager.get('tries'), 2);
    });

    testWidgets('backspace on the full last cell clears it', (tester) async {
      final r = await pump(tester, otp, {'pin': '', 'tries': 0});
      await fill(tester);
      await tester.enterText(find.byType(TextField).at(3), '45');
      await tester.pump();
      expect(
          cell(tester, 3).selection, const TextSelection.collapsed(offset: 1));
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(cells(tester), ['1', '2', '3', '']);
      expect(r.stateManager.get('pin'), '123');
    });

    testWidgets('a pasted code still spreads across the cells', (tester) async {
      final r = await pump(tester, otp, {'pin': '', 'tries': 0});
      await tester.enterText(find.byType(TextField).at(0), '9876');
      await tester.pump();
      expect(cells(tester), ['9', '8', '7', '6']);
      expect(r.stateManager.get('tries'), 1);
    });
  });
}
