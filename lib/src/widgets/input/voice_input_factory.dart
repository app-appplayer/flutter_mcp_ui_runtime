import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show DslRule, PermissionCategories;

import '../../host/host_gate.dart';
import '../../host/host_parts.dart';
import '../../renderer/render_context.dart';
import '../widget_factory.dart';

/// Factory for `voiceInput`.
///
/// Client Profile rather than Core, and the line is worth restating: picking a
/// file is one act of choosing and the choosing is the consent, while a
/// microphone is a continuous capture of the room including whoever else is in
/// it. There is no composition that reaches it — microphone access is a host
/// capability — which is why the widget exists at all.
class VoiceInputFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    final binding = stringOf(properties['binding'], context);
    final language = context.resolve<String?>(properties['language']);
    final continuous = context.resolve<bool?>(properties['continuous']) ?? false;
    final interim = context.resolve<bool?>(properties['interimResults']) ?? false;
    final maxDuration = context.resolve<num?>(properties['maxDuration'])?.toInt();
    final showWaveform =
        context.resolve<bool?>(properties['showWaveform']) ?? true;
    final enabled = context.resolve<bool?>(properties['enabled']) ?? true;

    void emit(String name, Map<String, dynamic> event) {
      final action = properties[name] as Map<String, dynamic>?;
      if (action == null) return;
      context.actionHandler.execute(
        action,
        context.createChildContext(variables: {'event': event}),
      );
    }

    return _VoiceInput(
      enabled: enabled,
      maxDuration: maxDuration,
      showWaveform: showWaveform,
      listeningLabel: context.word('voiceInput.listening'),
      startTooltip: context.wordOrNull('voiceInput.start'),
      stopTooltip: context.wordOrNull('voiceInput.stop'),
      listen: () => context.hostGate.open(
        HostOperation(
          'voiceInput',
          category: DslRule.microphoneCategory
                  .holds(context.documentScope.dslVersion)
              ? PermissionCategories.microphone
              : null,
          params: {
            if (language != null) 'language': language,
            'continuous': continuous,
            'interimResults': interim,
          },
          scope: context.documentScope,
          userInitiated: true,
          surface: context.liveBuildContext,
        ),
        context.capabilities.speech,
        (speech, request) => speech.listen(
          request,
          SpeechOptions(
            language: language,
            continuous: continuous,
            interimResults: interim,
          ),
        ),
      ),
      onTranscript: (text, isFinal) {
        if (binding != null) context.setValue(binding, text);
        emit('onResult', {'value': text, 'isFinal': isFinal, 'type': 'result'});
      },
      onStart: () => emit('onStart', {'type': 'start'}),
      onEnd: () => emit('onEnd', {'type': 'end'}),
      onError: (error) {
        final failure = error is HostError
            ? error
            : HostError(HostErrorCodes.failed, '$error');
        context.reportFailure(failure.message,
            code: failure.code,
            action: 'voiceInput',
            handledByDocument: properties['onError'] != null,
            error: error);
        emit('onError', {
          'type': 'error',
          'code': failure.code,
          'message': failure.message,
        });
      },
    );
  }
}

class _VoiceInput extends StatefulWidget {
  const _VoiceInput({
    required this.enabled,
    required this.listen,
    required this.showWaveform,
    required this.onTranscript,
    required this.onStart,
    required this.onEnd,
    required this.onError,
    this.maxDuration,
    this.listeningLabel = '',
    this.startTooltip,
    this.stopTooltip,
  });

  /// The control's tooltips, as the host's words part gives them for
  /// `voiceInput.start` and `voiceInput.stop` (spec 12 §12.11); null where
  /// it gives none, and the control then carries no tooltip.
  final String? startTooltip;
  final String? stopTooltip;

  /// The words shown while capturing, as the host's words part gives them for
  /// `voiceInput.listening` (spec 12 §12.11); empty where it gives none.
  final String listeningLabel;

  final bool enabled;

  /// Asks the host for a capture; throws where it has none to give.
  final Future<HostStream<SpeechUpdate>> Function() listen;
  final bool showWaveform;
  final int? maxDuration;
  final void Function(String text, bool isFinal) onTranscript;
  final VoidCallback onStart;
  final VoidCallback onEnd;
  final void Function(Object error) onError;

  @override
  State<_VoiceInput> createState() => _VoiceInputState();
}

