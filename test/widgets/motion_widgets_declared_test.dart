import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/capability_absent.dart';
import 'package:flutter_test/flutter_test.dart';

/// Every property `carousel`, `lightbox`, `kenBurnsImage`, `scrollAnimated`,
/// `rive` and `fileInput` declare does what the spec says of it.
const pixel =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

class _Drop implements FileDropPort {
  late void Function(List<PickedFile>) drop;
  int targets = 0;
  @override
  Widget target(BuildContext context,
      {required Widget child,
      required void Function(List<PickedFile> files) onDrop}) {
    targets++;
    drop = onDrop;
    return child;
  }
}

class _Crop implements ImageCropPort {
  final asked = <double?>[];
  @override
  Future<PickedFile?> crop(HostRequest request, PickedFile image,
      {double? aspectRatio}) async {
    asked.add(aspectRatio);
    if (image.name == 'closed.png') return null;
    return PickedFile(
        name: image.name, bytes: Uint8List(3), mimeType: 'image/png');
  }
}

/// A picker the person closes.
class _Closed implements FilePort {
  @override
  Future<List<PickedFile>> pick(
          HostRequest request, FilePickOptions options) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late MCPUIRuntime runtime;

  Map<String, dynamic> add(String value) => {
        'type': 'state',
        'action': 'append',
        'binding': 'log',
        'value': value,
      };
  List<Object?> log() =>
      List<Object?>.from(runtime.stateManager.get<Object?>('log') as List);

