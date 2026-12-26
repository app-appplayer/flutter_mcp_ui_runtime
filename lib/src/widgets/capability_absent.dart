import 'package:flutter/widgets.dart';

import '../host/host_parts.dart';
import '../actions/dispatch_origin.dart';
import '../capabilities/runtime_capabilities.dart';
import '../renderer/render_context.dart';

/// Draws nothing, and reports once that the behaviour this widget declares is
/// not available here. The space the document declared (`width` / `height`)
/// stays reserved, so the page lays out the same with or without the
/// capability.
///
/// A widget, not a bare `SizedBox`, because the report has to happen **after**
/// the frame: firing the document's action during build throws, and catching
/// that throw quietly would lose the failure a second time.
///
/// Shared rather than copied into each factory: the widgets that need it
/// (`map`, `lottieAnimation`, `mediaPlayer`, `webView`, `pdfViewer`) must all
/// behave identically here, and four near-copies is how one of them ends up
/// drawing something again.
class CapabilityAbsent extends StatefulWidget {
  const CapabilityAbsent({
    super.key,
    required this.capability,
    required this.onError,
    required this.renderContext,
    this.width,
    this.height,
  });

  final RuntimeCapability capability;

  /// The declared size, kept as empty space.
  final double? width;
  final double? height;

  /// The document's declared error action, if it wrote one.
  final Map<String, dynamic>? onError;

  final RenderContext renderContext;

  @override
  State<CapabilityAbsent> createState() => _CapabilityAbsentState();
}

class _CapabilityAbsentState extends State<CapabilityAbsent> {
  @override
  void initState() {
    super.initState();
    final onError = widget.onError;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final failure = CapabilityUnavailable(widget.capability);
      widget.renderContext.reportFailure(
        failure.toString(),
        code: HostErrorCodes.unsupported,
        action: widget.capability.name,
        handledByDocument: onError != null,
        error: failure,
      );
      if (onError == null) return;
      final child = widget.renderContext.createChildContext(
        variables: {
          'event': {
            'code': 'CAPABILITY_UNAVAILABLE',
            'message': failure.toString(),
            // Widget-level errors are spelled `event.error` in the widget
            // sections of the spec; both are carried so a document written
            // against either reads the same failure.
            'error': failure.toString(),
          },
        },
      );
      DispatchOrigin.run(DispatchOrigin.runtime,
          () => widget.renderContext.actionHandler.execute(onError, child));
    });
  }

  @override
  Widget build(BuildContext context) =>
      SizedBox(width: widget.width ?? 0, height: widget.height ?? 0);
}

/// Draws nothing in the space a widget declared, and reports once why the
/// widget is not drawn: to the document's `onError` where it wrote one, and
/// to the host's failure part either way.
///
/// What the runtime cannot do is not a string of the layout (spec 12
/// §12.11): it goes to `onError` and the diagnostic channel. The report
/// happens after the frame, because firing the document's action during
/// build throws.
class Undrawn extends StatefulWidget {
  const Undrawn({
    super.key,
    required this.message,
    required this.action,
    required this.renderContext,
    this.onError,
    this.width,
    this.height,
  });

  /// What could not be done, for `onError` and the host.
  final String message;

  /// The widget type that could not be drawn.
  final String action;

  /// The declared size, kept as empty space.
  final double? width;
  final double? height;

  /// The document's declared error action, if it wrote one.
  final Map<String, dynamic>? onError;

  final RenderContext renderContext;

  @override
  State<Undrawn> createState() => _UndrawnState();
}

class _UndrawnState extends State<Undrawn> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final onError = widget.onError;
      widget.renderContext.reportFailure(
        widget.message,
        action: widget.action,
        handledByDocument: onError != null,
      );
      if (onError == null) return;
      final child = widget.renderContext.createChildContext(
        variables: {
          'event': {
            'type': 'error',
            'message': widget.message,
            'error': widget.message,
          },
        },
      );
      DispatchOrigin.run(DispatchOrigin.runtime,
          () => widget.renderContext.actionHandler.execute(onError, child));
    });
  }

  @override
  Widget build(BuildContext context) =>
      SizedBox(width: widget.width, height: widget.height);
}

/// Draws [child] and tells the host once why what the document asked for is
/// not drawn. Used where the document says what stands in its place; the
/// report happens after the frame.
class ToldFailure extends StatefulWidget {
  const ToldFailure({
    super.key,
    required this.message,
    required this.action,
    required this.renderContext,
    required this.child,
    this.code,
    this.error,
    this.handledByDocument = false,
  });

  final String message;
  final String action;
  final String? code;
  final Object? error;
  final bool handledByDocument;
  final RenderContext renderContext;
  final Widget child;

  @override
  State<ToldFailure> createState() => _ToldFailureState();
}

class _ToldFailureState extends State<ToldFailure> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.renderContext.reportFailure(
        widget.message,
        code: widget.code,
        action: widget.action,
        handledByDocument: widget.handledByDocument,
        error: widget.error,
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Routes a hosted surface's events to the actions the document declared. An
/// error is the host's to know of whether or not the document handles it.
SurfaceEvents surfaceEventsFor(
  Map<String, dynamic> properties,
  RenderContext context,
) =>
    SurfaceEvents((name, payload) {
      final action = properties[name];
      if (name == 'onError') {
        final message = payload['message'] ?? payload['error'];
        context.reportFailure(
          message == null ? 'The surface reported an error' : '$message',
          code: payload['code'] is String ? payload['code'] as String : null,
          action: properties['type'] is String
              ? properties['type'] as String
              : null,
          handledByDocument: action is Map,
          error: payload,
        );
      }
      if (action is! Map) return;
      final child = context.createChildContext(variables: {'event': payload});
      context.actionHandler.execute(Map<String, dynamic>.from(action), child);
    });

/// Bytes for asset forms a platform surface cannot fetch itself — the same
/// reader that already makes `bundle://` images work.
SurfaceAssets surfaceAssetsFor(RenderContext context) =>
    SurfaceAssets((ref) => context.assetResolver.bytesFor(ref));
