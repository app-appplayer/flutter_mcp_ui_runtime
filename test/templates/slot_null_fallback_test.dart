import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show TemplateDefinition;
import 'package:flutter_mcp_ui_runtime/src/templates/template_registry.dart';
import 'package:flutter_test/flutter_test.dart';

/// 09 §9.4: `slots` is an object keyed by slot name, and a slot's
/// `fallback: null` renders nothing.
void main() {
  late TemplateRegistry registry;

  setUp(() => registry = TemplateRegistry());
  tearDown(() => registry.dispose());

  test('`fallback: null` on an omitted slot renders an empty box, not the node',
      () {
    registry.register(TemplateDefinition.fromJson({
      'name': 'page',
      'content': {
        'type': 'column',
        'children': [
          {'type': 'text', 'content': 'Body'},
          {'type': 'slot', 'name': 'footer', 'fallback': null},
        ],
      },
    }));

    final result = registry.resolve({'type': 'use', 'template': 'page'});
    final footer = (result!['children'] as List)[1] as Map<String, dynamic>;
    expect(footer['type'], 'sizedBox');
  });

  test('a provided slot still wins over `fallback: null`', () {
    registry.register(TemplateDefinition.fromJson({
      'name': 'page',
      'content': {
        'type': 'column',
        'children': [
          {'type': 'slot', 'name': 'footer', 'fallback': null},
        ],
      },
    }));

    final result = registry.resolve({
      'type': 'use',
      'template': 'page',
      'slots': {
        'footer': {'type': 'text', 'content': 'Hi'},
      },
    });
    final footer = (result!['children'] as List)[0] as Map<String, dynamic>;
    expect(footer['type'], 'text');
  });

  test('a template may declare `slots` as an object (spec form)', () {
    final def = TemplateDefinition.fromJson({
      'name': 'formField',
      'slots': {
        'trailing': {'required': false},
      },
      'content': {'type': 'text', 'content': 'x'},
    });
    expect(def.slots, ['trailing']);
  });

  test('a template may still declare `slots` as a list of names', () {
    final def = TemplateDefinition.fromJson({
      'name': 'formField',
      'slots': ['trailing', 'leading'],
      'content': {'type': 'text', 'content': 'x'},
    });
    expect(def.slots, ['trailing', 'leading']);
  });
}
