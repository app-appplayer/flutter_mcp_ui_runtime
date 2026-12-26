// `voiceInput` — a capture from the request to its end.
//
// The capture is the host's; what the runtime owns is the transcript
// reaching its binding, the events a document listens for, the indicator
// that tells a user the microphone is live, and the maximum duration that
// turns it off again. A microphone with no visible state, or one that keeps
// running past the ceiling the document set, is the failure that matters
// most here — nobody can see it happening.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/capabilities/runtime_capabilities.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/default_widgets.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/host/host_parts.dart';
import 'package:flutter_test/flutter_test.dart';
import '../support/host_parts/built_in_host_parts.dart';

/// A capture the test drives.
class _FakeSession {
  final StreamController<SpeechUpdate> updates =
      StreamController<SpeechUpdate>();
  bool stopped = false;

  HostStream<SpeechUpdate> get stream =>
      HostStream<SpeechUpdate>(updates.stream, () async => stopped = true);
}

/// A host's speech part.
class _FakeSpeech implements SpeechPort {
  final List<_FakeSession> sessions = [];
  final List<HostRequest> requests = [];
  SpeechOptions? options;

  /// What [listen] waits for: the person's answer about the microphone.
  Future<void>? grant;
  Object? refusal;

  @override
  Future<HostStream<SpeechUpdate>> listen(
      HostRequest request, SpeechOptions options) async {
    requests.add(request);
    this.options = options;
    if (grant case final grant?) await grant;
    if (refusal case final refusal?) throw refusal;
    final session = _FakeSession();
    sessions.add(session);
    return session.stream;
  }
}

class _Failures implements FailureSink {
  final List<HostFailure> told = [];

  @override
  void report(HostFailure failure) => told.add(failure);
}