  Future<void> show(WidgetTester tester, Map<String, dynamic> content,
      {RuntimeCapabilities capabilities = RuntimeCapabilities.none,
      Map<String, dynamic> state = const {},
      String? version}) async {
    runtime = MCPUIRuntime();
    runtime.engine.capabilities = capabilities;
    await runtime.initialize({
      'type': 'page',
      if (version != null) 'version': version,
      'state': {
        'initial': {'log': [], ...state}
      },
      'content': content,
    });
    addTearDown(runtime.destroy);
    await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (context) => runtime.buildUI(context: context))));
    await tester.pump();
    await tester.pump();
  }

  group('carousel', () {
    Map<String, dynamic> carousel(Map<String, dynamic> extra) => {
          'type': 'carousel',
          'children': [
            for (final name in ['a', 'b', 'c']) {'type': 'text', 'text': name}
          ],
          'onPageChanged': add('{{event.page}}'),
          ...extra,
        };

    testWidgets('autoPlay advances, and stays on the last slide',
        (tester) async {
      await show(tester, carousel({'autoPlay': 1000}));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pump();
      }
      expect(log(), [1, 2]);
    });

    testWidgets('autoPlay with loop comes round', (tester) async {
      await show(tester, carousel({'autoPlay': 1000, 'loop': true}));
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pump();
      }
      expect(log(), [1, 2, 0]);
    });

    testWidgets('autoPlay true is 4000 ms and false is off', (tester) async {
      await show(tester, carousel({'autoPlay': true}));
      await tester.pump(const Duration(milliseconds: 3800));
      expect(log(), isEmpty);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(log(), [1]);
      await show(tester, carousel({'autoPlay': false}));
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      expect(log(), isEmpty);
    });

    testWidgets('a looping carousel goes back past its first slide',
        (tester) async {
      await show(tester, carousel({'loop': true}));
      await tester.fling(find.text('a'), const Offset(600, 0), 2000);
      await tester.pumpAndSettle();
      expect(log(), [2]);
    });

    testWidgets('indicatorPosition', (tester) async {
      final dots = find.byWidgetPredicate((w) =>
          w is Container &&
          w.decoration is BoxDecoration &&
          (w.decoration! as BoxDecoration).shape == BoxShape.circle);
      await show(tester, carousel({}));
      expect(dots, findsNWidgets(3));
      expect(tester.getCenter(dots.first).dy, greaterThan(500));
      await show(tester, carousel({'indicatorPosition': 'top'}));
      expect(tester.getCenter(dots.first).dy, lessThan(100));
      await show(tester, carousel({'indicatorPosition': 'none'}));
      expect(dots, findsNothing);
    });

    for (final transition in ['fade', 'coverflow', 'depth']) {
      testWidgets('transition $transition', (tester) async {
        await show(tester, carousel({'transition': transition}));
        final gesture =
            await tester.startGesture(tester.getCenter(find.byType(PageView)));
        await gesture.moveBy(const Offset(-30, 0));
        await gesture.moveBy(const Offset(-400, 0));
        await tester.pump();
        final left = find.text('a');
        if (transition == 'coverflow') {
          expect(
              find.ancestor(of: left, matching: find.byType(Transform)),
              findsWidgets);
        } else {
          final shown = tester.widget<Opacity>(find
              .ancestor(of: left, matching: find.byType(Opacity))
              .first);
          expect(shown.opacity, closeTo(0.5, 0.05));
        }
        await gesture.up();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('lightbox', () {
    Map<String, dynamic> lightbox([Map<String, dynamic> extra = const {}]) => {
          'type': 'lightbox',
          'images': [
            'data:image/png;base64,$pixel',
            'data:image/png;base64,$pixel'
          ],
          ...extra,
        };

    testWidgets('swiping tells the index', (tester) async {
      await show(tester, lightbox({'onIndexChanged': add('{{event.index}}')}));
      await tester.fling(find.byType(PageView), const Offset(-600, 0), 2000);
      await tester.pumpAndSettle();
      expect(log(), [1]);
      expect(find.byIcon(Icons.close), findsNothing);
    });

    testWidgets('the close control and Escape run onClose', (tester) async {
      await show(tester, lightbox({'onClose': add('closed')}));
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(log(), ['closed', 'closed']);
    });

    testWidgets('a double tap zooms and holds the page', (tester) async {
      await show(tester, lightbox({'onIndexChanged': add('moved')}));
      final center = tester.getCenter(find.byType(PageView));
      Future<void> doubleTap() async {
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tapAt(center);
        await tester.pumpAndSettle();
      }

      await doubleTap();
      await tester.fling(find.byType(PageView), const Offset(-600, 0), 2000);
      await tester.pumpAndSettle();
      expect(log(), isEmpty);
      await doubleTap();
      await tester.fling(find.byType(PageView), const Offset(-600, 0), 2000);
      await tester.pumpAndSettle();
      expect(log(), ['moved']);
    });
  });

  testWidgets('kenBurnsImage pans from start to end by its curve',
      (tester) async {
    await show(tester, {
      'type': 'kenBurnsImage',
      'src': 'data:image/png;base64,$pixel',
      'duration': 1000,
      'intensity': 0.2,
      'startAlignment': 'topCenter',
      'endAlignment': 'bottomCenter',
      'loop': false,
      'width': 100,
      'height': 100,
    });
    Transform moved() => tester.widget<Transform>(find
        .descendant(of: find.byType(ClipRect), matching: find.byType(Transform))
        .first);
    expect(moved().alignment, Alignment.topCenter);
    await tester.pump(const Duration(milliseconds: 500));
    expect((moved().alignment! as Alignment).y, closeTo(0, 0.01));
    expect(moved().transform.getMaxScaleOnAxis(), closeTo(1.1, 0.01));
    await tester.pumpAndSettle();
    expect(moved().alignment, Alignment.bottomCenter);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('scrollAnimated follows the scroll offset', (tester) async {
    await show(tester, {
      'type': 'scrollView',
      'child': {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          {
            'type': 'scrollAnimated',
            'bindings': [
              {
                'property': 'opacity',
                'fromOffset': 0,
                'toOffset': 200,
                'fromValue': 1,
                'toValue': 0
              },
              {
                'property': 'scale',
                'fromOffset': 0,
                'toOffset': 100,
                'fromValue': 1,
                'toValue': 2,
                'curve': 'linear'
              },
            ],
            'child': {'type': 'text', 'text': 'head'},
          },
          {'type': 'box', 'height': 3000},
        ],
      },
    });
    double opacity() => tester
        .widget<Opacity>(
            find.ancestor(of: find.text('head'), matching: find.byType(Opacity)))
        .opacity;
    expect(opacity(), 1);
    tester.state<ScrollableState>(find.byType(Scrollable).first).position
        .jumpTo(100);
    await tester.pump();
    expect(opacity(), closeTo(0.5, 0.01));
    final scale = tester.widget<Transform>(find
        .ancestor(of: find.text('head'), matching: find.byType(Transform))
        .first);
    expect(scale.transform.getMaxScaleOnAxis(), closeTo(2, 0.01));
  });

  group('rive', () {
    const rive = {
      'type': 'rive',
      'src': 'bundle://a.riv',
      'stateMachine': 'Idle',
      'inputs': {'happy': '{{on}}'},
      'width': 120,
      'height': 80,
    };

    testWidgets('the host plays it with the inputs of the moment',
        (tester) async {
      final seen = <Object?>[];
      await show(tester, rive,
          state: {'on': true},
          capabilities: RuntimeCapabilities(
            riveBuilder: (context, properties, events, assets) {
              seen.add(properties['inputs']);
              return const Text('playing');
            },
          ));
      expect(find.text('playing'), findsOneWidget);
      runtime.stateManager.set('on', false);
      await tester.pumpAndSettle();
      expect(seen.first, {'happy': true});
      expect(seen.last, {'happy': false});
    });

    testWidgets('without a player the space is kept', (tester) async {
      await show(tester, {
        'type': 'center',
        'child': {...rive, 'onError': add('{{event.code}}')}
      }, state: {
        'on': true
      });
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(CapabilityAbsent)), const Size(120, 80));
      expect(log(), hasLength(1));
    });
  });

  group('fileInput', () {
    PickedFile file(String name) =>
        PickedFile(name: name, bytes: base64Decode(pixel));
    Map<String, dynamic> input([Map<String, dynamic> extra = const {}]) => {
          'type': 'fileInput',
          'binding': 'files',
          'onError': add('{{event.code}}'),
          ...extra,
        };
    List<Object?> names() => [
          for (final each in runtime.stateManager.get<Object?>('files') as List)
            (each as Map)['name']
        ];

    testWidgets('dropped files land, and accept refuses the others',
        (tester) async {
      final drop = _Drop();
      await show(tester, input({'accept': ['image/*'], 'multiple': true}),
          capabilities: RuntimeCapabilities(fileDrop: drop));
      drop.drop([file('a.png'), file('b.txt'), file('c.jpg')]);
      await tester.pumpAndSettle();
      expect(names(), ['a.png', 'c.jpg']);
      expect(log(), ['accept']);
    });

    testWidgets('dragDrop false offers no target; single takes one',
        (tester) async {
      final drop = _Drop();
      await show(tester, input({'dragDrop': false}),
          capabilities: RuntimeCapabilities(fileDrop: drop));
      expect(drop.targets, 0);
      await show(tester, input(),
          capabilities: RuntimeCapabilities(fileDrop: drop));
      drop.drop([file('a.png'), file('b.png')]);
      await tester.pumpAndSettle();
      expect(names(), ['a.png']);
    });

    testWidgets('crop goes through the host step', (tester) async {
      final drop = _Drop();
      final crop = _Crop();
      await show(
          tester, input({'crop': true, 'aspectRatio': 1.5, 'multiple': true}),
          capabilities: RuntimeCapabilities(fileDrop: drop, imageCrop: crop));
      drop.drop([file('a.png'), file('closed.png'), file('note.txt')]);
      await tester.pumpAndSettle();
      expect(names(), ['a.png', 'note.txt']);
      expect(crop.asked, [1.5, 1.5]);
      final landed = runtime.stateManager.get<Object?>('files') as List;
      expect((landed.first as Map)['size'], 3);
      expect(log(), isEmpty);
    });

    for (final version in ['1.4', '1.5']) {
      final kept = version == '1.5' ? ['a.png'] : <Object?>[];

      Future<void> twice(WidgetTester tester, Map<String, dynamic> extra,
          Future<void> Function(_Drop drop) close) async {
        final drop = _Drop();
        await show(
            tester, input({...extra, 'onChange': add('changed')}),
            version: version,
            capabilities: RuntimeCapabilities(
                fileDrop: drop, imageCrop: _Crop(), files: _Closed()));
        drop.drop([file('a.png')]);
        await tester.pumpAndSettle();
        expect(names(), ['a.png']);
        await close(drop);
        await tester.pumpAndSettle();
        expect(names(), kept);
      }

      testWidgets('$version: the picker is closed', (tester) async {
        await twice(tester, {},
            (_) => tester.tap(find.byIcon(Icons.attach_file)));
        expect(log(), ['changed']);
      });

      testWidgets('$version: the crop step of every image is closed',
          (tester) async {
        await twice(tester, {'crop': true, 'multiple': true},
            (drop) async => drop.drop([file('closed.png')]));
        expect(log(), ['changed', if (version == '1.4') 'changed']);
      });
    }

    testWidgets('without the step the image lands and the document hears',
        (tester) async {
      final drop = _Drop();
      await show(tester, input({'crop': true}),
          capabilities: RuntimeCapabilities(fileDrop: drop));
      drop.drop([file('a.png')]);
      await tester.pumpAndSettle();
      expect(names(), ['a.png']);
      expect(log(), ['UNSUPPORTED']);
    });
  });
}
