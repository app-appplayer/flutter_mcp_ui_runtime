import 'package:flutter/material.dart';

/// The platform's back for an application drawn inside the host's own.
///
/// The application has a navigator of its own. The host's is asked first when
/// the person goes back, so it is told while this one has a page to return
/// to, and that page goes first. On the root route the host's own navigation
/// decides, as for any of its screens.
class HostBack extends StatefulWidget {
  const HostBack({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  /// The navigator of the application.
  final GlobalKey<NavigatorState> navigatorKey;

  final Widget child;

  /// What the application's own `MaterialApp` does with news of its navigator
  /// in [context]: it hands it to the host's navigator where there is one.
  /// Null leaves it to tell the platform, as the outermost application does.
  static bool Function(NavigationNotification)? notifierIn(
          BuildContext context) =>
      Navigator.maybeOf(context) == null ? null : (_) => false;

  @override
  State<HostBack> createState() => _HostBackState();
}

class _HostBackState extends State<HostBack> {
  bool _returns = false;

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
        // One the host keeps out of sight (an unselected tab) holds nothing.
        canPop: !_returns ||
            !Visibility.of(context) ||
            !TickerMode.of(context),
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) widget.navigatorKey.currentState?.maybePop();
        },
        child: NotificationListener<NavigationNotification>(
          onNotification: (notification) {
            if (notification.canHandlePop != _returns) {
              setState(() => _returns = notification.canHandlePop);
            }
            return false;
          },
          child: widget.child,
        ),
      );
}
