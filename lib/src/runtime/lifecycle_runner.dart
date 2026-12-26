import '../actions/dispatch_origin.dart';
import '../host/host_closing.dart';
import '../host/live_runs.dart';
import '../models/ui_definition.dart' show LifecycleDefinition;
import '../utils/mcp_logger.dart';

/// Runs a definition's lifecycle hooks in their fixed order,
/// for every place a definition can be mounted.
///
/// One runner, because the alternative is what this replaces: an application,
/// a routed page and an embedded `view` each executed a different subset of
/// the seven hooks, so the same document behaved differently depending on
/// where it was shown, and a page that subscribed in `onReady` streamed when
/// embedded and sat dead when opened on its own. A mount site now says only
/// *when* it mounted; which hooks run, and in what order, is decided here.
///
/// ```
/// mount:    onInit → onMount → onReady
/// unmount:  onUnmount → onDestroy
/// ```
///
/// `onPause` is deliberately absent from the unmount sequence. The DSL defines
/// it as "loses active focus but **is not destroyed**", and it is half of the
/// `(onPause ↔ onResume)*` pair — an instance that fires it and
/// then dies has broken both. It matters because of what an author puts
/// there: save a draft, stop a timer, "pick this up when we come back". Firing
/// it on the way out makes teardown work look like it belongs in `onPause`,
/// where it appears to run and silently starts over every time.
///
/// So a destroyed instance goes straight to `onUnmount` → `onDestroy`, and
/// `onPause`/`onResume` are reached only through [pause] and [resume] — the
/// paths where the instance survives.
///
/// Hooks are awaited in order — `onInit` must complete before
/// `onReady` begins, and `onDestroy` before the runtime releases
/// page-scoped resources. A failing hook is logged and the rest still run
/// anyway; one bad hook must not strand a subscription or leave a view
/// half-built.
///
/// A widget says it is leaving, paused or resumed while the tree is being
/// built or is locked, when nothing an action does (write state, navigate)
/// may mark a widget. So those hooks begin once the work under way is done,
/// in the order they were asked for.
class LifecycleRunner {
  LifecycleRunner({
    required this.lifecycle,
    required this.execute,
    this.label = 'definition',
    this.runs,
    this.owner,
    this.unmountWithin,
    MCPLogger? logger,
  }) : _logger = logger ?? MCPLogger('LifecycleRunner');

  final LifecycleDefinition? lifecycle;

  /// Runs one action, told which hook it belongs to.
  ///
  /// The caller supplies it so the runner stays free of any particular scope,
  /// render context or action handler. The hook name comes with it because a
  /// caller that routes through [LifecycleManager] has to name the event: it
  /// used to pass `mount` for all seven, so a listener registered for `pause`
  /// would never fire and one registered for `mount` would fire on every
  /// hook. Nothing registers listeners today, which is exactly why this was
  /// invisible.
  final Future<void> Function(Map<String, dynamic> action, String hook)
      execute;

  /// Used in log lines to say which definition a failing hook belongs to.
  final String label;

  /// What the runtime has under way. A runtime that is destroyed unmounts what
  /// is still mounted through it, and runs no hook after that.
  final LiveRuns? runs;

  /// The mount whose runs end with this definition, beside those started in
  /// the runner's own name.
  final Object? owner;

  /// Unmounts what is shown within this definition — the pages of an
  /// application — and completes with their hooks, which come before its own
  /// (06 §6.8.3). Null where nothing is.
  final Future<void>? Function()? unmountWithin;

  final MCPLogger _logger;

  bool _mounted = false;
  bool _unmounted = false;
  bool _paused = false;

  /// `onInit` → `onMount` → `onReady`. Idempotent: a rebuild must not
  /// re-subscribe, so a second call is a no-op.
  Future<void> mount() => _mounting ??= _mount();

  /// The hooks of [mount]. A pause comes after them: `onReady` is what makes
  /// an instance one that can lose focus.
  Future<void>? _mounting;

  Future<void> _mount() async {
    if (_mounted || hasLeft || (runs?.isReleased ?? false)) return;
    _mounted = true;
    runs?.entered(unmount);
    await _run('onInit', lifecycle?.onInit);
    await _run('onMount', lifecycle?.onMount);
    await _run('onReady', lifecycle?.onReady);
  }

  /// `onUnmount` → `onDestroy`. Idempotent, and a no-op when the
  /// definition never mounted — releasing what was never started would
  /// unsubscribe a resource this definition does not hold.
  ///
  /// What the definition started ends here, before the hooks that end it start
  /// anything (04 §4.15). Both happen once, whoever asks first: a runtime that
  /// is destroyed unmounts what is shown, and the widget that goes on the way
  /// gets the same hooks to wait for and ends nothing they started.
  Future<void> unmount() => _unmounting ??= _unmount();

  Future<void>? _unmounting;

  /// Whether [unmount] was asked for.
  bool get hasLeft => _unmounting != null || _unmounted;

  Future<void> _unmount() async {
    _unmounted = true;
    runs?.endOwnedBy(this);
    if (owner case final owner?) runs?.endOwnedBy(owner);
    final within = unmountWithin?.call();
    if (!_mounted) return;
    runs?.exited(unmount);
    await (within == null ? null : hostClosed(within));
    await LiveRuns.whileEnding(() async {
      await _run('onUnmount', lifecycle?.onUnmount);
      await _run('onDestroy', lifecycle?.onDestroy);
    });
  }

  /// Focus lost without teardown — the definition stays mounted.
  /// A second call while already paused is a no-op: the instance cannot lose
  /// focus it has already lost.
  Future<void> pause() async {
    if (!_mounted || _unmounted || _paused) return;
    _paused = true;
    await _mounting;
    if (_unmounted) return;
    await _run('onPause', lifecycle?.onPause);
  }

  /// Focus regained after [pause].
  ///
  /// Only fires when this instance was actually paused. The two are drawn
  /// as a pair, so a resume with no pause before it says something that did
  /// not happen — a shell that builds a page already selected would otherwise
  /// report `onReady` and then immediately `onResume`.
  Future<void> resume() async {
    if (!_paused) return;
    _paused = false;
    await _mounting;
    if (_unmounted) return;
    await _run('onResume', lifecycle?.onResume);
  }

  Future<void> _run(String name, List<Map<String, dynamic>>? actions) async {
    if (actions == null || actions.isEmpty) return;
    for (final action in actions) {
      if (runs?.isReleased ?? false) return;
      try {
        await DispatchOrigin.run(
            DispatchOrigin.lifecycle, () => execute(action, name));
      } catch (e) {
        _logger.warning('$label $name failed: $e');
      }
    }
  }
}
