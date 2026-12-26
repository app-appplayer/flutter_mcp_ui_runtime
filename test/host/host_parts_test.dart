// The boundary between the runtime and its host (MCP UI DSL 1.5, 06 §6.6).
//
// The runtime resolves what a document asked for and hands it to the host's
// part; it performs nothing itself and decides nothing. Where the host
// supplies no part the action fails with `UNSUPPORTED`, and every failure is
// handed to the host's failure part whether or not the document handled it.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/assets/asset_ref.dart';
import 'package:flutter_mcp_ui_runtime/src/assets/asset_resolver.dart';
import 'package:flutter_mcp_ui_runtime/src/assets/host_fetched_image.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/cache_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import '../support/host_parts/built_in_host_parts.dart';

class _Files implements FilePort {
  final List<HostRequest> reads = [];
  HostError? refuse;
  Object? crash;

  @override
  Future<Uint8List> read(HostRequest request,
      {int offset = 0, int? length}) async {
    reads.add(request);
    if (refuse != null) throw refuse!;
    if (crash != null) throw crash!;
    return Uint8List.fromList('from the host'.codeUnits);
  }

  @override
  Future<FileStat> stat(HostRequest request) async =>
      const FileStat(exists: true, size: 13);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Confirm implements ConfirmPort {
  _Confirm(this.answer);
  final bool answer;
  final List<String?> asked = [];

  @override
  Future<bool> confirm(HostRequest request, {String? message}) async {
    asked.add(message);
    return answer;
  }
}

class _Crashing implements ConfirmPort {
  @override
  Future<bool> confirm(HostRequest request, {String? message}) async =>
      throw StateError('no window');
}

class _Failures implements FailureSink {
  final List<HostFailure> seen = [];

  @override
  void report(HostFailure failure) => seen.add(failure);
}

class _Words implements WordsPort {
  @override
  String? word(String key, Locale locale) =>
      key == 'action.retry' ? 'Erneut (${locale.languageCode})' : null;
}

class _Links implements LinkPort {
  final List<Uri?> opened = [];

  @override
  Future<void> open(HostRequest request, {String target = 'new'}) async =>
      opened.add(request.target.uri);
}

class _Fetch implements FetchPort {
  final List<Uri> fetched = [];
  bool refuse = false;

  @override
  Future<Uint8List> fetch(Uri address, {String? serverId}) async {
    fetched.add(address);
    if (refuse) throw const HostError.denied('not this address');
    return Uint8List.fromList([1, 2, 3]);
  }
}

class _Storage implements StoragePort {
  final Map<String, Object?> values = {};

  @override
  Future<bool> contains(HostRequest request) async =>
      values.containsKey(request.target.key);

  @override
  Future<Object?> get(HostRequest request) async => values[request.target.key];

  @override
  Future<void> remove(HostRequest request) async =>
      values.remove(request.target.key);

  @override
  Future<void> set(HostRequest request, Object? value) async =>
      values[request.target.key!] = value;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StateManager state;
  late ActionHandler actions;
  late RenderContext context;
  late RuntimeCapabilities parts;

  setUp(() {
    state = StateManager()..initialize(<String, dynamic>{'msg': ''});
    final bindings = BindingEngine();
    addTearDown(bindings.dispose);
    parts = RuntimeCapabilities.none;
    actions = ActionHandler()..capabilitiesSource = () => parts;
    context = RenderContext(
      renderer: Renderer(
        widgetRegistry: WidgetRegistry(),
        bindingEngine: bindings,
        actionHandler: actions,
        stateManager: state,
      ),
      stateManager: state,
      bindingEngine: bindings,
      actionHandler: actions,
      themeManager: ThemeManager(),
    );
  });

  Map<String, dynamic> read({bool confirm = false}) => {
        'type': 'client.readFile',
        'params': {'path': '/data/a.txt'},
        if (confirm) 'confirmMessage': 'Read it?',
        'onError': {
          'type': 'state',
          'action': 'set',
          'binding': 'msg',
          'value': '{{event.code}}',
        },
      };

  group('a part that fails without naming a code (08 §8.2.5)', () {
    test('is FAILED for a document that declares 1.5', () async {
      parts = RuntimeCapabilities(files: _Files()..crash = StateError('disk'));
      actions.dslVersion = '1.5';

      final result = await actions.execute(read(), context);

      expect(result.success, isFalse);
      expect(result.errorCode, 'FAILED');
      expect(state.get('msg'), 'FAILED');
    });

    test('carries no code for a document of an earlier version', () async {
      parts = RuntimeCapabilities(files: _Files()..crash = StateError('disk'));
      actions.dslVersion = '1.4';

      final result = await actions.execute(read(), context);

      expect(result.success, isFalse);
      expect(result.errorCode, isNull);
    });

    test('a code the part names is carried unchanged at any version',
        () async {
      parts = RuntimeCapabilities(
          files: _Files()
            ..refuse = const HostError(HostErrorCodes.notFound, 'gone'));
      actions.dslVersion = '1.4';

      final result = await actions.execute(read(), context);

      expect(result.errorCode, 'NOT_FOUND');
    });
  });

