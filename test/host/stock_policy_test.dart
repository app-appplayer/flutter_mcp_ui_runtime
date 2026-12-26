// The stock policy (`BuiltInPolicy`) as a host part: what it asks for when a
// page opens, what its prompt handler is given, and where a host reaches the
// permission manager.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/i18n/i18n_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_storage.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/mcp_ui_runtime.dart'
    as legacy;
import 'package:flutter_test/flutter_test.dart';

import '../support/host_parts/built_in_host_parts.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<BuildContext> surface(WidgetTester tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (ctx) {
        context = ctx;
        return const Scaffold(body: Text('page'));
      }),
    ));
    return context;
  }

  group('when a page opens (08 §8.4.4)', () {
    testWidgets('the categories marked upfront are asked for', (tester) async {
      final context = await surface(tester);
      final policy = BuiltInHostParts.policy()
        ..manager.trustLevel = TrustLevel.elevated;
      final declaration = PermissionsConfig.fromJson({
        'file.read': {
          'paths': ['./data'],
          'requireConfirmation': true,
          'requestTiming': 'upfront',
        },
        'http': {
          'domains': ['api.example.com'],
        },
      });

      policy.pageOpened(HostRequest(
        action: 'page.open',
        scope: PermissionScope(page: '/', declaration: declaration),
        context: context,
      ));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining('file.read'), findsWidgets);
    });

    testWidgets('a declaration with nothing upfront asks for nothing',
        (tester) async {
      final context = await surface(tester);
      final policy = BuiltInPolicy()
        ..manager.trustLevel = TrustLevel.elevated;
      final declaration = PermissionsConfig.fromJson({
        'file.read': {
          'paths': ['./data'],
        },
      });

      policy.pageOpened(HostRequest(
        action: 'page.open',
        scope: PermissionScope(page: '/', declaration: declaration),
        context: context,
      ));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
    });

    PermissionsConfig upfrontRead() => PermissionsConfig.fromJson({
          'file.read': {
            'paths': ['./data'],
            'requireConfirmation': true,
            'requestTiming': 'upfront',
          },
        });

    HostRequest opened(BuildContext context) => HostRequest(
          action: 'page.open',
          scope: PermissionScope(
              serverId: 'server-a', page: '/', declaration: upfrontRead()),
          context: context,
        );

    testWidgets('the host\'s own window is asked, not the stock dialog',
        (tester) async {
      final context = await surface(tester);
      final policy = BuiltInPolicy()
        ..manager.trustLevel = TrustLevel.elevated;
      final asked = <HostRequest>[];
      policy.manager.requestPromptHandler = (request) async {
        asked.add(request);
        return PermissionDecision.grant(remember: true);
      };

      policy.pageOpened(opened(context));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(asked.single.permission, 'file.read');
      expect(asked.single.action, 'page.open');
      expect(asked.single.scope.page, '/');
    });

    testWidgets('a handler registered by type is asked as well',
        (tester) async {
      final context = await surface(tester);
      final policy = BuiltInPolicy()
        ..manager.trustLevel = TrustLevel.elevated;
      final asked = <String>[];
      policy.manager.registerPromptHandler(
          (BuildContext context, String type, Map<String, dynamic> params) {
        asked.add(type);
        return PermissionDecision.deny();
      });

      policy.pageOpened(opened(context));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(asked, ['client.readFile']);
    });

    testWidgets(
        'a category refused without storing the answer is asked for '
        'once, not at every page', (tester) async {
      final context = await surface(tester);
      final policy = BuiltInPolicy()
        ..manager.trustLevel = TrustLevel.elevated;
      var asked = 0;
      policy.manager.requestPromptHandler = (request) async {
        asked++;
        return PermissionDecision.deny();
      };

      policy.pageOpened(opened(context));
      await tester.pumpAndSettle();
      policy.pageOpened(opened(context));
      await tester.pumpAndSettle();

      expect(asked, 1);
    });

    testWidgets('a category revoked since is asked for again', (tester) async {
      final context = await surface(tester);
      final policy = BuiltInPolicy()
        ..manager.trustLevel = TrustLevel.elevated;
      var asked = 0;
      policy.manager.requestPromptHandler = (request) async {
        asked++;
        return PermissionDecision.grant(remember: true);
      };

      policy.pageOpened(opened(context));
      await tester.pumpAndSettle();
      await tester
          .runAsync(() => policy.manager.revokePermission('file.read'));
      policy.pageOpened(opened(context));
      await tester.pumpAndSettle();

      expect(asked, 2);
    });

    testWidgets('the permission action asks through the host\'s window too',
        (tester) async {
      final context = await surface(tester);
      final policy = BuiltInPolicy()
        ..manager.trustLevel = TrustLevel.elevated;
      final asked = <HostRequest>[];
      policy.manager.requestPromptHandler = (request) async {
        asked.add(request);
        return PermissionDecision.deny();
      };
      final request = HostRequest(
        action: 'permission',
        scope: PermissionScope(page: '/', declaration: upfrontRead()),
        userInitiated: true,
        context: context,
      );

      await tester.runAsync(() => policy.request(request, ['file.read']));
      await tester.runAsync(() => policy.request(request, ['file.read']));

      expect(find.byType(AlertDialog), findsNothing);
      expect(asked.map((r) => r.permission), ['file.read', 'file.read'],
          reason: 'a person who presses to be asked is asked each time');
    });
  });

  group('with no window registered (06 §6.6.7)', () {
    testWidgets('what needs the person\'s consent is refused, and nothing '
        'is drawn', (tester) async {
      final context = await surface(tester);
      final declared = PermissionsConfig.fromJson({
        'file.read': {
          'paths': ['/data'],
          'requireConfirmation': true,
        },
      });
      final policy = BuiltInPolicy(
          manager: PermissionManager(declared)..trustLevel = TrustLevel.full);

      Object? refused;
      await tester.runAsync(() async {
        try {
          await policy.admit(HostRequest(
            action: 'client.readFile',
            permission: 'file.read',
            params: const {'path': '/data/a.txt'},
            scope: PermissionScope(declaration: declared, dslVersion: '1.4'),
            userInitiated: true,
            context: context,
          ));
        } on HostError catch (error) {
          refused = error;
        }
      });
      await tester.pump();

      expect(refused, isA<HostError>()
          .having((e) => e.code, 'code', 'PERMISSION_DENIED'));
      expect(find.byType(AlertDialog), findsNothing);
    });
  });

  group('a refusal the person left', () {
    final declared = PermissionsConfig.fromJson({
      'network': {
        'http': {
          'domains': ['api.example.com'],
        },
      },
    });

    for (final version in const ['1.4', '1.5']) {
      test('$version: refuses a request with no surface', () async {
        final manager = PermissionManager(declared)
          ..trustLevel = TrustLevel.elevated;
        await manager.recordDecision(
            'network.http', PermissionDecision.deny(remember: true));

        await expectLater(
            BuiltInPolicy(manager: manager).admit(HostRequest(
              action: 'client.httpRequest',
              permission: 'network.http',
              params: const {'url': 'https://api.example.com/v1'},
              scope: PermissionScope(
                  page: '/', declaration: declared, dslVersion: version),
            )),
            throwsA(isA<HostError>()
                .having((e) => e.code, 'code', 'PERMISSION_DENIED')));
      });
    }
  });

  group('asking for a category as a whole', () {
    testWidgets('one that needs no consent, or that the page cannot have, '
        'is not asked for', (tester) async {
      final context = await surface(tester);
      final declared = PermissionsConfig.fromJson({
        'network': {
          'http': {
            'domains': ['api.example.com'],
          },
        },
        'file.read': {
          'paths': ['/data'],
          'requireConfirmation': true,
        },
      });
      final asked = <String?>[];
      final manager = PermissionManager(declared)
        ..trustLevel = TrustLevel.elevated
        ..requestPromptHandler = (request) async {
          asked.add(request.permission);
          return PermissionDecision.deny();
        };
      final request = HostRequest(
        action: 'permission',
        scope: PermissionScope(declaration: declared),
        userInitiated: true,
        context: context,
      );

      late Map<String, PermissionDecision> results;
      await tester.runAsync(() async {
        results = await manager.requestAll(
            ['network.http', 'file.write', 'file.read'],
            context: context, request: request);
      });

      expect(asked, ['file.read']);
      expect(results['network.http']!.granted, isTrue,
          reason: 'declared, and it waits for nobody');
      expect(results['file.write']!.granted, isFalse,
          reason: 'not declared, and beyond the trust level');
    });
  });

  group('a host asking the manager directly', () {
    testWidgets('is answered by the same window', (tester) async {
      final context = await surface(tester);
      final declared = PermissionsConfig.fromJson({
        'file.read': {
          'paths': ['/data'],
          'requireConfirmation': true,
        },
      });
      final asked = <String?>[];
      final manager = PermissionManager(declared)
        ..trustLevel = TrustLevel.elevated
        ..requestPromptHandler = (request) async {
          asked.add(request.permission);
          return PermissionDecision.grant();
        };

      late Map<String, PermissionDecision> results;
      await tester.runAsync(() async {
        results = await manager.requestAll(['file.read'], context: context);
      });

      expect(asked, ['file.read']);
      expect(results['file.read']!.granted, isTrue);
    });
  });

  group('a category the host has no part for (08 §8.4.5)', () {
    final declared = PermissionsConfig.fromJson({
      'file.read': {
        'paths': ['/data'],
        'requireConfirmation': true,
      },
      'network': {
        'http': {
          'domains': ['api.example.com'],
        },
      },
    });

    testWidgets('is unavailable and is not asked about', (tester) async {
      final context = await surface(tester);
      final asked = <String?>[];
      final manager = PermissionManager(declared)
        ..trustLevel = TrustLevel.full
        ..requestPromptHandler = (request) async {
          asked.add(request.permission);
          return PermissionDecision.grant();
        };
      // The host performs HTTP and has no file part.
      BuiltInPolicy(manager: manager)
          .over(RuntimeCapabilities(http: BuiltInHttpPort()));

      expect(manager.statusOf('file.read'), 'unavailable');
      expect(manager.statusOf('network.http'), 'granted');

      late Map<String, PermissionDecision> results;
      await tester.runAsync(() async {
        results = await manager.requestAll(['file.read'], context: context);
      });
      expect(asked, isEmpty);
      expect(results['file.read']!.granted, isFalse);
    });

    testWidgets('a part that only lets the person choose: reading a path is '
        'UNSUPPORTED before anyone is asked, and the category is still to be '
        'had', (tester) async {
      final context = await surface(tester);
      final asked = <String?>[];
      final manager = PermissionManager(declared)
        ..trustLevel = TrustLevel.full
        ..requestPromptHandler = (request) async {
          asked.add(request.action);
          return PermissionDecision.grant();
        };
      final policy = BuiltInPolicy(manager: manager)
        ..over(RuntimeCapabilities(files: BuiltInFilePort()), notPerformed: {
          'client.readFile',
          'client.writeFile',
          'client.listFiles',
          'client.watchFile',
          'client.watchDirectory',
        });

      Object? answer;
      await tester.runAsync(() async {
        try {
          await policy.admit(HostRequest(
            action: 'client.readFile',
            permission: 'file.read',
            params: const {'path': '/data/a.txt'},
            scope: PermissionScope(declaration: declared, dslVersion: '1.5'),
            userInitiated: true,
            context: context,
          ));
        } on HostError catch (error) {
          answer = error;
        }
      });

      expect(answer,
          isA<HostError>().having((e) => e.code, 'code', 'UNSUPPORTED'));
      expect(asked, isEmpty);
      expect(manager.statusOf('file.read'), 'pending',
          reason: 'choosing a file is still done under it');
      expect(manager.statusOf('file.write'), 'unavailable',
          reason: 'not declared');
    });

    test('is available once the host has the part, whatever the platform',
        () {
      final manager = PermissionManager(declared)
        ..trustLevel = TrustLevel.full;
      BuiltInPolicy(manager: manager)
          .over(RuntimeCapabilities(files: BuiltInFilePort()));

      expect(manager.statusOf('file.read'), 'pending');
      expect(manager.statusOf('network.http'), 'unavailable');
    });
  });

  group('the prompt handler', () {
    testWidgets('is given the request it is asked about', (tester) async {
      final context = await surface(tester);
      final manager = PermissionManager(PermissionsConfig.fromJson({
        'file.read': {
          'allowedPaths': ['/workspace'],
          'requireConfirmation': true,
        },
      }))
        ..trustLevel = TrustLevel.full;
      final asked = <HostRequest>[];
      manager.requestPromptHandler = (request) async {
        asked.add(request);
        return PermissionDecision.grant();
      };
      await tester.pumpAndSettle();

      final request = HostRequest(
        action: 'client.readFile',
        params: const {'path': '/workspace/a.txt'},
        scope: const PermissionScope(serverId: 'server-a', page: '/files'),
        userInitiated: true,
        context: context,
      );
      final result = await manager.checkAndPrompt(
        context: context,
        actionType: 'client.readFile',
        params: const {'path': '/workspace/a.txt'},
        request: request,
      );
      await tester.pumpAndSettle();

      expect(result.allowed, isTrue);
      expect(asked.single, same(request));
      expect(asked.single.userInitiated, isTrue);
      expect(asked.single.serverId, 'server-a');
      expect(find.byType(AlertDialog), findsNothing);
    });
  });

  group('a grant for the permission as a whole', () {
    PermissionManager managerAsking() =>
        PermissionManager(PermissionsConfig.fromJson({
          'file.read': {
            'allowedPaths': ['/workspace'],
            'requireConfirmation': true,
          },
        }))
          ..trustLevel = TrustLevel.full;

    testWidgets('answers an action on any scope without asking again',
        (tester) async {
      final context = await surface(tester);
      final manager = managerAsking();
      await tester.runAsync(() => manager.recordDecision(
          'file.read', PermissionDecision.grant(remember: true)));

      final result = await tester.runAsync(() => manager.checkAndPrompt(
            context: context,
            actionType: 'client.readFile',
            params: const {'path': '/workspace/a.txt'},
          ));
      await tester.pump();

      expect(result!.allowed, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('yields to a refusal stored for the scope', (tester) async {
      final context = await surface(tester);
      final manager = managerAsking();
      await tester.runAsync(() async {
        await manager.recordDecision(
            'file.read', PermissionDecision.grant(remember: true));
        await manager.recordDecision(
            'file.read', PermissionDecision.deny(remember: true),
            scope: '/workspace/secret.txt');
      });

      final result = await tester.runAsync(() => manager.checkAndPrompt(
            context: context,
            actionType: 'client.readFile',
            params: const {'path': '/workspace/secret.txt'},
          ));

      expect(result!.allowed, isFalse);
    });

    test('admits a request that has no surface to ask on', () async {
      final manager = PermissionManager(PermissionsConfig.fromJson({
        'file.read': {
          'allowedPaths': ['/workspace'],
        },
        'system.info': true,
      }))
        ..trustLevel = TrustLevel.full;
      final policy = BuiltInPolicy(manager: manager);
      // One request per call: a policy answers a call once.
      HostRequest info() => HostRequest(
            action: 'client.getSystemInfo',
            permission: 'system.info',
          );
      HostRequest read(String path) => HostRequest(
            action: 'client.readFile',
            permission: 'file.read',
            params: {'path': path},
          );

      // Declared and waiting for nobody's consent: its status is `granted`,
      // and the action under it runs, with a surface or without.
      await policy.admit(info());

      await manager.recordDecision(
          'file.read', PermissionDecision.grant(remember: true));

      await policy.admit(info());
      await policy.admit(read('/workspace/a.txt'));
      await expectLater(
          policy.admit(read('/elsewhere/a.txt')), throwsA(isA<HostError>()),
          reason: 'a grant answers for consent, not for the declaration');
    });
  });

  group('consent, whoever started the request and whatever version the '
      'document declares', () {
    PermissionsConfig declaration({bool confirm = true}) =>
        PermissionsConfig.fromJson({
          'file.read': {
            'allowedPaths': ['/workspace'],
            if (confirm) 'requireConfirmation': true,
          },
        });

    BuiltInPolicy policyFor(PermissionsConfig declared) =>
        BuiltInHostParts.policy(
            manager: PermissionManager(declared)
              ..trustLevel = TrustLevel.full);

    HostRequest read(
      PermissionsConfig declared,
      String version, {
      BuildContext? context,
      bool userInitiated = false,
    }) =>
        HostRequest(
          action: 'client.readFile',
          permission: 'file.read',
          params: const {'path': '/workspace/a.txt'},
          scope: PermissionScope(declaration: declared, dslVersion: version),
          userInitiated: userInitiated,
          context: context,
        );

    BuiltInPolicy asking(PermissionsConfig declared, List<bool> asked,
            {bool grant = true}) =>
        BuiltInPolicy(
            manager: PermissionManager(declared)
              ..trustLevel = TrustLevel.full
              ..requestPromptHandler = (request) async {
                asked.add(request.userInitiated);
                return grant
                    ? PermissionDecision.grant()
                    : PermissionDecision.deny();
              });

    Future<Object?> admitted(WidgetTester tester, BuiltInPolicy policy,
        HostRequest request) async {
      Object? error;
      await tester.runAsync(() async {
        try {
          await policy.admit(request);
        } catch (e) {
          error = e;
        }
      });
      return error;
    }

    for (final version in const ['1.4', '1.5']) {
      test('$version: with no window registered, what needs consent is '
          'refused without a grant', () async {
        final declared = declaration();
        final policy = BuiltInPolicy(
            manager: PermissionManager(declared)
              ..trustLevel = TrustLevel.full);

        await expectLater(
            policy.admit(read(declared, version)),
            throwsA(isA<HostError>()
                .having((e) => e.code, 'code', 'PERMISSION_DENIED')));

        await policy.manager.recordDecision(
            'file.read', PermissionDecision.grant(remember: true));
        await policy.admit(read(declared, version));
      });

      test('$version: what needs no consent proceeds', () async {
        final declared = declaration(confirm: false);
        await policyFor(declared).admit(read(declared, version));
      });

      testWidgets('$version: a request a person started is put to the host',
          (tester) async {
        final context = await surface(tester);
        final declared = declaration();
        final asked = <bool>[];
        final error = await admitted(tester, asking(declared, asked),
            read(declared, version, context: context, userInitiated: true));

        expect(asked, [true]);
        expect(error, isNull);
      });

      testWidgets('$version: a refusal from the host refuses the request',
          (tester) async {
        final context = await surface(tester);
        final declared = declaration();
        final asked = <bool>[];
        final error = await admitted(
            tester,
            asking(declared, asked, grant: false),
            read(declared, version, context: context, userInitiated: true));

        expect(error, isA<HostError>()
            .having((e) => e.code, 'code', 'PERMISSION_DENIED'));
      });
    }

    for (final version in const ['1.4', '1.5']) {
      testWidgets('$version: a request nobody started is put to the host, '
          'with a surface and without', (tester) async {
        final context = await surface(tester);
        final declared = declaration();
        final asked = <bool>[];
        final policy = asking(declared, asked);

        for (final request in [
          read(declared, version, context: context),
          read(declared, version),
        ]) {
          expect(await admitted(tester, policy, request), isNull);
        }
        expect(asked, [false, false]);
      });
    }

    testWidgets('with no surface: a revoked permission is asked for again',
        (tester) async {
      final declared = declaration(confirm: false);
      final asked = <bool>[];
      final policy = asking(declared, asked);
      await tester.runAsync(
          () => policy.manager.revokePermission('file.read'));

      expect(await admitted(tester, policy, read(declared, '1.5')), isNull);
      expect(asked, [false]);
      // An answer for this once ends nothing: the next request is asked.
      expect(policy.manager.statusOf('file.read'), 'revoked');
      expect(await admitted(tester, policy, read(declared, '1.5')), isNull);
      expect(asked, [false, false]);
    });

    testWidgets('a grant given once for one host leaves the rest revoked',
        (tester) async {
      final declared = PermissionsConfig.fromJson({
        'network.http': {
          'allowedDomains': ['a.example', 'b.example'],
        },
      });
      final asked = <String?>[];
      final policy = BuiltInPolicy(
          manager: PermissionManager(declared)
            ..trustLevel = TrustLevel.full
            ..requestPromptHandler = (request) async {
              final host = Uri.parse(request.params['url'] as String).host;
              asked.add(host);
              return PermissionDecision.grant(remember: true, scope: host);
            });
      await tester.runAsync(
          () => policy.manager.revokePermission('network.http'));
      HostRequest get(String host) => HostRequest(
            action: 'client.httpRequest',
            permission: 'network.http',
            params: {'url': 'https://$host/v1'},
            scope: PermissionScope(declaration: declared),
          );

      expect(await admitted(tester, policy, get('a.example')), isNull);
      expect(await admitted(tester, policy, get('a.example')), isNull);
      expect(await admitted(tester, policy, get('b.example')), isNull);
      expect(asked, ['a.example', 'b.example'],
          reason: 'a grant for one host does not answer for another');
    });

    testWidgets('with no surface: a clipboard read is asked for every time, '
        'a host grant or not', (tester) async {
      final declared = PermissionsConfig.fromJson({'clipboard': true});
      final asked = <bool>[];
      final policy = asking(declared, asked)
        ..manager.grant('system.clipboard');
      HostRequest clip() => HostRequest(
            action: 'client.clipboard',
            permission: 'system.clipboard',
            params: const {
              'params': {'action': 'read'},
            },
            scope: PermissionScope(declaration: declared),
          );

      expect(await admitted(tester, policy, clip()), isNull);
      expect(await admitted(tester, policy, clip()), isNull);
      expect(asked, hasLength(2));
    });

    testWidgets('with no surface: a channel that waits for consent is put '
        'to the host', (tester) async {
      final declared = declaration();
      final asked = <bool>[];
      final policy = asking(declared, asked);

      final error = await admitted(
          tester,
          policy,
          HostRequest(
            action: 'client.watchFile',
            permission: 'file.read',
            params: const {'path': '/workspace/a.txt'},
            scope: PermissionScope(declaration: declared),
          ));

      expect(asked, [false]);
      expect(error, isNull);
    });

    test('a page carries the version it declares, and none where it does not',
        () {
      PageDefinition page(Map<String, dynamic> extra) =>
          PageDefinition.fromUIDefinition(UIDefinition.fromJson({
            'type': 'page',
            'content': {'type': 'text', 'value': 'x'},
            ...extra,
          }));

      expect(page({'version': '1.5'}).declaredVersion, '1.5');
      expect(page(const {}).declaredVersion, isNull);
    });
  });

  group('a channel and the trust level (08 §8.4.3)', () {
    BuiltInPolicy basic() => BuiltInPolicy(
        manager: PermissionManager(null)..trustLevel = TrustLevel.basic);

    HostRequest socket(String version) => HostRequest(
          action: 'client.websocket',
          permission: 'network.websocket',
          params: const {'url': 'wss://example.com/feed'},
          scope: PermissionScope(dslVersion: version),
        );

    test('1.5: a category the level does not open does not start', () async {
      await expectLater(
          basic().admit(socket('1.5')),
          throwsA(isA<HostError>().having(
              (e) => e.message, 'message', contains('Trust level'))));
    });

    test('1.5: a category the level opens starts', () async {
      final policy = BuiltInPolicy(
          manager: PermissionManager(null)..trustLevel = TrustLevel.elevated);
      await policy.admit(socket('1.5'));
    });

    test('1.4: the level is checked as for any version', () async {
      await expectLater(
          basic().admit(socket('1.4')),
          throwsA(isA<HostError>().having(
              (e) => e.message, 'message', contains('Trust level'))));
    });
  });

  group('a revocation stored by an earlier session', () {
    test('stands against the first request of a new one, surface or not',
        () async {
      final declared = PermissionsConfig.fromJson({
        'file.read': {
          'allowedPaths': ['/workspace'],
        },
      });
      final earlier = PermissionManager(declared)
        ..trustLevel = TrustLevel.full
        ..setServerId('server-a');
      await earlier.revokePermission('file.read');

      // A new runtime: a new manager, the same server, nothing awaited yet.
      final policy = BuiltInPolicy(
          manager: PermissionManager(declared)..trustLevel = TrustLevel.full);
      final first = HostRequest(
        action: 'client.readFile',
        permission: 'file.read',
        params: const {'path': '/workspace/a.txt'},
        scope: PermissionScope(
            serverId: 'server-a', declaration: declared, dslVersion: '1.5'),
      );

      await expectLater(
          policy.admit(first),
          throwsA(isA<HostError>().having(
              (e) => e.message, 'message', contains('revoked'))));
    });
  });

  group('a stored decision about network.http and the first request of a '
      'new runtime, with no surface', () {
    final declared = PermissionsConfig.fromJson({
      'network': {
        'http': {
          'domains': ['api.example.com'],
        },
      },
    });

    HostRequest first(String version) => HostRequest(
          action: 'client.httpRequest',
          permission: 'network.http',
          params: const {'url': 'https://api.example.com/v1'},
          scope: PermissionScope(
              serverId: 'server-a',
              page: '/',
              declaration: declared,
              dslVersion: version),
        );

    PermissionManager manager() =>
        PermissionManager(declared)..trustLevel = TrustLevel.elevated;

    test('the host naming the same server while the first request waits '
        'does not lose the revocation', () async {
      await (manager()..setServerId('server-a'))
          .revokePermission('network.http');

      final fresh = manager();
      final admitted = BuiltInPolicy(manager: fresh).admit(first('1.5'));
      fresh.setServerId('server-a');

      await expectLater(
          admitted,
          throwsA(isA<HostError>()
              .having((e) => e.message, 'message', contains('revoked'))));
    });

    test('the host naming the server after the first request began does '
        'not lose the revocation', () async {
      await (manager()..setServerId('server-a'))
          .revokePermission('network.http');

      final fresh = manager();
      final admitted = BuiltInPolicy(manager: fresh).admit(HostRequest(
        action: 'client.httpRequest',
        permission: 'network.http',
        params: const {'url': 'https://api.example.com/v1'},
        scope: PermissionScope(
            page: '/', declaration: declared, dslVersion: '1.5'),
      ));
      fresh.setServerId('server-a');

      await expectLater(
          admitted,
          throwsA(isA<HostError>()
              .having((e) => e.message, 'message', contains('revoked'))));
    });

    test('a request that waited through a change of server is weighed with '
        'the decisions of the server in effect', () async {
      await (manager()..setServerId('server-b'))
          .revokePermission('network.http');

      final fresh = manager()..setServerId('server-a');
      final waiting = fresh.ready;
      fresh.setServerId('server-b');
      await waiting;

      expect(await fresh.getPermissionStatus('network.http'), 'revoked');
    });

    for (final version in const ['1.4', '1.5']) {
      test('$version: a revocation refuses it', () async {
        await (manager()..setServerId('server-a'))
            .revokePermission('network.http');

        await expectLater(
            BuiltInPolicy(manager: manager()).admit(first(version)),
            throwsA(isA<HostError>().having(
                (e) => e.message, 'message', contains('revoked'))));
      });

      test('$version: with nothing stored it proceeds', () async {
        await BuiltInPolicy(manager: manager()).admit(first(version));
      });
    }
  });

  group('the language a word is asked in (12 §12.11)', () {
    testWidgets('is the device\'s where nobody named one', (tester) async {
      tester.platformDispatcher.localeTestValue = const Locale('ko', 'KR');
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);

      expect(I18nManager.scoped().wordsLocale, const Locale('ko', 'KR'));
    });

    testWidgets('is the host\'s once the host set one', (tester) async {
      tester.platformDispatcher.localeTestValue = const Locale('ko', 'KR');
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);

      final i18n = I18nManager.scoped()..setLocale('ja');
      expect(i18n.wordsLocale, const Locale('ja'));
    });

    testWidgets('is the document\'s active locale where it carries i18n',
        (tester) async {
      tester.platformDispatcher.localeTestValue = const Locale('ko', 'KR');
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);

      final i18n = I18nManager.scoped();
      await i18n.loadDefinition({
        'defaultLocale': 'en',
        'text': {
          'en': {'hello': 'Hello'},
        },
      }, preferredLocales: const ['ko']);
      expect(i18n.wordsLocale, const Locale('en'));
    });
  });

  group('the permission manager of a runtime', () {
    test('is an error where the host supplies its own permission part', () {
      final runtime = legacy.MCPUIRuntime();
      expect(() => runtime.permissionManager, throwsStateError);
    });

    test('the server identity set on the runtime is the scope\'s', () {
      final runtime = MCPUIRuntime();
      runtime.serverId = 'server-a';
      expect(runtime.serverId, 'server-a');
      expect(runtime.engine.actionHandler.serverId, 'server-a');
    });
  });
}
