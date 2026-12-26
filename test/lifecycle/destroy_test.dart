// A runtime is destroyed in a bounded time, whatever is left unanswered, and
// everything it still shows is unmounted (06 §6.8.3).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/host_parts/built_in_host_parts.dart';

Map<String, dynamic> tool(String name, {Map<String, dynamic>? onSuccess}) => {
      'type': 'tool',
      'tool': name,
      if (onSuccess != null) 'onSuccess': onSuccess,
    };

const wrote = {
  'type': 'state',
  'action': 'set',
  'binding': 'late',
  'value': 'written',
};

void main() {
  for (final version in ['1.4', '1.5']) {
    group('in $version', () {
      late MCPUIRuntime runtime;
      late List<String> calls;
      late Map<String, Completer<Object?>> silent;

      Future<void> open(WidgetTester tester,
          {Map<String, dynamic>? app,
          Map<String, dynamic>? page,
          Map<String, dynamic>? widget,
          Set<String> unanswered = const {}}) async {
        calls = [];
        silent = {for (final name in unanswered) name: Completer<Object?>()};
        runtime = MCPUIRuntime();
        await tester.runAsync(() => runtime.initialize({
              'type': 'application',
              'title': 'App',
              'version': version,
              'initialRoute': '/',
              'routes': {'/': 'ui://a'},
              if (app != null) 'lifecycle': app,
            }, pageLoader: (_) async => {
                  'type': 'page',
                  'version': version,
                  if (page != null) 'lifecycle': page,
                  'content': {
                    'type': 'text',
                    'content': 'shown',
                    if (widget != null) 'lifecycle': widget,
                  },
                }, useCache: false));
        await tester.pumpWidget(MaterialApp(
            home: runtime.buildUI(onToolCall: (String name, _) async {
          calls.add(name);
          return silent[name]?.future ?? <String, dynamic>{};
        })));
        await tester.pumpAndSettle();
      }

      /// Destroys the runtime and says when it was done, in seconds.
      Future<int> destroyed(WidgetTester tester) async {
        var done = false;
        unawaited(runtime.destroy().then((_) => done = true));
        for (var second = 0; second < 40; second++) {
          await tester.pump();
          await tester.pump();
          if (done) return second;
          await tester.pump(const Duration(seconds: 1));
        }
        return -1;
      }

      for (final removed in [false, true]) {
        final where = removed ? 'removed' : 'still shown';
        testWidgets('$where, every hook runs once and in order',
            (tester) async {
          await open(tester, app: {
            'onUnmount': tool('app unmount'),
            'onDestroy': tool('app destroy'),
          }, page: {
            'onUnmount': tool('page unmount'),
            'onDestroy': tool('page destroy'),
          }, widget: {
            'onUnmount': tool('widget unmount'),
          });
          if (removed) {
            await tester.pumpWidget(const SizedBox());
            await tester.pump();
          }
          expect(await destroyed(tester), 0);
          await tester.pumpWidget(const SizedBox());
          await tester.pump();
          expect(calls, hasLength(5));
          expect(calls.toSet(), hasLength(5));
          expect(calls.last, 'app destroy');
          expect(calls.indexOf('page unmount'),
              lessThan(calls.indexOf('page destroy')));
          if (!removed) {
            expect(calls.indexOf('page destroy'),
                lessThan(calls.indexOf('app unmount')));
          }
          expect(tester.takeException(), isNull);
        });

        for (final owner in ['app', 'page', 'widget']) {
          for (final hook in ['onUnmount', 'onDestroy']) {
            if (owner == 'widget' && hook == 'onDestroy') continue;
            testWidgets('$where, an unanswered $hook of the $owner ends',
                (tester) async {
              final cycle = {
                hook: [tool('silent', onSuccess: wrote), tool('second')]
              };
              await open(tester,
                  app: owner == 'app' ? cycle : null,
                  page: owner == 'page' ? cycle : null,
                  widget: owner == 'widget' ? cycle : null,
                  unanswered: {'silent'});
              if (removed) {
                await tester.pumpWidget(const SizedBox());
                await tester.pump();
              }
              expect(await destroyed(tester), 5);
              expect(calls, ['silent']);

              silent['silent']!.complete(<String, dynamic>{'x': 1});
              await tester.pump();
              await tester.pumpWidget(const SizedBox());
              await tester.pump(const Duration(seconds: 1));
              expect(runtime.stateManager.get<Object?>('late'), isNull);
              expect(calls, ['silent']);
              expect(tester.takeException(), isNull);
            });
          }
        }
      }

      testWidgets('everything unanswered shares the one limit',
          (tester) async {
        await open(tester,
            app: {
              'onUnmount': tool('app unmount'),
              'onDestroy': tool('app destroy'),
            },
            page: {'onUnmount': tool('page unmount')},
            unanswered: {'app unmount', 'app destroy', 'page unmount'});
        runtime.registerResourceSubscription('ui://x', 'x');
        expect(await destroyed(tester), 5);
        // Each was asked for all the same.
        expect(calls, ['page unmount', 'app unmount', 'app destroy']);
      });

      testWidgets('an answer to an action that was under way is dropped',
          (tester) async {
        await open(tester,
            page: {'onReady': tool('silent', onSuccess: wrote)},
            unanswered: {'silent'});
        expect(calls, ['silent']);
        expect(await destroyed(tester), 0);
        silent['silent']!.complete(<String, dynamic>{});
        await tester.pump();
        expect(runtime.stateManager.get<Object?>('late'), isNull);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('destroying it twice is destroying it once', (tester) async {
        await open(tester, app: {'onDestroy': tool('app destroy')});
        await tester.runAsync(
            () => Future.wait([runtime.destroy(), runtime.destroy()]));
        expect(calls, ['app destroy']);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('the level set before initialize governs onInit',
          (tester) async {
        Future<Object?> read(TrustLevel? level) async {
          final parts = BuiltInHostParts.all();
          final runtime = MCPUIRuntime()..engine.capabilities = parts;
          if (level != null) runtime.setTrustLevel(level);
          TrustLevel? seen;
          await tester.runAsync(() => runtime.initialize({
                'type': 'page',
                'version': version,
                'onInit': tool('look'),
                'content': {'type': 'text', 'content': 'x'},
              }, useCache: false, onToolCall: (_, __) async {
                seen = runtime.engine.permissionManager!.trustLevel;
                return <String, dynamic>{};
              }));
          await tester.runAsync(runtime.destroy);
          return seen;
        }

        expect(await read(null), TrustLevel.basic);
        expect(await read(TrustLevel.full), TrustLevel.full);
        expect(await read(TrustLevel.untrusted), TrustLevel.untrusted);
      });
    });
  }
}