void main() {
  late StateManager stateManager;
  late RenderContext context;

  // The host parts the context reads: the built-in English words, unless a
  // test swaps in a host that supplies none.
  late RuntimeCapabilities parts;

  late _FakeSpeech speech;
  late _Failures failures;

  _FakeSession? session() =>
      speech.sessions.isEmpty ? null : speech.sessions.last;

  setUp(() {
    stateManager = StateManager()..initialize(<String, dynamic>{});
    final registry = WidgetRegistry();
    DefaultWidgets.registerAll(registry);
    final bindingEngine = BindingEngine();
    final actionHandler = ActionHandler();
    speech = _FakeSpeech();
    failures = _Failures();
    parts = BuiltInHostParts.all().copyWith(speech: speech, failures: failures);
    actionHandler.capabilitiesSource = () => parts;
    context = RenderContext(
      renderer: Renderer(
        widgetRegistry: registry,
        bindingEngine: bindingEngine,
        actionHandler: actionHandler,
        stateManager: stateManager,
      ),
      stateManager: stateManager,
      bindingEngine: bindingEngine,
      actionHandler: actionHandler,
      themeManager: ThemeManager.instance,
    );
  });

  Future<void> pump(WidgetTester tester, Map<String, dynamic> definition) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AnimatedBuilder(
          animation: stateManager,
          builder: (_, __) => context.renderer.renderWidget(definition, context),
        ),
      ),
    ));
    await tester.pump();
  }

  Map<String, dynamic> set(String binding, Object? value) => <String, dynamic>{
        'type': 'state',
        'action': 'set',
        'binding': binding,
        'value': value,
      };

  Map<String, dynamic> input({Map<String, dynamic> extra = const {}}) =>
      <String, dynamic>{
        'type': 'voiceInput',
        'binding': 'transcript',
        ...extra,
      };

  Future<void> tapMic(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.mic));
    await tester.pump();
    await tester.pump();
  }

  Future<void> say(WidgetTester tester, String text, {bool isFinal = false}) {
    session()!.updates.add(SpeechUpdate(text: text, isFinal: isFinal));
    return tester.pump();
  }

  group('with no capture to be had', () {
    testWidgets('the control says so rather than doing nothing',
        (tester) async {
      parts = RuntimeCapabilities(failures: failures);
      await pump(tester, input(extra: <String, dynamic>{
        'onStart': set('started', true),
        'onError': set('error', '{{event.code}}: {{event.message}}'),
      }));

      await tapMic(tester);

      expect(stateManager.get<String>('error'), startsWith('UNSUPPORTED: '));
      expect(stateManager.get('started'), isNull);
      expect(find.byIcon(Icons.mic), findsOneWidget);
      expect(failures.told.single.code, 'UNSUPPORTED');
      expect(failures.told.single.action, 'voiceInput');
      expect(failures.told.single.handledByDocument, isTrue);
    });

    testWidgets('a refused microphone arrives at onError', (tester) async {
      speech.refusal = const HostError.denied('no microphone');
      await pump(tester, input(extra: <String, dynamic>{
        'onStart': set('started', true),
        'onError': set('error', '{{event.code}}: {{event.message}}'),
      }));

      await tapMic(tester);

      expect(stateManager.get<String>('error'),
          'PERMISSION_DENIED: no microphone');
      expect(stateManager.get('started'), isNull);
      expect(find.text('Listening'), findsNothing,
          reason: 'showing a live-capture indicator over a session that never '
              'opened tells the user the room is being recorded when it is '
              'not');
      expect(tester.widget<IconButton>(find.byType(IconButton)).onPressed,
          isNotNull,
          reason: 'it can be asked for again');
    });
  });

  group('while the grant is asked for', () {
    testWidgets('nothing says the microphone is live', (tester) async {
      final answer = Completer<void>();
      speech.grant = answer.future;
      await pump(tester,
          input(extra: <String, dynamic>{'onStart': set('started', true)}));
      await tapMic(tester);

      expect(find.text('Listening'), findsNothing);
      expect(stateManager.get('started'), isNull);
      expect(tester.widget<IconButton>(find.byType(IconButton)).onPressed,
          isNull);

      answer.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('Listening'), findsOneWidget);
      expect(stateManager.get('started'), isTrue);
    });

    testWidgets('a page left meanwhile leaves no microphone on',
        (tester) async {
      final answer = Completer<void>();
      speech.grant = answer.future;
      await pump(tester,
          input(extra: <String, dynamic>{'onStart': set('started', true)}));
      await tapMic(tester);
      await tester.pumpWidget(const SizedBox());

      answer.complete();
      await tester.pump();
      await tester.pump();
      expect(session()!.stopped, isTrue);
      expect(stateManager.get('started'), isNull);
      expect(tester.takeException(), isNull);
    });
  });

  group('once capture is running', () {
    testWidgets('the declared options are what the session is opened with',
        (tester) async {
      await pump(tester, input(extra: <String, dynamic>{
        'language': 'ko-KR',
        'continuous': true,
        'interimResults': true,
      }));

      await tapMic(tester);

      final options = speech.options!;
      expect((options.language, options.continuous, options.interimResults),
          ('ko-KR', true, true), reason: 'a dictation field opened in the wrong language transcribes '
          'nonsense, and one opened without interim results shows nothing '
          'until the speaker stops');
      expect(speech.requests.single.action, 'voiceInput');
      expect(speech.requests.single.userInitiated, isTrue);
    });

    testWidgets('the user is told the microphone is live', (tester) async {
      await pump(tester, input(extra: <String, dynamic>{
        'onStart': set('started', true),
      }));

      await tapMic(tester);

      expect(find.text('Listening'), findsOneWidget,
          reason: 'a live microphone with no visible state is the one thing '
              'this control must never be');
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byIcon(Icons.stop), findsOneWidget);
      expect(stateManager.get('started'), isTrue,
          reason: 'onStart fires after the grant, not before');
    });

    testWidgets('the waveform can be turned off, and the words cannot',
        (tester) async {
      await pump(tester, input(extra: <String, dynamic>{
        'showWaveform': false,
      }));

      await tapMic(tester);

      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text('Listening'), findsOneWidget,
          reason: 'silence about a live microphone is the wrong default, so '
              'the label stays even when the waveform is hidden');
    });

    testWidgets('with no words part the live state shows without words',
        (tester) async {
      parts = RuntimeCapabilities(speech: speech);
      await pump(tester, input());

      await tapMic(tester);

      expect(find.text('Listening'), findsNothing);
      expect(find.byIcon(Icons.stop), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });

    testWidgets('a transcript lands at its binding, and is reported',
        (tester) async {
      await pump(tester, input(extra: <String, dynamic>{
        'onResult': set('lastFinal', '{{event.isFinal}}'),
      }));
      await tapMic(tester);

      await say(tester, 'hello th');
      expect(stateManager.get<String>('transcript'), 'hello th',
          reason: 'an interim transcript is what makes dictation feel live; '
              'holding it back until the speaker stops is the same as having '
              'no interim results at all');
      expect(stateManager.get('lastFinal'), isFalse);

      await say(tester, 'hello there', isFinal: true);
      expect(stateManager.get<String>('transcript'), 'hello there');
      expect(stateManager.get('lastFinal'), isTrue);
    });

    testWidgets('a pad with no binding still reports through its event',
        (tester) async {
      await pump(tester, <String, dynamic>{
        'type': 'voiceInput',
        'onResult': set('heard', '{{event.value}}'),
      });
      await tapMic(tester);

      await say(tester, 'hello', isFinal: true);

      expect(stateManager.get<String>('heard'), 'hello');
    });

    testWidgets('tapping stop ends the session and takes the indicator down',
        (tester) async {
      await pump(tester, input());
      await tapMic(tester);

      await tester.tap(find.byIcon(Icons.stop));
      await tester.pump();

      expect(session()!.stopped, isTrue,
          reason: 'a stop that only changes the icon leaves the microphone '
              'open for the life of the page');
      expect(find.text('Listening'), findsNothing);
      expect(find.byIcon(Icons.mic), findsOneWidget);
    });

    testWidgets('a session that ends on its own is reported and cleared',
        (tester) async {
      await pump(tester, input(extra: <String, dynamic>{
        'onEnd': set('ended', true),
      }));
      await tapMic(tester);

      unawaited(session()!.updates.close());
      await tester.pump();
      await tester.pump();

      expect(stateManager.get('ended'), isTrue);
      expect(find.text('Listening'), findsNothing,
          reason: 'a browser that closes the session on silence leaves the '
              'indicator up unless the widget hears about it');
    });

    testWidgets('an error mid-capture ends it rather than leaving it live',
        (tester) async {
      await pump(tester, input(extra: <String, dynamic>{
        'onError': set('error', '{{event.message}}'),
      }));
      await tapMic(tester);

      session()!.updates.addError(
          const HostError(HostErrorCodes.failed, 'no-speech'));
      await tester.pump();
      await tester.pump();

      expect(stateManager.get<String>('error'), 'no-speech');
      expect(find.text('Listening'), findsNothing);
    });

    testWidgets('the declared maximum duration turns the microphone off',
        (tester) async {
      await pump(tester, input(extra: <String, dynamic>{'maxDuration': 5}));
      await tapMic(tester);

      expect(find.text('Listening'), findsOneWidget);

      await tester.pump(const Duration(seconds: 6));

      expect(session()!.stopped, isTrue,
          reason: 'a microphone with no ceiling is a microphone left on');
      expect(find.text('Listening'), findsNothing);
    });

    testWidgets('a ceiling belongs to the capture it was set for',
        (tester) async {
      await pump(tester, input(extra: <String, dynamic>{'maxDuration': 5}));
      await tapMic(tester);
      await tester.pump(const Duration(seconds: 4));
      await tester.tap(find.byIcon(Icons.stop));
      await tester.pumpAndSettle();

      await tapMic(tester);
      await tester.pump(const Duration(seconds: 2));
      expect(session()!.stopped, isFalse,
          reason: 'the first ceiling has passed and is not the second one\'s');
      expect(speech.sessions, hasLength(2));

      await tester.pump(const Duration(seconds: 4));
      expect(session()!.stopped, isTrue);
    });

    testWidgets('what was heard before the stop still arrives, and one end',
        (tester) async {
      await pump(tester, input(extra: <String, dynamic>{
        'onEnd': {'type': 'state', 'action': 'increment', 'binding': 'ends'},
      }));
      await tapMic(tester);

      session()!.updates.add(const SpeechUpdate(text: 'last', isFinal: true));
      await tester.tap(find.byIcon(Icons.stop));
      await tester.pumpAndSettle();

      expect(stateManager.get<String>('transcript'), 'last');
      expect(stateManager.get('ends'), 1);
    });

    testWidgets('leaving the page turns the microphone off without a word',
        (tester) async {
      await pump(tester,
          input(extra: <String, dynamic>{'onEnd': set('ended', true)}));
      await tapMic(tester);

      await tester.pumpWidget(const SizedBox());
      session()!.updates.add(const SpeechUpdate(text: 'late'));
      await tester.pump();

      expect(session()!.stopped, isTrue);
      expect(stateManager.get('transcript'), isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the level the host measures is drawn', (tester) async {
      await pump(tester, input());
      await tapMic(tester);
      double? level() => tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value;
      expect(level(), isNull);

      session()!.updates.add(const SpeechUpdate(level: 0.4));
      await tester.pump();
      expect(level(), 0.4);
      expect(stateManager.get('transcript'), isNull);
    });

    testWidgets('a disabled control cannot be started at all', (tester) async {
      await pump(tester, input(extra: <String, dynamic>{'enabled': false}));

      final button = tester.widget<IconButton>(find.byType(IconButton));
      expect(button.onPressed, isNull);
    });
  });
}
