import '../events/page_events.dart';
import '../services/navigation_service.dart';
import '../form_factor/form_factor.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' show DslRule;
import '../actions/action_handler.dart';
import '../resources/resource_set.dart';
import '../state/computed_manager.dart';
import '../state/state_manager.dart';
import '../host/document_scope.dart';
import '../models/ui_definition.dart';
import '../runtime/runtime_engine.dart';
import '../runtime/lifecycle_manager.dart';
import '../runtime/lifecycle_runner.dart';
import '../renderer/render_context.dart';
import '../renderer/renderer.dart';
import 'page_activity_scope.dart';

/// Provides a page-specific state scope for multi-page applications
class PageStateScope extends InheritedNotifier<PageStateNotifier> {
  final PageDefinition pageDefinition;
  final String routePath;
  final RuntimeEngine runtimeEngine;

  PageStateScope({
    super.key,
    required this.pageDefinition,
    required this.routePath,
    required this.runtimeEngine,
    required super.child,
  }) : super(
          notifier: PageStateNotifier(pageDefinition.initialState ?? {}),
        );

  /// Get the page state map
  Map<String, dynamic> get pageState => notifier!.state;

  static PageStateScope? of(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<PageStateScope>();
  }
}

/// Notifier for page state changes
class PageStateNotifier extends ChangeNotifier {
  final Map<String, dynamic> _state;

  PageStateNotifier(Map<String, dynamic> initialState)
      : _state = Map<String, dynamic>.from(initialState);

  Map<String, dynamic> get state => _state;

  void updateState(String key, dynamic value) {
    _state[key] = value;
    notifyListeners();
  }

  void updateAll(Map<String, dynamic> updates) {
    _state.addAll(updates);
    notifyListeners();
  }
}

/// Widget that renders a single page
class MCPPageWidget extends StatefulWidget {
  final PageDefinition pageDefinition;
  final RuntimeEngine runtimeEngine;

  const MCPPageWidget({
    super.key,
    required this.pageDefinition,
    required this.runtimeEngine,
    this.routePath,
    this.isActive = true,
  });

  /// The route this page was opened at, parameters included: what names it
  /// among the pages of its application.
  final String? routePath;

  /// Whether this page is the one currently shown.
  ///
  /// A shell that keeps its pages alive (a tab bar, a rail, a bottom bar)
  /// leaves every visited page mounted and shows one of them, so no route
  /// changes and `RouteAware` hears nothing. Flipping this is that shell's
  /// report of the same event `didPushNext` / `didPopNext` reports for a
  /// pushed route — and it is why leaving a tab is `onPause` rather than the
  /// `onUnmount` → `onDestroy` it used to be.
  final bool isActive;

  @override
  State<MCPPageWidget> createState() => _MCPPageWidgetState();

  /// The scope of the page that [context] sits in; null outside a page. The
  /// page's own context counts as inside it: the page renders its content
  /// with it.
  static DocumentScope? scopeOf(BuildContext context) {
    final own = context is StatefulElement ? context.state : null;
    final page = own is _MCPPageWidgetState
        ? own
        : context.findAncestorStateOfType<_MCPPageWidgetState>();
    return page?._scope;
  }
}

