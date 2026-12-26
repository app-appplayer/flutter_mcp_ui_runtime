import 'package:flutter/material.dart';
import '../widget_factory.dart';
import '../../renderer/render_context.dart';

/// Factory for creating error boundary widgets (WC-10)
///
/// Wraps child content with error handling, displaying a fallback
/// widget when an error occurs during rendering.
class ErrorBoundaryFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final child = definition['content'] ?? definition['child'];
    final fallback = definition['fallback'];
    final onError = actionOf(definition['onError'], context);

    if (child == null) {
      return const SizedBox.shrink();
    }

    return _ErrorBoundaryWidget(
      child: child,
      fallback: fallback,
      onError: onError,
      context: context,
    );
  }
}

class _ErrorBoundaryWidget extends StatefulWidget {
  final dynamic child;
  final dynamic fallback;
  final Map<String, dynamic>? onError;
  final RenderContext context;

  const _ErrorBoundaryWidget({
    required this.child,
    this.fallback,
    this.onError,
    required this.context,
  });

  @override
  State<_ErrorBoundaryWidget> createState() => _ErrorBoundaryWidgetState();
}

class _ErrorBoundaryWidgetState extends State<_ErrorBoundaryWidget> {
  bool _hasError = false;

  @override
  Widget build(BuildContext context) {
    if (_hasError) {
      // Render fallback widget if provided. The onError action was already
      // dispatched once in the post-frame callback that flipped _hasError
      // by design, so it must not fire again on every rebuild.
      if (widget.fallback != null) {
        try {
          // Rethrowing form: the renderer's own inline error card would
          // satisfy this render, so a fallback that itself fails would draw
          // the card instead of the default surface below — and this catch
          // would never run.
          return widget.context.renderer
              .renderWidgetRethrowingErrors(widget.fallback, widget.context);
        } catch (_) {
          // If fallback also fails, show default error UI
        }
      }

      // With no fallback declared the boundary draws nothing in the child's
      // place (spec 02 §2.13.12); the failure went to `onError` and the host.
      return const SizedBox.shrink();
    }

    // Wrap child rendering in error catching.
    //
    // Rethrowing form, for the same reason as the fallback above: the renderer
    // answers a failed build with its own inline card, so this catch — and
    // with it the fallback, the default surface and `onError` — was
    // unreachable from any document.
    try {
      return widget.context.renderer
          .renderWidgetRethrowingErrors(widget.child, widget.context);
    } catch (e, st) {
      // Schedule state update on next frame to avoid build-during-build,
      // and dispatch onError once with the canonical
      // `event` variable (`event.error` / `event.stack`).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _hasError = true;
        });
        // Every failure is handed to the host, handled by the document or
        // not (spec 06 §6.6.7).
        widget.context.reportFailure(e.toString(),
            action: 'errorBoundary',
            handledByDocument:
                widget.onError != null || widget.fallback != null,
            error: e,
            stackTrace: st);
        if (widget.onError != null) {
          final eventContext = widget.context.createChildContext(
            variables: {
              'event': {
                'error': e.toString(),
                'stack': st.toString(),
              },
            },
          );
          widget.context.actionHandler.execute(widget.onError!, eventContext);
        }
      });
      return const SizedBox.shrink();
    }
  }
}