class _VoiceInputState extends State<_VoiceInput> {
  /// The capture asked for last. What an earlier one still says is not
  /// this control's any more.
  _Capture? _capture;
  double? _level;

  bool get _listening => _capture?.isLive ?? false;

  @override
  void dispose() {
    _capture?.leave();
    super.dispose();
  }

  Future<void> _start() async {
    final capture = _Capture();
    setState(() {
      _capture = capture;
      _level = null;
    });
    final HostStream<SpeechUpdate> stream;
    try {
      stream = await widget.listen();
      if (stream.ready case final ready?) await ready;
    } catch (error) {
      if (!_owns(capture)) return;
      setState(() => _capture = null);
      widget.onError(error);
      return;
    }
    if (!_owns(capture) || capture.isStopped) {
      unawaited(stream.close().catchError((Object _) {}));
      // Nothing is heard from it, and what it still says goes nowhere.
      stream.events.listen((_) {}, onError: (Object _) {}).cancel();
      if (_owns(capture)) setState(() => _capture = null);
      return;
    }
    capture.stream = stream;
    setState(() {});
    // Fired after the grant, not before.
    widget.onStart();
    capture.updates = stream.events.listen(
      (update) {
        if (!_owns(capture)) return;
        if (update.level case final level? when capture.isLive) {
          setState(() => _level = level.clamp(0, 1).toDouble());
        }
        if (update.text case final text?) {
          widget.onTranscript(text, update.isFinal);
        }
      },
      onError: (Object error) => _over(capture, error: error),
      onDone: () => _over(capture),
      cancelOnError: true,
    );
    if (widget.maxDuration case final most?) {
      // A microphone with no ceiling is a microphone left on.
      capture.ceiling = Timer(Duration(seconds: most), () {
        if (_owns(capture)) unawaited(_stop());
      });
    }
  }

  bool _owns(_Capture capture) => mounted && identical(_capture, capture);

  /// Stops the microphone. What was heard until then still arrives; the
  /// capture is over when its stream is, or when the host has closed it.
  Future<void> _stop() async {
    final capture = _capture;
    if (capture == null || capture.isStopped) return;
    setState(() => capture.isStopped = true);
    capture.ceiling?.cancel();
    final stream = capture.stream;
    if (stream == null) return; // Not open yet; closed as it opens.
    try {
      await stream.close();
    } catch (error) {
      _over(capture, error: error);
      return;
    }
    // What is already on its way is delivered first.
    await Future<void>.value();
    _over(capture);
  }

  void _over(_Capture capture, {Object? error}) {
    if (capture.isOver) return;
    capture.isOver = true;
    capture.ceiling?.cancel();
    unawaited(capture.updates?.cancel());
    if (error != null && !capture.isStopped) {
      unawaited(capture.stream?.close().catchError((Object _) {}));
    }
    if (!_owns(capture)) return;
    setState(() => _capture = null);
    error == null ? widget.onEnd() : widget.onError(error);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          icon: Icon(_listening ? Icons.stop : Icons.mic),
          color: _listening ? scheme.error : null,
          tooltip: _listening ? widget.stopTooltip : widget.startTooltip,
          // While the grant is asked for or a stopped capture winds down
          // there is nothing to press.
          onPressed: !widget.enabled
              ? null
              : _listening
                  ? _stop
                  : _capture == null
                      ? _start
                      : null,
        ),
        // The user's continuous evidence that capture is running; kept even
        // when the waveform is off, because silence about a live microphone is
        // the wrong default.
        if (_listening)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.showWaveform)
                SizedBox(
                  width: 48,
                  height: 16,
                  child: LinearProgressIndicator(
                      value: _level, color: scheme.error),
                ),
              const SizedBox(width: 6),
              Text(widget.listeningLabel,
                  style: TextStyle(color: scheme.error)),
            ],
          ),
      ],
    );
  }
}

/// One capture, from the request to its end.
class _Capture {
  HostStream<SpeechUpdate>? stream;
  StreamSubscription<SpeechUpdate>? updates;
  Timer? ceiling;
  bool isStopped = false;
  bool isOver = false;

  /// Whether the microphone is on.
  bool get isLive => stream != null && !isStopped && !isOver;

  /// The control is gone: the microphone goes off with it, and nobody is
  /// told.
  void leave() {
    ceiling?.cancel();
    unawaited(updates?.cancel());
    final open = isStopped || isOver ? null : stream;
    isStopped = true;
    unawaited(open?.close().catchError((Object _) {}));
  }
}