class _MCPPageWidgetState extends State<MCPPageWidget>
    with RouteAware, AutomaticKeepAliveClientMixin {
  // TabBarView disposes children that scroll out of view. That is right for a
  // list and wrong for a page: a swipe to the next tab and back would rebuild
  // the one behind, re-running `onInit` and everything it fetches. Kept alive,
  // the swipe back is the same instance — which is what makes `onPause` /
  // `onResume` mean anything here.
  @override
  bool get wantKeepAlive => true;

  /// Where what this page starts comes from.
  DocumentScope get _scope {
    final page = widget.pageDefinition;
    return widget.runtimeEngine.actionHandler.documentScope.page(
      route: page.route,
      dslVersion: page.declaredVersion,
      declaration: page.permissions,
      owner: this,
      state: _pageState,
      resources: _resources,
    );
  }

  /// The resources the page declares (03 §3.5.6); null where it declares
  /// none and reads its application's alone.
  ResourceSet? _resources;

  /// The page's own state (01 §1.6.1); null where the document's version
  /// has the page share its application's (01 §1.7.5.1).
  PageState? _pageState;

  /// The page's `computed` values and `watchers` (03 §3.8, §3.9).
  ComputedManager? _computed;

  /// Names the page among the pages of its application.
  String get _stateKey =>
      widget.routePath ?? widget.pageDefinition.route ?? '';

  /// The state the page reads.
  StateManager get _state => _pageState ?? widget.runtimeEngine.stateManager;

  /// Draws the page again when its own state changed; a change heard while
  /// the tree is being built is drawn in the next frame.
  void _onStateChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    // A locale change redraws the page (§12.6): every `{{i18n.*}}` binding
    // in it is resolved again on the rebuild.
    widget.runtimeEngine.i18nManager.addListener(_onLocaleChanged);
    // The page's first frame reads its initial state; values the
    // application's state already holds stay.
    final engine = widget.runtimeEngine;
    final initial = widget.pageDefinition.initialState;
    if (DslRule.pageState.holds(_scope.dslVersion)) {
      // A page opened again has what it held; `state.initial` is where it
      // starts the first time (01 §1.6.1).
      final kept = engine.takePageState(_stateKey);
      _pageState = PageState(engine.stateManager, initial: kept ?? initial)
        ..addListener(_onStateChanged);
      engine.addStateHolder(_handIn);
    } else if (initial != null) {
      _seeded = engine.stateManager.seed(initial);
    }
    _computed = ComputedManager(
      stateManager: _state,
      bindingEngine: engine.bindingEngine,
      themeManager: engine.themeManager,
    )..declareComputed(widget.pageDefinition.state);
    final declared = ResourceSet(
      widget.pageDefinition.resources,
      contextOf: () =>
          engine.renderer.createRootContext(null)..documentScope = _scope,
      parent: engine.actionHandler.resources,
      serverId: engine.actionHandler.serverId,
      within: engine.actionHandler.resourceSets,
    );
    if (!declared.isEmpty) _resources = declared;
    // What tells others of the page waits for the frame: a listener may not
    // redraw during a build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initializePage();
    });
  }

  void _onLocaleChanged() {
    if (mounted) setState(() {});
  }

  /// Hands the runtime what the page holds now, for a host that reads
  /// everything the application holds ([RuntimeEngine.snapshotState]).
  void _handIn() {
    final state = _pageState;
    if (state != null) {
      widget.runtimeEngine.keepPageState(_stateKey, state.ownState());
    }
  }

  @override
  void didUpdateWidget(MCPPageWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive == widget.isActive) return;
    _active.value = widget.isActive;
    if (widget.isActive) _declareChannels(opened: false);
    unawaited(widget.isActive
        ? (_runner?.resume() ?? Future<void>.value())
        : (_runner?.pause() ?? Future<void>.value()));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // `onPause` / `onResume` describe a page that loses focus
    // *without* being destroyed, and a page covered by a pushed route is
    // exactly that: its element stays in the tree, so `dispose` never runs
    // and nothing else reports the change. `RouteAware` is the framework's
    // own answer to that question, so the hooks ride on it rather than on a
    // second mechanism.
    final route = ModalRoute.of(context);
    if (route is ModalRoute<void>) {
      // The runtime's own observer watches the navigator it drew; a host that
      // builds its own navigator around the routes watches with the shared
      // one. An observer only reports routes in the navigator it watches, so
      // subscribing to both never doubles a report.
      widget.runtimeEngine.routeObserver.subscribe(this, route);
      NavigationService.instance.routeObserver.subscribe(this, route);
    }
  }

  /// Another route was pushed over this page — it stays mounted.
  @override
  void didPushNext() {
    _active.value = false;
    unawaited(_runner?.pause() ?? Future<void>.value());
  }

  /// The route above this page was popped — this instance is visible again,
  /// and it is the *same* instance, which is what separates this from the
  /// `onInit` a replaced page gets on its next visit.
  @override
  void didPopNext() {
    _active.value = true;
    _declareChannels(opened: false);
    unawaited(_runner?.resume() ?? Future<void>.value());
  }

  /// Seeds page state and channels, then runs the page's own lifecycle.
  ///
  /// The routed page used to run `onEnter` and `onMount` and nothing else — so
  /// a page written the documented way (subscribe in `onReady`, release
  /// in `onDestroy`) initialized its state and then sat there, while the very
  /// same document streamed correctly when embedded. Hook order now comes from
  /// [LifecycleRunner], the same one every other mount site uses.
  void _initializePage() {
    widget.runtimeEngine.stateManager.announce(_seeded);
    _seeded = const [];
    // Watchers run actions, so they start with the page's hooks and not
    // while it is being built.
    final computed = _computed;
    if (computed != null && mounted) {
      computed.declareWatchers(widget.pageDefinition.state,
          contextOf: () => widget.runtimeEngine.renderer
              .createRootContext(null)
            ..documentScope = _scope);
    }

    widget.runtimeEngine.reportDeclarationProblems(
        widget.pageDefinition.permissionProblems,
        scope: _scope);
    // The host hears of the page before the page's channels start: what
    // the declaration asks for up front is asked first, and a channel that
    // starts on its own meets the answer (08 §8.4.4).
    if (mounted) {
      widget.runtimeEngine.notifyPageOpened(_scope, context);
    }

    if (mounted) _resources?.mount();

    if (mounted) {
      widget.runtimeEngine.startDeclaredChannels();
      _declareChannels(opened: true);
    }

    _runner = LifecycleRunner(
      lifecycle: widget.pageDefinition.lifecycleDefinition,
      label: 'page',
      owner: this,
      runs: widget.runtimeEngine.actionHandler.runs,
      execute: (action, hook) =>
          widget.runtimeEngine.lifecycle.executeLifecycleHooks(
        _eventFor(hook),
        <dynamic>[action],
        scope: _scope,
      ),
    );
    unawaited(_runner!.mount());

    // An application opened on an inner route builds the pages under it with
    // it: they are covered from the start, and no push reports it.
    if (mounted && ModalRoute.of(context)?.isCurrent == false) {
      _active.value = false;
      unawaited(_runner!.pause());
    }
  }

  /// Declares the page's channels in its name and starts those that start on
  /// their own: all of them when the page is [opened], and when it is back
  /// on screen those another page had declared differently meanwhile.
  void _declareChannels({required bool opened}) {
    final channels = widget.pageDefinition.channels;
    if (channels == null || channels.isEmpty || _runner == null && !opened) {
      return;
    }
    final manager = widget.runtimeEngine.channelManager;
    final registered = manager.declareChannels(channels, scope: _scope);
    manager.startDeclared(opened ? channels.keys : registered);
  }

  /// The hook's own event, so a listener registered for it actually hears it.
  static LifecycleEvent _eventFor(String hook) {
    switch (hook) {
      case 'onInit':
        return LifecycleEvent.initialize;
      case 'onMount':
        return LifecycleEvent.mount;
      case 'onReady':
        return LifecycleEvent.ready;
      case 'onPause':
        return LifecycleEvent.pause;
      case 'onResume':
        return LifecycleEvent.resume;
      case 'onUnmount':
        return LifecycleEvent.unmount;
      case 'onDestroy':
        return LifecycleEvent.destroy;
    }
    return LifecycleEvent.mount;
  }

  LifecycleRunner? _runner;

  /// Keys of the page's initial state written for its first frame, which
  /// the rest of the application has not been told of yet.
  List<String> _seeded = const [];

  /// Published to the subtree so instance-level `lifecycle` blocks and
  /// embedded views can follow the page they are in.
  final ValueNotifier<bool> _active = ValueNotifier<bool>(true);

  @override
  void dispose() {
    widget.runtimeEngine.i18nManager.removeListener(_onLocaleChanged);
    widget.runtimeEngine.routeObserver.unsubscribe(this);
    NavigationService.instance.routeObserver.unsubscribe(this);
    _active.dispose();
    // The runner ends what this page started, then fires onUnmount →
    // onDestroy; a runtime being destroyed has asked it already. `onPause` is not part
    // of it: this page is being destroyed, and that hook is defined as
    // losing focus *without* being destroyed. It is not
    // awaited: dispose cannot be async, and a hook that releases a
    // subscription must still be given the chance to run.
    //
    // The page's channels are released after it: a hook may still read or
    // send on one, and their callbacks do not run while the tree is locked.
    final channels = widget.runtimeEngine.channelManager;
    final runs = widget.runtimeEngine.actionHandler.runs;
    final runner = _runner;
    if (runner == null) runs.endOwnedBy(this);
    final hooks = runner?.unmount() ?? Future<void>.value();
    runs.leaving(hooks);
    // The page's state goes after its hooks, which may still read it.
    final computed = _computed;
    final state = _pageState?..removeListener(_onStateChanged);
    // A page's state lasts as long as its application runs (01 §1.6.1):
    // what it holds waits for the page to be opened again. It is kept now,
    // for a page opened again before the hooks are done, and again after
    // the hooks, which may still write it.
    final engine = widget.runtimeEngine;
    final stateKey = _stateKey;
    engine.removeStateHolder(_handIn);
    final keeps = state != null && engine.isRunning;
    if (keeps) engine.keepPageState(stateKey, state.ownState());
    // Nothing that arrives for the page is applied from here on.
    _resources?.dispose();
    unawaited(hooks.then((_) {
      channels.releaseDeclaredBy(this);
      computed?.dispose();
      if (keeps && engine.keepsPageState(stateKey)) {
        engine.keepPageState(stateKey, state.ownState());
      }
      state?.dispose();
    }));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context); // AutomaticKeepAliveClientMixin
    // A page's own `responsive.formFactor` is the first rung of §14.1.3:
    // the page draws from below the scope so its values and widgets read it.
    final pin = widget.pageDefinition.formFactorPin;
    final page = PageEvents(
      declared: widget.pageDefinition.events,
      contextOf: _contextAt,
      child: Builder(builder: _buildPage),
    );
    if (pin == null) return page;
    return FormFactorScope(formFactor: pin, child: page);
  }

  /// A render context of the page, with a BuildContext for state resolution.
  RenderContext _contextAt(BuildContext context) => RenderContext(
      renderer: widget.runtimeEngine.renderer,
      stateManager: widget.runtimeEngine.stateManager,
      bindingEngine: widget.runtimeEngine.bindingEngine,
      actionHandler: widget.runtimeEngine.actionHandler,
      themeManager: widget.runtimeEngine.themeManager,
      i18nManager: widget.runtimeEngine.i18nManager,
      buildContext: context,
      engine: widget.runtimeEngine,
    )..documentScope = _scope;

  Widget _buildPage(BuildContext context) {
    final renderContext = _contextAt(context);

    final body = widget.runtimeEngine.renderer.renderWidget(
      widget.pageDefinition.content,
      renderContext,
    );

    // Every page gets its own Scaffold so the Flutter pipeline always
    // has a DefaultTextStyle / Material ancestor for the widget tree.
    // Without this, Text widgets draw with `DefaultTextStyle.fallback`
    // (red glyphs with a yellow underline) because a plain MaterialApp
    // does not provide one to its route bodies.
    //
    // The AppBar, however, is suppressed when an outer shell already
    // provides chrome: ApplicationShell wraps each page in its own
    // Scaffold for drawer / tabs / bottomNav apps, and hosts (AppPlayer
    // renderer) add a close-button AppBar outside the runtime. In
    // either case we want the content scaffolding without a duplicate
    // title bar.
    final outerScaffold = Scaffold.maybeOf(context);
    final title = widget.pageDefinition.title;
    final hasTitle = title != null && title.isNotEmpty;
    // A route the app pushed is an inner route: its AppBar `leading` is the
    // automatic back button, and the host close button belongs to the root
    // route only (spec §6.6.1, §4.3.2).
    final isInnerRoute = ModalRoute.of(context)?.canPop ?? false;
    final exit = isInnerRoute
        ? null
        : NavigationActionExecutor.exitOf(
            widget.runtimeEngine.actionHandler);
    // Only a titled page gets a bar; the back and close buttons sit in it.
    final showAppBar = outerScaffold == null && hasTitle;
    return PageActivityScope(
      isActive: _active,
      child: Scaffold(
        appBar: !showAppBar
            ? null
            : AppBar(
                title: hasTitle
                    // A title is a string like any other (spec §3.1).
                    ? AnimatedBuilder(
                        animation: _state,
                        builder: (context, _) =>
                            Text(_resolveTitle(renderContext, title)),
                      )
                    : null,
                actions: exit != null
                    ? <Widget>[
                        IconButton(
                          key: const Key('mcp.page.close'),
                          icon: const Icon(Icons.close),
                          // The host's word (spec 12 §12.11); with none the
                          // button carries no tooltip.
                          tooltip: renderContext.wordOrNull('action.close'),
                          onPressed: exit,
                        ),
                      ]
                    : const <Widget>[],
              ),
        body: Renderer.pageBody(body),
      ),
    );
  }
}

/// [title] with its bindings resolved.
String _resolveTitle(RenderContext context, String title) {
  if (!title.contains('{{')) return title;
  return context.resolve<dynamic>(title)?.toString() ?? '';
}

/// Widget that provides page state scope wrapper
class MCPPageScopeWrapper extends StatelessWidget {
  final PageDefinition pageDefinition;
  final String routePath;
  final RuntimeEngine runtimeEngine;
  final Widget child;

  const MCPPageScopeWrapper({
    super.key,
    required this.pageDefinition,
    required this.routePath,
    required this.runtimeEngine,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return PageStateScope(
      pageDefinition: pageDefinition,
      routePath: routePath,
      runtimeEngine: runtimeEngine,
      child: child,
    );
  }
}
