# flutter_mcp_ui_runtime

Comprehensive runtime for building dynamic, reactive Flutter UIs from JSON specifications. Implements the **MCP UI DSL 1.5** specification with Material 3 theming, responsive form factors, lifecycle management, state handling, and MCP protocol integration.

> **DSL 1.5 changes how a host embeds the runtime.** The runtime renders documents and nothing else: file, network and every other outside operation, every consent or confirmation window and every built-in word is supplied by the host. A host that passes nothing gets `UNSUPPORTED` for client actions. See [The host boundary](#the-host-boundary-dsl-15).

## Features

- **Dynamic UI rendering** — 158 widgets across layout, display, input, list, navigation, scroll, animation, interaction, dialog and advanced categories.
- **One asset path** — every slot typed `AssetRef` (`image` · `icon` · `avatar` · `BackgroundImage` · `mediaPlayer` · …) resolves through a single resolver: `data:`, `assets/` and `http(s)` out of the box, and `bundle://`, `client://` or an origin-served `{uri, origin?}` once the host injects a reader. A runtime declares only the forms it was wired for.
- **Vector assets** — SVG payloads draw in every `AssetRef` slot, including `icon`, where a colour filter tints them the way it tints the named and codepoint forms. Same scheme dispatch as raster, on every platform the runtime ships to (web included). Adds `flutter_svg`.
- **Unresolvable assets stay off the screen** — an asset the runtime cannot reach takes the slot's declared `fallback` / `fallbackUrl` / `fallbackBehavior`, and the reason goes to the diagnostic channel. A box naming the runtime's limitation is not rendered in place of the picture (spec §6.12.4).
- **Material 3 theming** — `ThemeManager` + `McpUiThemeBuilder` map a strongly-typed `ThemeDefinition` (28-role color, 15-role typography, 7-family shape, 6-level elevation, density, surface containers) onto Flutter's `ThemeData`.
- **HCT seed palettes** — single seed color drives the full M3 light/dark palette.
- **Page-level theme overrides** — `applyOverride(Map)` deep-merges 14-domain JSON with a restore callback.
- **Responsive form factors** — `FormFactor` (compact / medium / expanded / large / embedded) with `FormFactorScope`, `ViewModeResolver` priority chain, and four scaled token sets (`AppSpacing`, `AppIconSizes`, `AppTypography`, `AppDensity`).
- **Auto-adaptive navigation** — drawer auto-swaps to modal drawer (compact) / NavigationRail (medium) / permanent drawer (expanded+).
- **Expression binding** — `{{theme.color.<slot>}}`, `{{theme.typography.<role>}}`, `{{theme.spacing.<token>}}`, `{{theme.shape.<family>}}`, `{{theme.elevation.<level>.shadow}}`, `{{theme.motion.duration.<key>}}` plus state and bundle bindings.
- **Action system** — state, tool, batch, conditional actions.
- **State management** — page-level + application-level, persisted through the host's storage part.
- **Host parts** — files, HTTP, sockets, clipboard, device facts, commands, storage, links, connectivity, permissions, confirmation, failure reports and words are optional parts the host supplies.
- **MCP integration** — multiple-server orchestration, tool executor wiring, resource subscription with proper cleanup.
- **Editor inspection hook** — `MCPUIRuntime.withInspector(widgetWrapper:)` pairs each rendered widget with its source JSON node so visual editors can hit-test from the rendered tree back to the canonical document. The standard constructor is unaffected — no per-node overhead.

## Quick Start

```dart
import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';

class App extends StatefulWidget {
  const App({super.key, required this.definition});

  final Map<String, dynamic> definition;

  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> {
  final MCPUIRuntime _runtime = MCPUIRuntime();
  late final Future<void> _ready = _runtime.initialize(widget.definition);

  @override
  void dispose() {
    _runtime.destroy();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: _ready,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const MaterialApp(
            home: Scaffold(body: Center(child: CircularProgressIndicator())),
          );
        }
        final ui = _runtime.buildUI(
          onToolCall: (tool, params) {
            // dispatch to your MCP client
          },
        );
        // An `application` builds its own MaterialApp — it installs the
        // navigator key, theme and form-factor builder itself, so it is not
        // wrapped in another. A single `page` is a widget the host places.
        return widget.definition['type'] == 'application'
            ? ui
            : MaterialApp(home: ui);
      },
    );
  }
}
```

## What changed from DSL 1.4 to 1.5

The specification changed most in 06 (runtime contract), 07 (security), 08
(client extensions), 12 (words) and 18 (conformance). 1.4 described a runtime
that performs, limits and asks; 1.5 describes a runtime that draws and a host
that does the rest.

| Subject | DSL 1.4 (runtime 0.10) | DSL 1.5 (this version) |
|---------|------------------------|------------------------|
| File, HTTP, socket, clipboard, command, device facts, storage, links | Performed inside the runtime | Handed to the host's part; no part → `UNSUPPORTED` |
| Permission policy (trust level, declaration check, stored decisions) | Applied by the runtime | Applied by the host's permission part. The package carries the standard policy as one such part, `BuiltInPolicy`, with no window of its own |
| MCP resources a document shows | `resource` actions (`subscribe`, `read`) written into state through the host's callbacks | Also declared in `resources` and read as `{{resources.<name>.value}}`; the runtime holds the subscription for as long as the page or application is mounted, through the host's `ResourcePort`. The actions work as before |
| Consent and confirmation windows | Material dialogs of the runtime, in English | The host's windows. The runtime draws none |
| Failure, offline and "page could not load" screens | Drawn by the runtime | Not drawn. The failure goes to `onError` and to the host's `FailureSink` |
| Words the document did not write (tooltips, default validation messages, "Retry", "Close") | English strings in the runtime | Looked up by key from the host's `WordsPort` (spec 12 §12.11); no word → empty |
| Labels the document left out (`Item 1`, `Step 2`, `Series 1`) | Invented by the runtime | Not invented; the slot has no label |
| `errorBoundary` with no `fallback` | Draws a stock error card | Draws nothing |
| A person declines a confirmation or a chooser | `USER_CANCELLED`, and no callback | `CANCELED` (the code the specification names), through `onError` |
| `permissionPrompt` widget | The allow control fires `onAllow` | The allow control asks the host (`PermissionPort.request`); `onAllow` fires only for what the host granted, else `onDeny` |
| `requestTiming` | Named in 08 §8.4.4 with no place in the declaration | A field of each declared category (08 §8.4.2). The host is told when a page opens (`PermissionPort.pageOpened`) and asks for what is marked `upfront` |
| `excludePaths` and globs in `paths` | Not read: what a document excluded was reachable, and a glob admitted nothing | Applied (08 §8.4.2) |
| `pattern` of `client.listFiles` | Read as a regular expression | A glob, as the specification writes it; a document below `1.5` keeps a pattern that reads as a regular expression |
| `voiceInput` | The runtime opened the microphone in a browser | The host's `SpeechPort`; weighed under `system.microphone` |
| An embedded view's permissions | The application's | What its own document declares, within what the application holds, decided under its origin (08 §8.8) |
| `{{channels.<name>.…}}` on a page | Read nothing | Reads the channel and follows it (08 §8.6.6) |
| Server identity | Set on the permission manager | Set on the runtime (`runtime.serverId`) and carried in every request |
| `MCPUIRuntime.permissionManager` | Always present | Present only where the permission part is `BuiltInPolicy`; a host with its own permission part keeps its decisions there |
| Remote translations, remote validation, state cache | Fetched and stored by the runtime | Through `FetchPort`, `HttpPort` and `StoragePort` |
| Sides in a right-to-left place | `Start` / `End` alignment names and corners were the left / right in most widgets; insets and `positioned` had `left` / `right` only | `start` / `end` follow the text direction everywhere the specification names them (12 §12.8.2): alignment, corners, insets, `positioned`, a table column's `align`, `resizable` handles, and the layout a widget decides on its own. `left` / `right` stay fixed |
| `resizable` handles | `end` and `bottomEnd`, both resizing width and height | All eight; an edge changes one dimension, a corner both |
| Conformance claim | `dsl: 1.4` | `dsl: 1.5`, `party: runtime` |

### For a document

Every 1.4 document opens, and a document declares `version: "1.5"` the same
way it declared `"1.4"`. The rows above apply to every document. What a
runtime judges by the declared version is listed in one place, the table of
spec 01 §1.7.5.1 (`DslRule` in `flutter_mcp_ui_core`): a document below `1.5`
keeps the behaviour named there. The rows an author meets first, from `1.5`:

- every failure of a client action has a code;
- plain `http://` to another device is refused unless `domains` names the
  host with `http://`, and an empty `domains` admits nothing;
- a relative path that holds `..` is refused;
- `timeout: 0` is no limit;
- a channel message carries the payload of its type;
- a `client.websocket` that fails or is lost is tried again only under
  `restartOnError`;
- `voiceInput` needs `system.microphone`;
- `client.locale` reads `en-US`;
- `runtime.platform` names the operating system (`ios`, `macos`);
- a tap also runs the `onTap` of the widgets around it. An action says
  `propagation: "stop"` where it should not;
- a `codeEditor` folds the regions of its text;
- what takes a tap is at least 48×48 to the touch. It is drawn at its own
  size, and a small control takes more room;
- a page of an application has its own state. It starts from its
  `state.initial` the first time the page is opened and lasts as long as the
  application runs: a page opened again has what it held. What other pages
  read is written to `app.<name>`, or declared in the application's
  `state.initial`. A host that carries an application's values to another
  runtime reads them with `runtime.snapshotState()` and gives them to the new
  runtime with `restoreState(snapshot)` after `initialize`:
  `stateManager.getState()` is the application's own state and does not hold
  what its pages hold.

A host that answers `onResourceRead`, `onResourceList` or
`onResourceSubscribe` hands the value over with
`runtime.writeResource(uri, binding, value)`, the two values the callback was
called with: it is written where the action ran. `runtime.stateManager` is the
application's state, so `stateManager.set(binding, value)` does not reach a
name a page of a 1.5 document holds.

Works in a document of any version: `on`, `delegate`, `phase` and
`propagation`; `onOrientationChange` and `lockOrientation`; `offline`,
`optimistic`, `sync` and `offlineBehavior`; `validation.sanitize`.

Consent does not depend on the version. What needs the
person's consent is put to the host's consent callback whoever started the
request (a tap, a lifecycle hook, a timer) and is never performed without
it, and a channel whose category the trust level does not open does not
start.

Every request carries who started it (`request.userInitiated`) and the
declared version (`request.scope.dslVersion`), for a host that decides by
either in its own window.

A declared permission category may say when it is asked for:

```json
"permissions": {
  "file": {"read": {"paths": ["./data"], "requestTiming": "upfront"}},
  "system": {"clipboard": {"requestTiming": "upfront"}}
}
```

Six things an author may notice on a 1.5 runtime:

- A tab, step or series with no label is shown without one. Write the label.
- A client action with no `onError` fails silently where the host supplies no
  part or refuses. Write an `onError`; the codes are below.
- An `errorBoundary` shows its `fallback` and nothing else. Write a
  `fallback`.
- A file under `excludePaths` is refused and left out of listings, whatever
  version the document declares.
- An embedded document declares the permissions it needs itself.
- `{{permissions.<name>.status}}` tells of the permission as a whole. An
  answer about one file leaves it `pending`.

| Code | When |
|------|------|
| `UNSUPPORTED` | the host supplies no part for the action |
| `PERMISSION_DENIED` | the host refused |
| `CANCELED` | the person declined a confirmation or dismissed a chooser (a chooser: documents that declare `1.5`; earlier versions get a success with no data) |
| `FAILED` | the host tried and it failed for a reason no other code names (documents that declare `1.5`; earlier versions get the message with no code). A channel's `onError` carries it too |

A `permissions` entry written in a shape the runtime does not read — a group
as a list, a category with no settings, an unknown name — declares nothing,
so its actions are refused as undeclared. The runtime tells the host's
`FailureSink` which entry and why (`action: permissions.declaration`), and
`DefinitionValidator` reports the same as a warning.

### For a host

- Set `runtime.engine.capabilities` before `initialize`, with a part for each
  operation the host performs ([what a host supplies](#what-a-host-supplies)).
- Set `runtime.serverId` to the identity decisions are kept under.
- Pass `onExit` (and `onOpenApp`) to the runtime they are for. Each runtime
  calls its own; `NavigationActionExecutor.setOnExitCallback` serves the
  runtimes that were given none.
- Leave an application with `Navigator.pop`, in `onExit` and in a close button
  of your own. `maybePop` asks to go back: while the application is on an
  inner page, it returns to the page before and the application stays open.
- Replace `USER_CANCELLED` with `CANCELED` wherever the code is compared.
- A prompt handler that needs the whole request (scope, page, whether a
  person started it) is `permissionManager.requestPromptHandler`; the
  three-argument `registerPromptHandler` keeps working.

## The host boundary (DSL 1.5)

The runtime is a rendering engine. It parses a document, draws it, and turns
what the person does into calls. Anything that reaches outside the drawing is
a **call to the host**:

| The document does | The runtime | The host |
|-------------------|-------------|----------|
| `client.readFile`, `writeFile`, `selectFile`, `listFiles`, `fileInput` | resolves the path, applies encodings and ranges, builds the result | reads, writes and opens the chooser (`FilePort`) |
| `client.httpRequest`, remote validation | builds the request, decodes the answer | sends it (`HttpPort`) |
| `client.websocket`, file and directory watches, system monitor | runs the channel lifecycle, reconnects, fires callbacks | opens the transport (`SocketPort`, `FilePort.watch`, `DeviceFactsPort.monitor`) |
| `client.clipboard`, `client.exec`, `client.getSystemInfo`, `client.storage.*`, `openUrl` | resolves parameters | performs (`ClipboardPort`, `ProcessPort`, `DeviceFactsPort`, `StoragePort`, `LinkPort`) |
| `voiceInput` | draws the control, shows what was heard | captures and recognizes (`SpeechPort`) |
| `confirmMessage` / `requireConfirmation` | asks the host before performing | shows its own window (`ConfirmPort`) |
| `{{permissions.<name>.status}}`, `permission` revoke | reads and hands over | owns the policy (`PermissionPort`) |
| a tooltip, a toolbar name, a default validation message | looks the word up by key | supplies the word (`WordsPort`) |
| anything fails | fires the action's `onError` | hears every failure (`FailureSink`) |

Four rules follow from that, and they are the whole contract:

1. **Every part is optional.** A host supplies the parts it wants.
2. **No part → an error, not a screen.** The action fails through its
   `onError` with code `UNSUPPORTED`, and the failure is handed to the host's
   `FailureSink`. The runtime draws nothing to say so, and never pretends: no
   in-memory stand-in reported as stored, no fallback screen of its own.
3. **The runtime does not decide.** It does not weigh a call before making
   it. Each call carries the action, its target, the `permissions`
   declaration in effect, the origin and page, whether a person's act led to
   it, and a `BuildContext` — the host limits, asks the person, asks the OS,
   or refuses inside its part by throwing `HostError(code, message)`.
4. **No window and no word of the runtime's own.** Consent, confirmation and
   failure windows are the host's, in its theme and its language. A word the
   document did not supply resolves *widget property → host word by key →
   empty*; `errorBoundary` with no `fallback` draws nothing.

What the runtime draws — an image, a video, a font at an `http(s)` address —
it may still load itself. A host that wants those requests too supplies a
`FetchPort`, and what that part refuses is not loaded another way.

### What a host supplies

The package performs nothing outside the document and draws no window. A
host builds its parts and hands them over:

```dart
final policy = BuiltInPolicy()            // the standard permission policy
  ..manager.requestPromptHandler = (request) => myConsentWindow(request);

final runtime = MCPUIRuntime();
runtime.engine.capabilities = policy.over(RuntimeCapabilities(
  files: MyFiles(),          // read, write, list, choose, watch
  http: MyHttp(),
  sockets: MySockets(),
  clipboard: MyClipboard(),
  storage: MyStorage(),
  confirm: MyConfirm(),      // my themed confirmation
  words: MyWords(),          // my translations
  failures: MyFailures(),    // snackbar, log, or ignore
));
runtime.serverId = 'my-server'; // decisions are kept under this identity
await runtime.initialize(definition);
```

A part the host leaves out is a part the document cannot use: its action
fails with `UNSUPPORTED`, and nothing is drawn.

### The standard permission policy

`BuiltInPolicy` is the one piece of host behaviour the package carries,
because it follows the document format: it reads the `permissions`
declaration and weighs each call against the trust level, the declaration
in effect and the decisions the person left (08 §8.4). `policy.over(parts)`
guards every operation part with it.

A category the host gave no part for is `unavailable` and is not asked
about, on every platform: the policy does not decide what a browser or a
phone can do — the parts the host supplies say it. A part that performs
only some of its actions (a browser file part that lets the person choose a
file and reads no path) names the rest in `policy.over(parts, notPerformed:
{'client.readFile', 'client.listFiles', …})`; those answer `UNSUPPORTED`
before anyone is asked.

It has no window. Where a call waits for the person's consent it asks
through the one callback the host registers
(`PermissionManager.requestPromptHandler`); the host shows its own window
and returns the decision. With no callback registered there is nobody to
ask, and what needs consent is refused with `PERMISSION_DENIED`.

The callback is called for every request that waits for consent: whoever
started it (`request.userInitiated`), whatever version the document
declares, and with a surface of the runtime's or without
(`request.context` is null for a channel that starts on its own or a
lifecycle hook). The host decides whether it can show a window then; null
is "not asked", and the request is refused with nothing kept. Requests
under one category arrive one at a time.

What asked may be gone before the person answers: its page was left, the
application ended, or a `cancel` ended the action. The answer is then kept as a
decision and nothing is performed. `request.isAwaited` tells a host that wants
to close its window, and a host that applies a policy of its own calls
`request.requireAwaited()` once it has the answer.

What the callback returns is kept for what it was given for:

| Returned | Kept |
|---|---|
| `PermissionDecision.grant(remember: true)` / `deny(remember: true)` | in the store, for the scope the decision names (a path, a host) or for the category |
| `grant()` for one action | nowhere: that one request goes through |
| `grant()` for a category as a whole (`upfront`, `permissionPrompt`) | until the session ends |
| `deny()` | nowhere: asked again when an action needs it |

The policy weighs an effect however the document asks for it: a
`client://file` reference is a file read or write, and the request a
remote validation sends is an HTTP request. A picker or a copy control the
person operates on a widget is the person's own act and is not weighed.

`PermissionManager.grant(category)` is the host's own grant. It answers for
the person's consent and stands in for a category the document does not
declare — the way a host runs a document it vouches for. It does not open
what the trust level closes, widen what the document declared, or outrank a
refusal the person left. It ends a revocation made since that manager was
created, not one the person left before: record their own answer with
`PermissionManager.recordDecision`.

A declared path holds where its links lead. Return `resolvedPath` from
`FilePort.stat` so the policy can tell; where it is null, the path is judged
as written. A path that leads out of what is declared, or into what is
excluded, is refused before the person is asked, and looked at again under
their answer: a request that asks calls `stat` twice.

One policy may serve several servers: decisions are kept per
`HostRequest.serverId`, and every runtime over the same store reads one
record, so a revocation made in one stands in the others at once. The
servers do not wait on one another. A call the host makes itself — its
settings screen revoking a permission — names the server with
`manager.inServer('my-server', () => manager.revokePermission('file.read'))`.

The decisions the person leaves (allow, deny, revoke) are kept in the
store the host supplies, set once before a runtime starts:

```dart
PermissionStorage.store = MyDecisionStore(); // preferences, keychain, …
```

`DecisionStore` is four methods over text keys and values (`read`, `write`,
`remove`, `keys`). With none supplied, decisions last for the session.

A host with a policy of its own supplies its own `PermissionPort` instead.
Its `revocations` stream tells the runtime which category was revoked for
which server, and the runtime stops the channels under it;
the pure rules (`PermissionRules`, `TrustLevel`) are in `flutter_mcp_ui_core`.

### A part is a small class

It returns a result or throws `HostError`:

```dart
class MyConfirm implements ConfirmPort {
  @override
  Future<bool> confirm(HostRequest request, {String? message}) async {
    final context = request.context;
    if (context == null || !context.mounted) return false;
    return await showMyDialog(context, message ?? myDefaultQuestion) ?? false;
  }
}

class MyWords implements WordsPort {
  @override
  String? word(String key, Locale locale) => myTable[locale.languageCode]?[key];
}

class MyFailures implements FailureSink {
  @override
  void report(HostFailure failure) {
    if (!failure.handledByDocument) showMySnackbar(failure.message);
  }
}
```

### A host with no parts

A viewer that only renders a schema passes nothing. Layout, state, bindings,
navigation, tools and resources work as before; a `client.*` action fails
with `UNSUPPORTED` through its `onError`, `{{permissions.*.status}}` reads
`unavailable`, and controls keep their icons with no tooltip text.

### The parts

`FilePort` · `HttpPort` · `SocketPort` · `ClipboardPort` · `DeviceFactsPort` ·
`ProcessPort` · `StoragePort` · `LinkPort` · `FetchPort` · `ConnectivityPort`
· `ResourcePort` · `PermissionPort` · `ConfirmPort` · `FailureSink` · `WordsPort` — all
members of `RuntimeCapabilities`, beside the existing sound, media, surface,
payment, location and notification ports. `RuntimeCapabilities.clientActions`
lets a host take a client action whole. The word keys are listed in the
specification, 12 §12.11.

### Declared resources

A document that declares `resources` (spec 03 §3.5.6) is served by a
`ResourcePort`. The runtime decides when a resource is read and how long it
is subscribed; the port carries each request to the server, by whichever MCP
mechanism that server speaks.

```dart
class McpResources implements ResourcePort {
  McpResources(this.client);
  final Client client;
  final _changes = StreamController<ResourceChange>.broadcast();
  final _restored = StreamController<ResourceServer>.broadcast();
  final _lost = StreamController<ResourceAddress>.broadcast();

  @override
  Future<Object?> read(ResourceAddress resource) async {
    final content = (await client.readResource(resource.uri)).contents.first;
    final text = content.text;
    if (text == null) return {'blob': content.blob, 'mimeType': content.mimeType};
    try {
      return jsonDecode(text);
    } on FormatException {
      // Text that is not JSON is the value itself, unless the server named
      // it JSON: that read fails.
      final type = content.mimeType ?? '';
      if (type == 'application/json' || type.endsWith('+json')) rethrow;
      return text;
    }
  }

  @override
  Future<void> subscribe(ResourceAddress resource) =>
      client.subscribeResource(resource.uri);

  @override
  Future<void> unsubscribe(ResourceAddress resource) =>
      client.unsubscribeResource(resource.uri);

  @override
  Stream<ResourceChange> get changes => _changes.stream;

  // A subscribed resource whose connection dropped: `subscribed` reads false
  // in the document until a change arrives for it or `restored` fires.
  @override
  Stream<ResourceAddress> get lost => _lost.stream;

  // The server a connection is back to: the runtime reads and subscribes
  // again what the document declared on that server, and nothing else.
  @override
  Stream<ResourceServer> get restored => _restored.stream;
}
```

A host that supplies the part needs nothing else for resources: the
`resource` actions `subscribe`, `unsubscribe` and `read` go through it too,
and the runtime writes their values at `binding` itself. The callbacks
`onResourceSubscribe`, `onResourceUnsubscribe` and `onResourceRead` are asked
only on a host that supplies no part.

The host adds a `ResourceChange(ResourceAddress(uri))` to `changes` for each
`notifications/resources/updated`, or `ResourceChange.withContent` where the
server sent the content, and, after a reconnect, the server it reconnected to on `restored`
(`ResourceAddress.server` of any resource of that server names it).
`ResourceAddress.origin` names the server of an embedded definition. `read`
returns the value the resource's JSON text holds, the text where it is not
JSON, and `{blob, mimeType}` for binary; a failure is a `HostError`.

## Build Note: Dynamic Icons

**Every release build of an app embedding this runtime needs
`--no-tree-shake-icons`, on every target — web included.**

```sh
flutter build web --no-tree-shake-icons
flutter build apk --no-tree-shake-icons        # same for appbundle, ipa, macos …
```

Without it the build **fails**, and the error names files inside this package
rather than the app:

```
Target web_release_bundle failed: Avoid non-constant invocations of IconData
  flutter_mcp_ui_runtime/lib/src/utils/icon_resolver.dart
  flutter_mcp_ui_runtime/lib/src/widgets/display/icon_factory.dart
  flutter_mcp_ui_runtime/lib/src/widgets/input/iconbutton_factory.dart
```

That is not a defect to report — it is what the DSL asks for. A document names
its icon at render time (`"home"`, or `{codepoint: 0xe88a}` served by a host),
so the codepoint cannot be a compile-time constant and the icon tree-shaker
cannot know which glyphs survive. The flag tells it to keep them all.

`flutter test` and `flutter test --platform chrome` do not tree-shake, so a
suite passing says nothing about this — the failure appears only in a release
build.

## Learn more

- **Samples** — runnable examples: [github.com/makemind-academy](https://github.com/makemind-academy)
- **Lessons** — step-by-step courses: [academy.makemind.dev](https://academy.makemind.dev)
- **Magazine** — articles and case studies: [makemind.dev](https://makemind.dev)

## Support

- [Issue Tracker](https://github.com/app-appplayer/flutter_mcp_ui_runtime/issues)
- [Discussions](https://github.com/app-appplayer/flutter_mcp_ui_runtime/discussions)

## License

MIT — see [LICENSE](LICENSE).
