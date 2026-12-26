import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../renderer/render_context.dart';
import '../widget_factory.dart';

/// Factory for ErrorRecovery widgets (v1.1)
/// Provides error-type-specific recovery handlers
class ErrorRecoveryWidgetFactory extends WidgetFactory {
  @override
  bool get appliesCommonInside => true;

  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    final child = properties['child'] as Map<String, dynamic>?;
    final handlers = properties['handlers'] as Map<String, dynamic>? ?? {};
    final fallback = properties['fallback'] as Map<String, dynamic>?;
    final onError = actionOf(properties['onError'], context);
    final showDetails =
        context.resolve<bool>(properties['showDetails'] ?? false);

    return _ErrorRecoveryWidget(
      childDefinition: child,
      handlers: handlers,
      fallbackDefinition: fallback,
      onError: onError,
      showDetails: showDetails,
      properties: properties,
      context: context,
      factory: this,
    );
  }
}

class _ErrorRecoveryWidget extends StatefulWidget {
  final Map<String, dynamic>? childDefinition;
  final Map<String, dynamic> handlers;
  final Map<String, dynamic>? fallbackDefinition;
  final Map<String, dynamic>? onError;
  final bool showDetails;
  final Map<String, dynamic> properties;
  final RenderContext context;
  final WidgetFactory factory;

  const _ErrorRecoveryWidget({
    this.childDefinition,
    required this.handlers,
    this.fallbackDefinition,
    this.onError,
    required this.showDetails,
    required this.properties,
    required this.context,
    required this.factory,
  });

  @override
  State<_ErrorRecoveryWidget> createState() => _ErrorRecoveryWidgetState();
}

class _ErrorRecoveryWidgetState extends State<_ErrorRecoveryWidget> {
  // `_errorType` retained for `handlers` map routing (Dart runtime type
  // string — orthogonal to the `event` payload below).
  String? _errorType;
  String? _errorMessage;
  String? _errorStack;
  bool _hasError = false;

  @override
  Widget build(BuildContext context) {
    if (_hasError) {
      return _buildErrorUI();
    }

    // Try to render child
    if (widget.childDefinition != null) {
      try {
        // Rethrowing form: the renderer's own inline error card would satisfy
        // the render and leave this catch — and with it `handlers`,
        // `fallback` and `onError` — permanently unreachable.
        final child = widget.context.renderer.renderWidgetRethrowingErrors(
            widget.childDefinition!, widget.context);
        return widget.factory
            .applyCommonWrappers(child, widget.properties, widget.context);
      } catch (e, st) {
        _errorType = e.runtimeType.toString();
        _errorMessage = e.toString();
        _errorStack = st.toString();
        _hasError = true;

        // Execute onError action with the canonical `event`
        // variable (`event.error` / `event.stack`).
        //
        // Deferred to after the frame: this runs inside build(), and almost
        // every useful onError writes state — which marks a listening ancestor
        // dirty mid-build and throws. Reporting the failure must not itself be
        // a second failure.
        // Every failure is handed to the host, handled by the document or
        // not (spec 06 §6.6.7).
        widget.context.reportFailure(e.toString(),
            action: 'errorRecovery',
            handledByDocument: widget.onError != null ||
                widget.fallbackDefinition != null ||
                widget.handlers.isNotEmpty,
            error: e,
            stackTrace: st);
        if (widget.onError != null) {
          final message = _errorMessage;
          final stack = _errorStack;
          SchedulerBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final eventContext = widget.context.createChildContext(
              variables: {
                'event': {
                  'error': message,
                  'stack': stack,
                },
              },
            );
            widget.context.actionHandler.execute(widget.onError!, eventContext);
          });
        }

        return _buildErrorUI();
      }
    }

    return const SizedBox.shrink();
  }

  Widget _buildErrorUI() {
    // Check for type-specific handler
    if (_errorType != null && widget.handlers.containsKey(_errorType)) {
      final handler = widget.handlers[_errorType];
      if (handler is Map<String, dynamic>) {
        final handlerWidget = handler['widget'] as Map<String, dynamic>?;
        if (handlerWidget != null) {
          return widget.context.renderer
              .renderWidget(handlerWidget, widget.context);
        }
      }
    }

    // Check for fallback
    if (widget.fallbackDefinition != null) {
      return widget.context.renderer
          .renderWidget(widget.fallbackDefinition!, widget.context);
    }

    // With no fallback declared, what remains is what the document asked
    // for by choosing this widget: the detail where `showDetails` is set,
    // and the retry control. Its word comes from the host (spec 12 §12.11);
    // the runtime assembles no error screen of its own.
    final cs = Theme.of(context).colorScheme;
    final retry = widget.context.word('action.retry');
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.showDetails && _errorMessage != null)
          Text(
            _errorMessage!,
            style: TextStyle(fontSize: 12, color: cs.error),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        TextButton.icon(
          onPressed: () {
            setState(() {
              _hasError = false;
              _errorType = null;
              _errorMessage = null;
              _errorStack = null;
            });
          },
          icon: const Icon(Icons.refresh),
          label: Text(retry),
        ),
      ],
    );
  }
}
