import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// Everything that takes a tap is at least 48×48 to the touch (13 §13.6).
void main() {
  const tap = {
    'type': 'state',
    'action': 'increment',
    'binding': 'n',
  };
  const options = [
    {'value': 'a', 'label': 'A'},
    {'value': 'b', 'label': 'B'},
  ];
  final cases = <String, Map<String, dynamic>>{
    'button': {'type': 'button', 'label': 'x', 'onTap': tap},
    'small button': {
      'type': 'button', 'label': 'x', 'size': 'small', 'onTap': tap, //
    },
    'iconButton': {
      'type': 'iconButton', 'icon': 'add', 'size': 16, 'onTap': tap, //
    },
    'checkbox': {'type': 'checkbox', 'binding': 'c'},
    'radio': {'type': 'radio', 'value': 'a', 'groupValue': 'b', 'onChange': tap},
    'toggle': {'type': 'toggle', 'binding': 'c'},
    'listItem': {'type': 'listItem', 'title': 'x', 'dense': true, 'onTap': tap},
    'chip': {'type': 'chip', 'label': 'x', 'onTap': tap},
    'link': {'type': 'link', 'label': 'x', 'onTap': tap},
    'box': {
      'type': 'box', 'width': 20, 'height': 20, 'onTap': tap, //
    },
    'icon with click': {'type': 'icon', 'icon': 'add', 'click': tap},
    'inkWell': {
      'type': 'inkWell',
      'onTap': tap,
      'child': {'type': 'text', 'text': 'x'},
    },
    'gestureDetector': {
      'type': 'gestureDetector',
      'onTap': tap,
      'child': {'type': 'text', 'text': 'x'},
    },
    'popupMenuButton': {
      'type': 'popupMenuButton', 'icon': 'menu', 'items': options, //
    },
    'tabBar': {
      'type': 'tabBar',
      'tabs': [
        {'label': 'One'},
        {'label': 'Two'},
      ],
    },
    'checkboxGroup': {
      'type': 'checkboxGroup', 'binding': 'l', 'options': options, //
    },
    'radioGroup': {'type': 'radioGroup', 'binding': 's', 'options': options},
    'segmentedControl': {
      'type': 'segmentedControl', 'binding': 's', 'options': options, //
    },
    'select': {'type': 'select', 'binding': 's', 'options': options},
    'rating': {'type': 'rating', 'binding': 'r'},
    'numberStepper': {'type': 'numberStepper', 'binding': 'r'},
    'pagination': {'type': 'pagination', 'total': 50, 'binding': 'r'},
    'breadcrumb': {
      'type': 'breadcrumb',
      'items': [
        {'label': 'Home', 'onTap': tap},
        {'label': 'Here'},
      ],
    },
    'accordion': {
      'type': 'accordion',
      'panels': [
        {
          'title': 'T',
          'content': {'type': 'text', 'text': 'x'},
        },
      ],
    },
    'fileExplorer': {
      'type': 'fileExplorer',
      'height': 300,
      'items': [
        {'name': 'a.txt', 'type': 'file'},
      ],
    },
    'calendar week': {'type': 'calendar', 'height': 500, 'view': 'week'},
    'kanban': {
      'type': 'kanban',
      'height': 300,
      'columns': [
        {
          'key': 'c',
          'title': 'C',
          'items': [
            {'id': 'i', 'title': 'I'},
          ],
        },
      ],
      'itemTemplate': {'type': 'text', 'text': '{{item.title}}'},
      'onCardClick': tap,
    },
    'menu': {'type': 'menu', 'items': [{'label': 'x', 'onTap': tap}]},
    'bottomNavigation': {
      'type': 'bottomNavigation',
      'items': [
        {'label': 'One', 'icon': 'home'},
        {'label': 'Two', 'icon': 'add'},
      ],
    },
    'stepper': {
      'type': 'stepper',
      'steps': [
        {'title': 'T', 'content': {'type': 'text', 'text': 'x'}},
        {'title': 'U', 'content': {'type': 'text', 'text': 'x'}},
      ],
    },
    'colorPicker': {'type': 'colorPicker', 'binding': 's'},
    'dateField': {'type': 'dateField', 'binding': 's'},
    'timeField': {'type': 'timeField', 'binding': 's'},
    'multiSelect': {'type': 'multiSelect', 'binding': 'l', 'options': options},
    'combobox': {'type': 'combobox', 'binding': 's', 'options': options},
    'fileInput': {'type': 'fileInput', 'binding': 's'},
    'calendar': {'type': 'calendar', 'height': 420},
    'tree': {
      'type': 'tree',
      'data': [
        {'id': 'a', 'label': 'A', 'children': [{'id': 'b', 'label': 'B'}]},
      ],
    },
    'banner': {
      'type': 'banner',
      'message': 'm',
      'actions': [
        {'label': 'ok', 'onTap': tap},
      ],
    },
    'dataTable': {
      'type': 'dataTable',
      'columns': [
        {'key': 'a', 'label': 'A', 'sortable': true},
      ],
      'rows': [
        {'a': 1},
      ],
      'onRowTap': tap,
    },
  };

  Future<MCPUIRuntime> show(WidgetTester tester, Map<String, dynamic> content,
      String version) async {
    final runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    await runtime.initialize({
      'type': 'page',
      'version': version,
      'state': {
        'initial': {'n': 0, 'c': false, 'r': 2, 'l': <dynamic>[]}
      },
      'content': {
        'type': 'scrollView',
        'child': {
          'type': 'linear',
          'direction': 'vertical',
          'alignment': 'start',
          'children': [content],
        },
      },
    });
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    return runtime;
  }

  for (final MapEntry(key: name, value: content) in cases.entries) {
    testWidgets(name, (tester) async {
      final handle = tester.ensureSemantics();
      await show(tester, content, '1.5');
      expect(tester.takeException(), isNull);
      final small = <String>[];
      void visit(SemanticsNode node, Matrix4 to) {
        final at = to.multiplied(node.transform ?? Matrix4.identity());
        final data = node.getSemanticsData();
        final size = MatrixUtils.transformRect(at, node.rect).size;
        if (data.hasAction(SemanticsAction.tap) &&
            (size.width < 47.9 || size.height < 47.9)) {
          small.add('${data.label} $size');
        }
        // A node that merges what is under it is one target.
        if (node.mergeAllDescendantsIntoThisNode) return;
        node.visitChildren((child) {
          visit(child, at);
          return true;
        });
      }

      // In logical pixels: the root's own scale is left out.
      final root = tester.binding.renderViews.first.owner!.semanticsOwner!
          .rootSemanticsNode!;
      root.visitChildren((child) {
        visit(
            child,
            Matrix4.diagonal3Values(1 / tester.view.devicePixelRatio,
                1 / tester.view.devicePixelRatio, 1));
        return true;
      });
      expect(small, isEmpty);
      handle.dispose();
    });
  }

  testWidgets('two targets in a low row stay two', (tester) async {
    final handle = tester.ensureSemantics();
    await show(
        tester,
        {
          'type': 'box',
          'height': 30,
          'onTap': tap,
          'child': {
            'type': 'linear',
            'direction': 'horizontal',
            'children': [
              {'type': 'button', 'label': 'one', 'onTap': tap},
              {'type': 'button', 'label': 'two', 'onTap': tap},
            ],
          },
        },
        '1.5');
    for (final label in ['one', 'two']) {
      expect(tester.getSemantics(find.text(label)),
          isSemantics(label: label, hasTapAction: true));
    }
    handle.dispose();
  });

  testWidgets('a touch beside a small one counts from 1.5 on', (tester) async {
    for (final (version, taps, side) in [('1.5', 1, 48.0), ('1.4', 0, 20.0)]) {
      final runtime = await show(tester, {
        'type': 'box',
        'child': {'type': 'box', 'width': 20, 'height': 20, 'onTap': tap},
      }, version);
      await tester.tapAt(const Offset(40, 40));
      await tester.pumpAndSettle();
      expect(runtime.stateManager.get<Object?>('n'), taps, reason: '$side');
    }
  });
}
