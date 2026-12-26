// A page's own permission declaration (spec 08 §8.4.2).
//
// The declaration is written on the page. A page reached through a route
// carries its own, and the client actions fired from it are weighed against
// it: each category the page declares is the page's, each one it leaves out
// is the application's.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/core/constants/client_action_types.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import '../support/host_parts/built_in_host_parts.dart';

Map<String, dynamic> _read(String label, String path, String binding) => {
      'type': 'button',
      'label': label,
      'onTap': {
        'type': 'client.readFile',
        'params': {'path': path},
        'onSuccess': {
          'type': 'state',
          'action': 'set',
          'binding': binding,
          'value': '{{event.content}}',
        },
        'onError': {
          'type': 'state',
          'action': 'set',
          'binding': binding,
          'value': '{{event.code}}',
        },
      },
    };

class _Heard implements FailureSink {
  _Heard(this.seen);
  final List<HostFailure> seen;

  @override
  void report(HostFailure failure) => seen.add(failure);
}

void main() {
  group('the declaration in effect on a page', () {
    final application = PermissionsConfig.fromJson({
      'file.read': {
        'allowedPaths': ['/app'],
      },
      'network.http': {
        'allowedDomains': ['app.example'],
      },
      'system.info': true,
    });
    final page = PermissionsConfig.fromJson({
      'file': {
        'read': {
          'paths': ['/page'],
        },
      },
      'system': {
        'info': ['platform'],
      },
    });

    test('a category the page declares is the page\'s', () {
      final effective = PermissionsConfig.inEffect(application, page)!;
      expect(effective.fileRead!.allowedPaths, ['/page']);
      expect(effective.systemInfoItems, ['platform']);
    });

    test('a category the page leaves out is the application\'s', () {
      final effective = PermissionsConfig.inEffect(application, page)!;
      expect(effective.http!.allowedDomains, ['app.example']);
    });

    test('a page that declares nothing leaves the application\'s as it is', () {
      expect(PermissionsConfig.inEffect(application, null), same(application));
    });

    test('a page under an application that declares nothing keeps its own', () {
      expect(PermissionsConfig.inEffect(null, page), same(page));
    });

    test('the manager weighs an action against the page it came from', () {
      final manager = PermissionManager(application);
      Map<String, dynamic> read(String path) => {'path': path};

      expect(
          manager
              .checkOnly(ClientActionTypes.readFile, read('/app/a.txt'))
              .allowed,
          isTrue);
      expect(
          manager
              .checkOnly(ClientActionTypes.readFile, read('/app/a.txt'),
                  page: page)
              .allowed,
          isFalse);
      expect(
          manager
              .checkOnly(ClientActionTypes.readFile, read('/page/a.txt'),
                  page: page)
              .allowed,
          isTrue);
      expect(manager.isDomainAllowed('app.example', page: page), isTrue);
    });
  });

  group('a page reached through a route', () {
    late Directory tmp;
    late String onPage;
    late String onApplication;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('page_declaration_');
      Directory('${tmp.path}/page').createSync();
      Directory('${tmp.path}/app').createSync();
      onPage = '${tmp.path}/page/a.txt';
      onApplication = '${tmp.path}/app/b.txt';
      File(onPage).writeAsStringSync('from the page folder');
      File(onApplication).writeAsStringSync('from the application folder');
    });

    tearDown(() => tmp.deleteSync(recursive: true));

    Future<MCPUIRuntime> pump(
      WidgetTester tester, {
      Map<String, dynamic>? applicationPermissions,
      Map<String, dynamic>? pagePermissions,
      Map<String, dynamic>? pageLifecycle,
    }) async {
      final runtime = MCPUIRuntime()
        ..engine.capabilities = BuiltInHostParts.all();
      final home = <String, dynamic>{
        'type': 'page',
        if (pagePermissions != null) 'permissions': pagePermissions,
        if (pageLifecycle != null) 'lifecycle': pageLifecycle,
        'content': {
          'type': 'linear',
          'direction': 'vertical',
          'children': [
            _read('Read page folder', onPage, 'fromPage'),
            _read('Read application folder', onApplication, 'fromApplication'),
            {
              'type': 'button',
              'label': 'System info',
              'onTap': {
                'type': 'client.getSystemInfo',
                'onSuccess': {
                  'type': 'state',
                  'action': 'set',
                  'binding': 'info',
                  'value': '{{event}}',
                },
                'onError': {
                  'type': 'state',
                  'action': 'set',
                  'binding': 'info',
                  'value': '{{event.code}}',
                },
              },
            },
          ],
        },
      };
      await tester.runAsync(() => runtime.initialize(
            {
              'type': 'application',
              'title': 'Declarations',
              'initialRoute': '/',
              if (applicationPermissions != null)
                'permissions': applicationPermissions,
              'routes': {'/': 'ui://pages/home'},
            },
            pageLoader: (String uri) async => home,
          ));
      runtime.setTrustLevel(TrustLevel.full);
      await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 16));
      }
      return runtime;
    }

    // The read is real file I/O: each step of it completes only while the
    // real event loop runs, so the loop and the frames take turns.
    Future<void> tap(WidgetTester tester, String label) async {
      await tester.tap(find.text(label));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    testWidgets('its declaration admits what its lifecycle hooks do',
        (tester) async {
      Map<String, dynamic> readInto(String path, String binding) =>
          Map<String, dynamic>.from(
              _read('', path, binding)['onTap'] as Map<String, dynamic>);

      final runtime = await pump(
        tester,
        pagePermissions: {
          'file': {
            'read': {
              'paths': ['${tmp.path}/page'],
            },
          },
        },
        pageLifecycle: {
          'onMount': readInto(onPage, 'mountedPage'),
          'onReady': readInto(onApplication, 'mountedApplication'),
        },
      );

      // The two hooks read one after the other; give both time to finish.
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(runtime.stateManager.get('mountedPage'), 'from the page folder');
      expect(runtime.stateManager.get('mountedApplication'),
          'PERMISSION_DENIED');
    });

    testWidgets('an entry it does not read is reported to the host',
        (tester) async {
      final heard = <HostFailure>[];
      final runtime = MCPUIRuntime()
        ..engine.capabilities = BuiltInHostParts.all()
            .copyWith(failures: _Heard(heard));
      await tester.runAsync(() => runtime.initialize(
            {
              'type': 'application',
              'title': 'Declarations',
              'initialRoute': '/',
              'permissions': {
                'network': ['http'],
              },
              'routes': {'/': 'ui://pages/home'},
            },
            pageLoader: (String uri) async => {
              'type': 'page',
              'permissions': {
                'file': {'read': true},
              },
              'content': {'type': 'text', 'value': 'home'},
            },
          ));
      await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 16));
      }

      expect(find.text('home'), findsOneWidget);
      final messages = heard
          .where((f) => f.action == 'permissions.declaration')
          .map((f) => f.message)
          .toList();
      expect(messages, [
        startsWith('permissions.network: '),
        startsWith('permissions.file.read: '),
      ]);
    });

    testWidgets('a single page reports an unread entry once', (tester) async {
      final heard = <HostFailure>[];
      final runtime = MCPUIRuntime()
        ..engine.capabilities = BuiltInHostParts.all()
            .copyWith(failures: _Heard(heard));
      await tester.runAsync(() => runtime.initialize({
            'type': 'page',
            'permissions': {
              'network': ['http'],
            },
            'content': {'type': 'text', 'value': 'home'},
          }));
      await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 16));
      }

      expect(
          heard.where((f) => f.action == 'permissions.declaration'),
          hasLength(1));
    });

    testWidgets('its declaration admits its actions', (tester) async {
      final runtime = await pump(tester, pagePermissions: {
        'file': {
          'read': {
            'paths': ['${tmp.path}/page'],
            'extensions': ['txt'],
          },
        },
      });

      await tap(tester, 'Read page folder');
      expect(runtime.stateManager.get('fromPage'), 'from the page folder');

      await tap(tester, 'Read application folder');
      expect(runtime.stateManager.get('fromApplication'), 'PERMISSION_DENIED');
    });

    testWidgets('a category it declares replaces the application\'s',
        (tester) async {
      final runtime = await pump(
        tester,
        applicationPermissions: {
          'file.read': {
            'allowedPaths': ['${tmp.path}/app'],
          },
        },
        pagePermissions: {
          'file.read': {
            'allowedPaths': ['${tmp.path}/page'],
          },
        },
      );

      await tap(tester, 'Read page folder');
      expect(runtime.stateManager.get('fromPage'), 'from the page folder');

      await tap(tester, 'Read application folder');
      expect(runtime.stateManager.get('fromApplication'), 'PERMISSION_DENIED');
    });

    testWidgets('a category it leaves out is the application\'s',
        (tester) async {
      final runtime = await pump(
        tester,
        applicationPermissions: {
          'file.read': {
            'allowedPaths': ['${tmp.path}/app'],
          },
        },
        pagePermissions: {
          'system': {
            'info': ['platform'],
          },
        },
      );

      await tap(tester, 'Read application folder');
      expect(runtime.stateManager.get('fromApplication'),
          'from the application folder');
    });

    testWidgets('a system.info list hands back the listed items only',
        (tester) async {
      final runtime = await pump(tester, pagePermissions: {
        'system': {
          'info': ['platform'],
        },
      });

      await tap(tester, 'System info');
      final info = runtime.stateManager.get('info');
      expect(info, isA<Map>());
      expect((info as Map).keys, ['platform']);
    });

    testWidgets('without a declaration the action is refused', (tester) async {
      final runtime = await pump(tester);

      await tap(tester, 'Read page folder');
      expect(runtime.stateManager.get('fromPage'), 'PERMISSION_DENIED');
    });
  });
}