  group('a part outside the stock calls that fails without a code', () {
    Map<String, dynamic> confirmed() => read(confirm: true);

    test('1.5: a confirmation part that throws is FAILED, and onError hears',
        () async {
      parts = RuntimeCapabilities(files: _Files(), confirm: _Crashing());
      actions.dslVersion = '1.5';

      final result = await actions.execute(confirmed(), context);

      expect(result.errorCode, 'FAILED');
      expect(state.get('msg'), 'FAILED');
    });

    test('1.4: onError hears it, with no code', () async {
      parts = RuntimeCapabilities(files: _Files(), confirm: _Crashing());
      actions.dslVersion = '1.4';

      final result = await actions.execute(confirmed(), context);

      expect(result.success, isFalse);
      expect(result.errorCode, isNull);
      expect(state.get('msg'), isNull);
    });

    test('1.5: a host that takes the action whole and throws is FAILED',
        () async {
      parts = RuntimeCapabilities(clientActions: {
        'client.readFile': (request) async => throw StateError('taker'),
      });
      actions.dslVersion = '1.5';

      final result = await actions.execute(read(), context);

      expect(result.errorCode, 'FAILED');
      expect(state.get('msg'), 'FAILED');
    });
  });

  group('a channel whose transport fails (08 §8.6.2)', () {
    Future<Object?> codeFor(WidgetTester tester, String version) async {
      final runtime = MCPUIRuntime()
        ..engine.capabilities = BuiltInHostParts.all();
      await tester.runAsync(() => runtime.initialize({
            'type': 'page',
            'version': version,
            'channels': {
              'watch': {
                'type': 'client.watchFile',
                'autoStart': false,
                'params': {'path': '/no/such/file-for-this-test.txt'},
                'onError': {
                  'type': 'state',
                  'action': 'set',
                  'binding': 'channelError',
                  'value': '{{event.code}}',
                },
              },
            },
            'content': {'type': 'text', 'value': 'x'},
          }));
      runtime.setTrustLevel(TrustLevel.full);
      await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
      await tester.runAsync(() async {
        try {
          await runtime.channelManager!.startChannel('watch');
        } catch (_) {
          // The start reports through onError; the throw is not the subject.
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
      return runtime.stateManager.get('channelError');
    }

    testWidgets('1.5: its onError carries the code the host named',
        (tester) async {
      expect(await codeFor(tester, '1.5'), 'NOT_FOUND');
    });

    testWidgets('a page\'s channel is judged by the version its page declares',
        (tester) async {
      final runtime = MCPUIRuntime()
        ..engine.capabilities = BuiltInHostParts.all();
      await tester.runAsync(() => runtime.initialize(
            {
              'type': 'application',
              'version': '1.5',
              'title': 'Versions',
              'initialRoute': '/',
              'routes': {'/': 'ui://pages/home'},
            },
            pageLoader: (String uri) async => {
              'type': 'page',
              'version': '1.4',
              'channels': {
                'watch': {
                  'type': 'client.watchFile',
                  'autoStart': false,
                  'params': {'path': '/no/such/file-for-this-test.txt'},
                  'onError': {
                    'type': 'state',
                    'action': 'set',
                    'binding': 'channelError',
                    'value': 'heard:{{event.code}}',
                  },
                },
              },
              'content': {'type': 'text', 'value': 'home'},
            },
          ));
      runtime.setTrustLevel(TrustLevel.full);
      await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.text('home'), findsOneWidget);
      await tester.runAsync(() async {
        try {
          await runtime.channelManager!.startChannel('watch');
        } catch (_) {
          // The start reports through onError; the throw is not the subject.
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();

      expect(runtime.stateManager.get('channelError'), 'heard:');
    });

    testWidgets('1.4: its onError carries the message alone', (tester) async {
      expect(await codeFor(tester, '1.4'), anyOf(isNull, ''));
    });
  });

  group('with no part', () {
    test('the action fails with UNSUPPORTED and its onError fires', () async {
      final result = await actions.execute(read(), context);

      expect(result.success, isFalse);
      expect(result.errorCode, 'UNSUPPORTED');
      expect(state.get('msg'), 'UNSUPPORTED');
    });

    test('the failure is handed to the host as well', () async {
      final failures = _Failures();
      parts = RuntimeCapabilities(failures: failures);

      await actions.execute(read(), context);

      expect(failures.seen.single.code, 'UNSUPPORTED');
      expect(failures.seen.single.action, 'client.readFile');
      expect(failures.seen.single.handledByDocument, isTrue,
          reason: 'the document declared an onError; the host still hears');
    });

    test('a confirmation with nobody to ask does not perform the action',
        () async {
      final files = _Files();
      parts = RuntimeCapabilities(files: files);

      final result = await actions.execute(read(confirm: true), context);

      expect(result.errorCode, 'UNSUPPORTED');
      expect(files.reads, isEmpty);
    });

    test('opening a URL fails with UNSUPPORTED', () async {
      final result = await actions.execute({
        'type': 'navigation',
        'action': 'openUrl',
        'url': 'https://example.com',
      }, context);

      expect(result.success, isFalse);
      expect(result.errorCode, 'UNSUPPORTED');
    });

    test('a word the document did not supply is empty', () {
      expect(context.word('action.retry'), isEmpty);
      expect(context.wordOrNull('action.retry'), isNull);
    });
  });

  group('with the host\'s part', () {
    test('the host is handed what the document asked for', () async {
      final files = _Files();
      parts = RuntimeCapabilities(files: files);

      final result = await actions.execute(read(), context);

      expect(result.success, isTrue, reason: result.error);
      final request = files.reads.single;
      expect(request.action, 'client.readFile');
      expect(request.permission, 'file.read');
      expect(request.target.path, '/data/a.txt');
    });

    test('what the host refuses is the action\'s error, code and all',
        () async {
      final failures = _Failures();
      final files = _Files()
        ..refuse = const HostError.denied('not this folder');
      parts = RuntimeCapabilities(files: files, failures: failures);

      final result = await actions.execute(read(), context);

      expect(result.errorCode, 'PERMISSION_DENIED');
      expect(result.error, contains('not this folder'));
      expect(failures.seen.single.code, 'PERMISSION_DENIED');
    });

    test('the confirmation is the host\'s to ask, with the document\'s words',
        () async {
      final files = _Files();
      final no = _Confirm(false);
      parts = RuntimeCapabilities(files: files, confirm: no);

      final declined = await actions.execute(read(confirm: true), context);
      expect(no.asked, ['Read it?']);
      expect(declined.errorCode, 'CANCELED');
      expect(files.reads, isEmpty);

      parts = RuntimeCapabilities(files: files, confirm: _Confirm(true));
      final confirmed = await actions.execute(read(confirm: true), context);
      expect(confirmed.success, isTrue, reason: confirmed.error);
    });

    test('a URL is opened by the host', () async {
      final links = _Links();
      parts = RuntimeCapabilities(links: links);

      final result = await actions.execute({
        'type': 'navigation',
        'action': 'openUrl',
        'url': 'https://example.com/a',
      }, context);

      expect(result.success, isTrue, reason: result.error);
      expect(links.opened.single, Uri.parse('https://example.com/a'));
    });

    test('a word comes from the host, in the active locale', () {
      parts = RuntimeCapabilities(words: _Words());

      expect(context.word('action.retry'), startsWith('Erneut'));
      expect(context.word('action.close'), isEmpty,
          reason: 'a key the host has no word for stays empty');
      expect(context.word('action.retry', property: 'Nochmal'), 'Nochmal',
          reason: 'the document\'s own property comes first');
    });
  });

  group('what the runtime draws', () {
    final ref = AssetRef.parse('https://example.com/a.png')!;

    test('is loaded directly where the host supplies no fetch part', () {
      expect(AssetResolver.builtin.imageProviderFor(ref), isA<NetworkImage>());
    });

    test('goes through the fetch part where there is one', () async {
      final fetch = _Fetch();
      final resolver = AssetResolver.builtin.withFetch(fetch);

      expect(resolver.imageProviderFor(ref), isA<HostFetchedImage>());
      expect(await resolver.bytesFor(ref), [1, 2, 3]);
      expect(fetch.fetched.single, Uri.parse('https://example.com/a.png'));
    });

    test('and what the host refuses is not loaded another way', () async {
      final resolver =
          AssetResolver.builtin.withFetch(_Fetch()..refuse = true);

      expect(await resolver.bytesFor(ref), isNull);
    });
  });

  group('what the runtime keeps', () {
    test('is kept through the host\'s storage part', () async {
      final storage = _Storage();
      final cache = CacheManager()..storageSource = () => storage;

      await cache.cacheState('app:one', {'count': 3});

      expect(storage.values.keys, contains('mcp_ui_state_app:one'));

      final next = CacheManager()..storageSource = () => storage;
      await next.loadPersistedState('app:one');
      expect(next.getCachedState('app:one'), {'count': 3});

      await next.clearAll();
      expect(storage.values, isEmpty);
    });

    test('and is held in memory alone where there is no part', () async {
      final cache = CacheManager();

      await cache.cacheState('app:one', {'count': 3});

      expect(cache.getCachedState('app:one'), {'count': 3});
    });
  });

  group('the stock parts', () {
    test('operations() performs without a policy, all() adds one', () {
      final operations = BuiltInHostParts.operations();
      expect(operations.files, isNotNull);
      expect(operations.http, isNotNull);
      expect(operations.permissions, isNull);
      expect(operations.confirm, isNull);
      expect(operations.words, isNull);

      final all = BuiltInHostParts.all();
      expect(all.permissions, isA<BuiltInPolicy>());
      expect(all.confirm, isNotNull);
      expect(all.words?.word('action.retry', const Locale('en')), 'Retry');
    });

    test('a part the host already supplies is kept', () {
      final files = _Files();
      final parts =
          BuiltInHostParts.operations(base: RuntimeCapabilities(files: files));

      expect(parts.files, same(files));
    });
  });
}
