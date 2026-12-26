## [0.11.0] - 2026-12-23

MCP UI DSL 1.5: the runtime renders documents, and everything that reaches
outside the drawing is the host's. Every 1.4 document opens; what 1.5 judges
differently for a document that declares it is the table of spec 01
§1.7.5.1. The format gains `requestTiming`, the category `system.microphone`
and the channel fields of 08 §8.6.2. The README has a table of what changed
from 1.4, for a document and for a host.

### Breaking
- **A host leaves an application with `Navigator.pop`, not `maybePop`.** An
  application on an inner page takes a request to go back first, so a
  `maybePop` in `onExit` or in the host's own close button returns to the page
  before. It closed the application's route.
- **A host that passes no parts gets `UNSUPPORTED` for every client action,
  channel start, confirmation and `openUrl`.** The runtime performed these
  inside itself; it now hands each to a part the host supplies
  (`RuntimeCapabilities.files`, `http`, `sockets`, `clipboard`,
  `deviceFacts`, `processes`, `storage`, `links`, `confirm`, `permissions`).
  The package carries no implementation of them: the file, HTTP, socket,
  clipboard, device-fact, command and storage code is the host's to write.
- **The package opens no window and holds no word.** The permission prompt
  (`PermissionPrompt`), the confirmation dialog and the English word table
  are gone. The host shows its own through `ConfirmPort`, `WordsPort` and
  the consent callback below.
- **The standard permission policy stays, without a window.**
  `BuiltInPolicy` is a `PermissionPort`: `policy.over(parts)` guards the
  host's operation parts with the trust level, the declaration in effect and
  the stored decisions. It asks through
  `PermissionManager.requestPromptHandler` (or `registerPromptHandler`);
  with neither registered, what needs the person's consent is refused with
  `PERMISSION_DENIED`.
- **The person's permission decisions are kept in the host's store.** The
  package wrote them to shared preferences itself; it now writes to
  `PermissionStorage.store`, a `DecisionStore` the host sets once before a
  runtime starts. With none set, decisions last for the session and those
  stored by an earlier version are not read. A store over shared
  preferences that passes keys and values through as they are keeps every
  stored decision: the keys (`mcp_permission_…decisions`) and the value
  format are unchanged.
- **The standard policy does not judge by platform.** It treated file and
  command categories as `unavailable` in a browser. A category is now
  `unavailable` where the host has no part for it — what `policy.over(parts)`
  is given — on every platform: a browser host with a file part has file
  permissions, and a host without one does not. A host whose part performs
  only some actions names the rest: `policy.over(parts, notPerformed:
  {'client.readFile', …})`; each answers `UNSUPPORTED` before anything is
  weighed or asked. `PermissionManager.hostCannotDo` is gone.
- `file_picker`, `watcher`, `device_info_plus` and `shared_preferences` are
  no longer dependencies.
- **`voiceInput` listens through the host's `SpeechPort`, in a browser too.**
  With none the capture fails with `UNSUPPORTED`; the runtime opened the
  browser's microphone itself. `BuiltInPolicy` weighs it under
  `system.microphone`; for a document below 1.5 the person is asked whatever
  is declared.
- **An embedded view has what its own document declares, within what the
  application around it holds** (spec 08 §8.8.2). A view whose document
  declares no category has none, and is decided under its own origin
  (`PermissionScope.identity`). `BuiltInPolicy(identityOf:)` names another
  identity. A view of the same origin has the declaration around it for what
  it leaves out, and what it declares itself does not reach past that one. A
  source that names no origin is read from the origin around it. What the
  person granted the application for one path, host or command counts for the
  view's request on it. A view of another origin does not see the channels of the
  application around it.
- **A declined confirmation fires `onError`** with `CANCELED`, for a document
  of every version. No callback fired.
- `beginInFlight`, `stopChannelsRequiring` and `declareOnPage` are gone: what
  is under way is kept in one place and ends there.
- **The runtime holds no user-visible string.** Tooltips, toolbar names,
  accessibility names, status marks and default validation messages resolve
  *widget property → `WordsPort` by key → empty* (spec 12 §12.11). With no
  words part a control keeps its icon and function and has no text. An item
  the document left unlabelled (a rail item, a step) has no label; `Item`
  and `Step` are no longer invented.
- **Error screens the runtime assembled are gone.** `errorBoundary` with no
  `fallback` draws nothing; `errorRecovery` draws its details and retry
  control only as the document declares them; the error dialog strategy
  opens no dialog. The failure goes to the host's `FailureSink`.
- A person declining a confirmation or dismissing a chooser answers code
  `CANCELED` (spec 08 §8.2.5); it answered `USER_CANCELLED`.
- `MCPUIRuntime.permissionManager` of
  `src/runtime/mcp_ui_runtime.dart` throws `StateError` where the host
  supplies its own permission part; it returned a manager nothing consulted.
- `ClientResourceResolver` takes `files`, `storage` and `scope`, and reads
  through them; with no part a `client://` read fails with `UNSUPPORTED`.
- `RemoteValidator` sends through the host's `HttpPort`; with no part the
  value is not valid.
- State caching persists through the host's `StoragePort`; with no part it
  is held in memory for the session.
- `{{client.workingDirectory}}`, `userName`, `osVersion`, `pathSeparator`
  and `env.*` read from the host's `DeviceFactsPort` and are null without
  one.

### Added
- **Sides that follow the text direction** (spec 12 §12.8.2). An inset map
  takes `start` and `end` next to `left` and `right`, in every `padding`,
  `margin` and other inset slot; `positioned` and `animatedPositioned` take
  `start` and `end` too. `WidgetFactory.insetsOf` and `parseInsets` read an
  inset this way and `readBorderRadius` a corner radius; `edgeInsetsOf` and
  `parseEdgeInsets` keep returning fixed sides.
- `resizable` has all eight handles of the specification (`top`, `bottom`,
  `start`, `end` and the four corners). An edge handle changes one
  dimension, a corner both, and dragging any of them outwards grows the box.
- **Declared resources** (spec 03 §3.5.6). An application or a page names
  the MCP resources it shows in `resources`, with `subscribe` as a switch,
  and reads them as `{{resources.<name>.value}}`, `.status`, `.subscribed`
  and `.error`. The runtime reads each while the declaring scope is mounted,
  follows the server's changes where the declaration subscribes, drops what
  arrives after the scope left, and has the host end a subscription once no
  mounted declaration holds it. `uri` may hold bindings and is followed;
  `onUpdate` and `onError` run with `event`; the `resource` action `refresh`
  reads a declared resource again. Nothing is written into the document's
  state. The host supplies `RuntimeCapabilities.resources`, a `ResourcePort`
  (`read`, `subscribe`, `unsubscribe`, `changes`, `lost`, `restored`); with
  none a declared resource is `failed` with `UNSUPPORTED`. While the host
  reports the subscription of a resource `lost` (its connection dropped),
  `resources.<name>.subscribed` is `false` and the value that arrived last
  stays drawn, so a document can tell a live value from a halted one; it is
  `true` again when a change arrives or the connection is `restored`.
- **One part serves the `resource` actions as well.** Where the host supplies
  a `ResourcePort`, `subscribe`, `unsubscribe` and `read` go through it, in
  the document's own tree and in one embedded from another origin: the
  runtime reads, writes the value at `binding` where the action ran, and
  shares the server's subscription with the declarations of the same
  resource. A host that supplies none is asked through the callbacks it
  passes (`onResourceSubscribe`, `onResourceUnsubscribe`, `onResourceRead`,
  `registerOriginResourceWatcher`, `registerOriginResourceReader`) as before.
  `list` is asked through `onResourceList` on either.
- **Events pass through a document** (spec 14). A widget and a page take
  `on`; an ancestor answers for its items with `delegate` or a selector;
  `phase: capture`, `propagation: stop` and `stopImmediate` work; the `event`
  action takes `bubble`; `event` holds `target`, `currentTarget`, `phase` and
  `timestamp`. From 1.5 on a tap also runs the `onTap` of the widgets around
  it: a button in a row with an `onTap` runs both, unless its action says
  `propagation: stop`.
- **The orientation.** `runtime.orientation` follows the window, a page takes
  `onOrientationChange`, and `lockOrientation` is handed to the host through
  `RuntimeCapabilities.orientationLock`.
- **Offline** (spec 15). An action with `offline.queue` waits for the network,
  with `priority`, `maxRetries`, `ttl` and the application's `sync`; a conflict
  the server reports is settled by `conflictPolicy`; `optimistic` changes the
  state at once and takes the change back on failure. `offlineBehavior`,
  `offlineWrapper`, `runtime.networkStatus`, `runtime.networkType` and the
  event `connectivityChange` follow the host's connectivity.
- `codeEditor` folds its regions from 1.5 on, and `expandAll: false` closes
  them on load. Line numbers stand by their lines where a line wraps.
- `style.shader` on one run of a `richText`.
- `animation.physics`: `spring`, `friction` and `gravity`.
- `animation.driver`: a `gesture` (`horizontalDrag`, `verticalDrag`, `pull`,
  `pinch`, `rotate`) or a `scroll` drives the properties of a widget.
- `BundleUiWriteAdapter` writes a definition into the parts of a bundle.
- A page with a declared transition goes back under a finger from the edge on
  iOS.
- `RuntimeCapabilities.riveBuilder`, `fileDrop`, `imageCrop`.
- `ConnectivityState.slow`; `vpn` as a network type.
- Word keys for the controls of `mediaPlayer`, `calendar`, `numberStepper`,
  `numberField` and `textInput` that are drawn as an icon.
- `fontFeatureSettings` in the type scale and in a `style`.
- `autoUnsubscribe` on a `resource` subscription; `validation.sanitize`.
- Host parts (`package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart`):
  `FilePort`, `HttpPort`, `SocketPort`, `ClipboardPort`, `DeviceFactsPort`,
  `ProcessPort`, `StoragePort`, `LinkPort`, `FetchPort`, `ConnectivityPort`,
  `PermissionPort`, `ConfirmPort`, `FailureSink`, `WordsPort`, all optional
  members of `RuntimeCapabilities`, with `RuntimeCapabilities.copyWith`.
- `HostRequest` — what every call carries: the action, its permission
  category, the target, the resolved parameters, the scope (server, page,
  declaration in effect, enclosing declarations, origin), whether a person's
  act led to it, and a `BuildContext`.
- `HostError(code, message)` — how a part refuses or fails; its code reaches
  the document's `onError` unchanged. `HostError.isRefusal` marks the codes
  after which a channel does not retry.
- `FailureSink` receives every failure of an action, a channel or a render,
  whether or not the document handled it, once per failure.
- `FetchPort` — where supplied, images, vector images, fonts and remote
  translation tables at an `http(s)` address load through it, and what it
  refuses is not loaded directly. Without one the runtime loads them itself.
- `ConnectivityPort` — the engine follows the host's connectivity for the
  offline queue, sync and `{{client.network.*}}`.
- `RuntimeCapabilities.clientActions` — a host takes a client action or a
  channel whole.
- `BuiltInPolicy` — the standard permission policy as a host part.
- `package:flutter_mcp_ui_runtime/host_platform.dart` exports
  `HostPlatform`: a host's operation parts read the platform the runtime
  reads.
- `MCPUIRuntime.serverId` — the identity carried to every part as
  `HostRequest.serverId`; the standard policy keeps its decisions under it.
- `BuiltInPolicy.pageOpened` asks for the categories the declaration marks
  `requestTiming: "upfront"` (spec 08 §8.4.4).
- A stored grant for a permission as a whole (an upfront grant, a
  `permissionPrompt`) answers an action on any scope without asking again,
  with or without a surface; a refusal stored for the scope stands against
  it, and what the declaration does not admit stays refused.
- `PermissionScope.dslVersion` — every request carries the DSL version the
  document declares (the page's, else the application's), so a host that
  behaves differently from one version on can decide by it.
- **What needs the person's consent is never performed without it, and a
  channel is held to the trust level, whatever version the document
  declares.** A request with no surface passed where the declaration
  admitted its target, `requireConfirmation` or not, and a channel started
  without the trust check; both are closed for every version.
- A request that needs consent is put to the host's consent callback
  whoever started it — a tap, a lifecycle hook, a timer — and whatever
  version the document declares; the request carries its initiation
  (`userInitiated`) for the host to read.
- A request with no surface of the runtime's is put to
  `PermissionManager.requestPromptHandler` as well: the window is the
  host's, and the host answers whether it can ask. One weighing serves a
  request with a surface and one without, so the two cannot disagree; a
  handler registered with `registerPromptHandler` draws on a surface and is
  asked only where there is one.
- **The standard policy weighs an effect however the document asks for
  it.** A `client://file` read or write is weighed as the file action it
  is, and the request a remote validation sends as an HTTP request; both
  passed unweighed. A document that validates against an endpoint declares
  `network.http` with that host. A picker or a copy control the person
  operates on a widget (`fileInput`, `codeEditor`) is the person's own act
  and is not weighed.
- **The host's grant (`PermissionManager.grant`) has one meaning.** It
  answers for the person's consent and stands in for a category the
  declaration leaves out, with a surface or without. It does not open what
  the trust level closes, widen what a declaration limits, or outrank a
  refusal the person left. Without a surface it skipped the declaration
  whole; with one it had no effect.
- **One record of decisions per server, shared by every runtime over the
  same store.** A policy that serves several servers weighs each request
  with the decisions of the server it names, side by side: a question left
  open for one server holds up no other. `PermissionManager.inServer` names
  the server for a call the host makes itself. A revocation made through one runtime stands in every other runtime
  of the same server at once. Actions, channels and statuses read the same
  record.
- **A refusal the person left stands for a channel too**, declared or not,
  and against the host's grant. A refusal of one target stands under a
  grant of the rest, for a channel as for an action.
- **An answer is kept for what it was given for.** A grant given again for
  one target after a revocation answers for that target; the rest of the
  category stays revoked. A grant with no persistence given for a category
  as a whole (`upfront`, `permissionPrompt`,
  `PermissionManager.recordDecision`) holds until the session ends, so the
  status reads `granted` and the next action is not asked again.
- Requests under one category take turns: the person is put one question
  at a time, and a request that waited meets the answer the one before it
  was given. A page's `upfront` categories are asked for before the page's
  channels start.
- A status and an action agree: `file.write` reads `pending` while a write
  waits for consent (a write asks unless `requireConfirmation` is `false`),
  a refusal reads `denied` under a host grant, and
  `PermissionManager.requestAll` does not ask for a category that reads
  `denied`.
- A revocation the host makes on its own — its settings screen, another
  runtime — stops the channels of the category, as the document's
  `permission` action does (spec 08 §8.7), whether or not the document
  declares the category or shows its status. The runtime hears it through
  `PermissionPort.revocations`, a stream of `PermissionRevoked` (the
  category and the server); a host with a policy of its own supplies it,
  empty where nothing is ever revoked. A channel started again under a new
  grant runs on.
- A revocation is for one server. It stands against the host's grant there,
  and the grant goes on standing for the other servers.
  `PermissionManager.revokeAllPermissions` revokes what the host granted as
  well, and ends the actions running under it.
- A revocation takes effect at once, whatever the store does: it is stored
  for the server it was made for, before anything decided after it, and a
  store that fails leaves none of several permissions standing. One made for
  a single target ends what runs on that target alone.
- `PermissionManager.grant` ends a revocation made since that manager was
  created. One the person left before, in an earlier session or in a runtime
  since closed, stands against it; it stood or not by whether the stored
  decisions had been read yet. A host records the
  person's own answer with `recordDecision`.
- A refusal to be remembered, given for a revoked permission, is kept.
- While the decision store cannot be read, what needs a permission is put to
  the person, and the next request reads the store again. An answer lets
  its request through where the store does not take it, and revoking
  everything covers what could not be read.
- `PermissionStorage.clearDecision`, `clearAllDecisions` and
  `clearEveryServer` take effect in memory at once: the status is `pending`
  again and the next request asks. An answer cleared from the store went on
  answering until the process ended. What runs under a grant cleared this
  way ends as under a revocation, and `revocations` signals it. A read of
  the store waits for the clearing, so it brings nothing back.
- A declared path holds where its links lead (spec 07 §7.3.1): a file under
  a declared directory that is a link out of it is refused, for a client
  action and a `client://` reference alike. The policy asks the host's
  `FilePort.stat` for `FileStat.resolvedPath`; a host that leaves it null is
  held to the path as written. A declared directory that is not there yet
  is followed through the nearest one that is, the file a link leads to is
  held to the declared extensions, and a place the person chose for
  `client.saveFile` is theirs. A write into the workspace or the temp
  directory does not follow a link out of it.
- A `client://` reference is weighed, and the person asked, once. A write
  through one is held to the declared `maxSize`. `client://temp` is the
  host's scratch area and falls under no file category; its requests name
  the actions `resource.temp.read` and `resource.temp.write`.
- Stored decisions written at the same time are all kept: writes to one
  server's record take turns.
- Channels (spec 08 §8.6):
  - Starting a channel that is running changes nothing; it opened a second
    listener and delivered every message twice.
  - A `channel.toggle` that stops ends the run under the callbacks of the
    action that started it.
  - A restart after an error delivers each message once, counts toward
    `maxRestarts` until a message arrives, and is cancelled by a stop or a
    revocation; a restart whose start fails is reported through `onError`.
  - `onMessage`, `onConnect` and `onDisconnect` read the message envelope
    as `event` (`{{event.payload}}`), as `onError` does; `data`,
    `channelId` and `error` are kept.
  - An error that ends a channel reports its disconnect, once.
  - A start that fails carries its code to the action; an operation the
    channel type does not have is `UNSUPPORTED`.
  - A callback of a channel definition may be a list of actions, as every
    action slot may.
  - A WebSocket that closes reads `reconnecting` while it retries and
    `disconnected` when it does not, and `onDisconnect` fires once; it
    stayed `connected`. One that opens after its channel was stopped is
    closed.
  - A start asked for from an embedded view carries the view's origin, as do
    its reconnections and restarts, and is held to what the embedding
    application holds.
  - A stop takes effect as it is asked for; what is awaited is the
    transport. A socket that is slow to close, or does not, holds up no
    other channel under a revocation, or when its page is let go.
  - Each run has a transport of its own, so a channel stopped while it opens
    starts again without waiting for the first. A stop from `onError`
    outranks `restartOnError`, and `restartChannel` ends the connection it
    replaces with its `onDisconnect`.
  - `heartbeatTimeout` counts from the first ping nothing answered. One as
    long as the interval never fired.
  - A socket silent past `heartbeatTimeout` is closed. It was left open
    beside the one that replaced it.
  - An attempt that fails while a socket goes on trying leaves the channel
    `reconnecting`. Each connection has one `onDisconnect`, and a channel
    that never connected has none.
  - A refused WebSocket reconnect reaches `onError` and leaves the channel
    `disconnected`.
  - `{{channels.<name>.active}}` is true while the channel is connected or
    reconnecting; it was true for every declared channel.
    `{{channels.<name>.lastMessage}}` and `{{channels.<name>.error}}` are
    read. `{{channels.<name>.state}}`, `.active` and `.error` are redrawn
    when the channel connects, disconnects or fails, with or without a
    callback.
  - `channel.send` reads `data`, and `payload` for it (spec 08 §8.6.3).
- A channel definition's top-level `url` is read (spec 08 §8.6.1), and the
  callbacks written on a `channel.start`, `channel.restart` or
  `channel.toggle` action are called for the run it starts, after the
  definition's (§8.6.4).
- A page's lifecycle hooks (`onInit`, `onMount`, `onReady`, …) carry the
  page's route, declaration and declared version in their requests; they
  carried the application's alone.
- The standard policy reads the stored decisions before it weighs a request
  that came with no surface, so a revocation stored by an earlier session
  stands against the first request of a new runtime.
- The standard policy checks the trust level for a channel: at `basic`, a
  `client.websocket` or a file watch does not start.
- `PermissionManager.setServerId` with the server already in effect changes
  nothing, and a request waiting on the stored decisions while the server is
  named waits for that server's. A host that named the server after the
  first request began no longer loses a stored revocation or refusal.
- Asking for a whole category — the `upfront` categories at a page's
  opening and a `permissionPrompt` — goes through the
  windows the host registered (`requestPromptHandler`, then
  `registerPromptHandler`). `PermissionManager.requestAll` takes the
  `request` to hand over, and asks only for a category that waits for the
  person: one that needs no consent is granted and one the page cannot have
  (trust level, declaration) is refused, without a window.
- A refusal the person left is held for a request with no surface as it is
  where there is one (`PermissionManager.holdsRefusal`): a lifecycle hook's
  request no longer goes out against a stored denial.
- An `upfront` category is asked for once (`PermissionManager.requestUpfront`):
  an answer that was not stored is not asked for again at the next page, and
  a category revoked since is.
- Error code `FAILED` (spec 08 §8.2.5): a host part that fails without
  naming a code reaches a document that declares `1.5` as `FAILED`, for
  client actions, `client://` reads and `openUrl`. A document of an earlier
  version receives the message with no code, as before. The same holds for
  a confirmation part, a permission part's `revoke` and a host that takes
  an action whole (`clientActions`): for a `1.5` document their uncoded
  failure is `FAILED` and reaches `onError`. A `fileInput` picker that
  fails without a code is `FAILED` for a `1.5` document (`picker` below it).
- The copy control of `codeEditor`: a clipboard part that throws something
  other than `HostError` is reported to the host's `FailureSink` as `FAILED`
  and no longer leaves the press as an unhandled error.
  A channel whose transport fails carries the code the host named, or
  `FAILED`, in its `onError` under the same rule. A page's channel, and
  the page-open notice, are judged by the version the page declares.
  `HostErrorCodes.failed`.
- A `permissions` entry the runtime does not read (a group written as a
  list, a category with no settings, an unknown name) is reported to the
  host's `FailureSink` as `permissions.declaration` and logged; the document
  opens and the entry declares nothing. Each entry is reported once. A declaration that is not an object
  no longer stops the document from loading.
- `PermissionManager.requestPromptHandler` — a prompt handler that is given
  the whole `HostRequest`. `registerPromptHandler` is unchanged.
- A word is asked of the host in the device's language where the document
  carries no `i18n` block and the host set no locale; it was asked in `en`.
- `NotificationRequest.host` carries the request of a `client.notification`.
- `RenderContext.word`, `wordOrNull`, `reportFailure`.
- `fileInput` chooses through `FilePort.pick`; the `codeEditor` copy control
  writes through `ClipboardPort`; `openUrl` opens through `LinkPort`.
- The conformance claim states `party: runtime` and version `1.5`.
- `SpeechPort`, `NotificationPort` through the same gate as every part, and
  `RuntimeCapabilities.clientChannels` — a host takes a channel whole, of a
  type of its own too.
- `system.microphone`: `voiceInput` of a document that declares 1.5 is
  weighed under it.
- `readOnlyPaths` and `protectedPaths` hold for a document that declares 1.5
  (spec 07 §7.4.1): a state write the trust level does not admit is refused.
- Channels: a message has the payload of its type, `events` and `pattern`
  select what a watch reports, and a poll runs its `action` or `tool`, for a
  document that declares 1.5 (spec 08 §8.6.2). `binding` receives the payload.
- `codeEditor` highlights the languages the specification names and draws the
  seven named themes.
- `{{client.file.*}}` and `{{client.system.*}}` read what an action chose,
  read, wrote or asked for; `{{client.theme.*}}` reads every slot of the
  host's theme.

### Changed
- The runtime does not weigh a call before making it. Trust levels, the
  declaration check, consent and stored decisions are applied inside the
  standard policy, for a host whose permission part it is.
- The page-opened notice: the host's `PermissionPort.pageOpened` is called
  with the page's declaration in effect when a page opens.
- Depends on `flutter_mcp_ui_core` ^0.8.0.

### Fixed
- **`ResourcePort.restored` names the server** (`Stream<ResourceServer>`;
  `ResourceAddress.server` gives it). A connection restored to one server
  read again and subscribed again every declaration on the screen, those of
  other servers too, and twice when two servers came back together. Only the
  declarations of the server that is back are read now (spec 03 §3.5.6).
- A `resizable` drag wrote sizes such as `204.9999999999999`: the fractions
  of each move were summed into the size. The size is whole logical pixels
  now, in the bound value and in both events, and a kept ratio is the ratio
  the drag began with.
- A page's own state lasts as long as its application runs (spec 01
  §1.6.1). The runtime keeps what each page held, by route, and a page
  opened again starts with it: after the person went back from it, and after
  the host took the view away with the runtime still running. `state.initial`
  is where a page starts the first time; a runtime that ended keeps nothing.
  `MCPPageWidget` takes the route it was opened at (`routePath`).
- A write to `app.<name>` was not drawn until something else changed where
  the page holds the same name: the page did not pass the application's
  change on. It passes it on as a change of `app.<name>`.
- What a definition shown in a `view` holds — its state and the state of its
  pages — was lost when the view went off the screen (the host took the
  application's view away, the page around it was left). The runtime keeps
  it by the view's place and source, and the view shown again goes on with
  it; `props` are those of the new mount.
- `MCPUIRuntime.snapshotState()` gives everything the application holds as
  plain JSON (its own state, each page's, each embedded definition's), and
  `restoreState(snapshot)`, called after `initialize`, starts another runtime
  from it. `stateManager.getState()` holds the application's own state only
  for a `1.5` document, so a host that carried it to a rebuilt runtime lost
  what the pages held.
- A plain `dataTable` (none of `editable`, `virtualScroll`,
  `resizableColumns`) read only `center` from `columns[].align`: `end` cells
  stayed at the start. Both render paths read every value now, and the
  heading stands on the same side as its cells. In the laid-out grid an
  `end` or `center` cell of a resizable column sat 8 past its heading, and
  in a right-to-left place dragging a column divider resized the wrong way.
- `markdown` bullets are drawn (a dot, a ring, then a square by depth)
  instead of written as glyphs a font may not have.
- A `markdown` list item indented under another showed as a paragraph with
  its marker; it is now an item one level deeper (spec 10 §10.17).
- A `resizable` handle painted the whole area it takes drags on, which with
  handles on every side framed the box and covered its content. It paints a
  thin mark now: a short bar on an edge, the two outer sides of a corner.
  The area that takes the drag is unchanged.
- A `markdown` quote with no `textColor` painted white: it now takes the
  text color around it, like the body.
- **In a right-to-left place, what the specification calls `start` was the
  left.** A left-to-right application sees no difference. Now following the
  text direction:
  - the `topStart` / `topEnd` / `bottomStart` / `bottomEnd` corners of a
    `borderRadius`, in every widget that reads one (`inkWell` did not read
    these names at all and now does; `all` fills the corners a map does not
    name, where it used to replace them);
  - a `dataTable` column with `align: end` in an editable or resizable
    table, whose text followed the direction while its cell did not;
  - the `end` handle of `resizable`, which also changed the height;
  - the indent of `tree`, `fileExplorer`, `menu` and of a `markdown` list
    or quote, and the gaps of `pagination`, `colorPicker` and a masonry
    grid;
  - where a `popover` hangs from its anchor, the accent edge of `banner`,
    the clear button of `signature`, the status marks of `mediaPlayer`, the
    label cells of `spreadsheet` and `gantt`;
  - the direction a page comes in from in a horizontal `slide`,
    `sharedAxis` or `cube` transition.
  `left` / `right` values a document writes stay fixed sides, and drawing in
  data coordinates (charts, plots, canvas, the bars of a timeline) does not
  mirror.
- `segmentedControl` reads `labelStyle` (02 §2.6.19), the text style of its
  option labels, in all three variants. A style that names no colour leaves
  the control's own colours for selected and unselected options.
- **An `Alignment` is read one way in every widget.** The `Start` / `End`
  names (`topStart`, `centerEnd`, ...) follow the text direction, as 02
  says of the type; only `stack` and `indexedStack` did. `align`, `box`,
  `fittedBox`, `fractionallySizedBox`, `animatedAlign`, `animatedContainer`,
  `badge`, `iconButton`, the dialogs, `kenBurnsImage` and gradient `begin` /
  `end` / `center` put them on the left whatever the direction, and `image`
  did not know the names at all and centred. Left to right nothing moves;
  right to left, `Start` is now the right. The `Left` / `Right` names stay
  visual. An `{x, y}` pair and a binding are read everywhere too — a pair
  was ignored outside decorations and stopped `stack` with a type error.
  `WidgetFactory.alignmentOf` / `readAlignment` are the reader for custom
  factories; `parseAlignment` keeps answering in visual coordinates.
- A page's content narrower than the page stood on the left whatever the
  text direction. It starts on the side text starts from: unchanged left
  to right, on the right where text runs right to left. Content that fills
  the page is not moved.
- `segmentedControl`: a label wider than its segment broke inside the word
  ("App / Play / er") and grew out of the control. A label stays on one line
  and ends in an ellipsis when it cannot fit. The default variant no longer
  pads its segments a second time, which gives the label 32 more logical
  pixels of each segment; a control with room to spare is that much narrower.
- A page of an application has its own state (01 §1.6.1), in a document that
  declares 1.5 or later: it starts from its `state.initial` the first time
  the page is opened, what it writes stays with it, and it lasts as long as
  the application runs. A name the page does not hold is the application's; `app.<name>`
  is the application's whatever the page holds, and `page.<name>` the page's
  own. An unprefixed write goes to the first scope that holds the name, else
  to the page. A tool response is merged into the state of the page the
  action ran in, a resource subscription writes where it was made, and a
  channel's `binding` is written in the scope that declared the channel. The
  pages of an application shown by `view` follow the same rules. A document
  below 1.5 keeps one state for the application and its pages
  (`DslRule.pageState`). `PageState` is the page's scope;
  `StateManager.application`, `read`, `write`, `getOwn`, `setOwn` and `holds`
  are how a scope is addressed.
- `MCPUIRuntime.writeResource(uri, binding, value)` — how a host hands over
  what it read for a `resource` action (`read`, `list`, `subscribe`): the
  value is written where the action ran, the state of its page where the
  page has its own. `runtime.stateManager` is the application's state and
  does not reach a name a page holds. A host that calls
  `registerResourceSubscription(uri, binding)` for a subscription an action
  made keeps the place the action ran in.
- A document that declares 1.5 gets what a resource action wrote and nothing
  else (`DslRule.resourcePayloadOnly`, spec 01 §1.7.5.1): a `read` answered
  through the host's subscribe callback keeps an array whole, where it kept
  the first item, and a change of a subscribed resource no longer adds one to
  a state name `notificationCount`. A document below 1.5 keeps both; a
  resource's `onUpdate` is where a 1.5 document counts.
- A change of a subscribed resource whose text is not JSON is stored as that
  text, as hosts that read for the runtime store it. `handleMCPNotification`
  dropped it. Text the server names JSON (`mimeType`) that does not parse is
  still not applied (spec 04 §4.5).
- `destroy` lets go of every declared resource of the runtime, a page's and
  an embedded definition's too while they are still drawn, and asks the host
  for nothing afterwards.
- An application that declares `channels` passes schema validation.
- `buildUI` takes `onResourceList`, the host's answer to a `resource`
  `list`: it had no such argument, so a host had no way to pass one.
- A `resource` action that fails gives `event.code` (04 §4.5): `UNSUPPORTED`
  where the host passes no handler for it, the code of the `HostError` the
  host threw, `FAILED` for anything else thrown. It gave only a message.
- A binding reads a computed value (`state.computed`, 03 §3.8): it resolved to
  nothing, for the application's as for a page's.
- `state.computed` and `state.watchers` of a page of an application, routed
  or shown by `view`, and of a definition `view` embeds, are in effect while
  it is mounted: they were read only for the application and for a page a
  runtime holds alone. A computed value that reads itself resolves to null.
- `constraints` of `box`, `container` and `animatedContainer` reads a binding,
  for the object and for each limit in it, as `width` and `height` do. A bound
  value was ignored. `WidgetFactory.constraintsOf` is the reader.
- A page of an application is drawn with its `state.initial` from its first
  frame. It was drawn once with every binding to that state empty, and a
  widget that cannot take an empty value raised an error in that frame.
  `StateManager.seed` and `announce` are how the page does it.
- `animatedContainer`: a `width` or `height` that had no value and gets a
  number, or loses it, is taken at once. Flutter raised "Cannot interpolate
  between finite constraints and unbounded constraints" on every frame of the
  change. A size that changes between two numbers is animated as before, and
  the child keeps its state.
- **A permission granted too late performs nothing** (spec 04 §4.15). A person
  who allowed an action after its page, view or application had ended, or after
  a `cancel`, had it performed: a command ran, a file was written or read, the
  clipboard was read. The answer is now kept as a decision and the host's part
  is not called. The same holds after a confirmation, for a channel being
  started and for a capture. A question that was waiting behind another is not
  put for what has ended. `HostRequest.isAwaited` tells a host that asks by
  itself, and `HostRequest.requireAwaited()` ends the call for it.
- A capture or another stream the host opened after its page had gone is
  closed; it went on with nothing to end it.
- A `cancel` ends every `client.*` action and a `resource` read that is
  `cancellable`, as it ends a `tool` action (spec 04 §4.15): `onCancel` runs,
  the result is `CANCELLED`, and an action cancelled while the person was
  asked is not performed. It ended `client.httpRequest` and `client.exec`
  only. The wait of every client action ends with its page.
- A `cancel` ends a `parallel`, a `sequence` or a `batch` that is
  `cancellable`, with what is under way in it, and runs its `onCancel` (spec 04
  §4.15). It ended nothing. A group that was waiting when its page ended does
  not go on to its next action.
- An application embedded in a `view` runs the hooks of its pages before its
  own `onUnmount` and `onDestroy` (spec 06 §6.8.3), and one whose widget the
  host removes does the same. They ran side by side.
- The first page of an application embedded without `route` has its initial
  state set and runs its hooks. Read from a uri, it shares the state of its
  application, as it does when `route` names it.
- What takes a tap is at least 48×48 to the touch from 1.5 on. It is drawn at
  its own size; a small one takes more room.
- `excludeFromSemantics: false` shows a widget again in a part that is hidden.
- A widget an animation has moved takes touches where it is drawn, also
  outside the bounds of its parent.
- From 1.5 on a `fileInput` keeps its value when the picker, or the crop step
  of every image picked, is closed.
- A runtime being destroyed whose widget is taken off meanwhile runs its hooks
  as it does when the widget stays: the pages, then the application. What a
  page or embedded definition started ends before its hooks in both cases, and
  its channels stay until they are done.
- One runtime shown by two widgets of a host at once — an application opened
  again while its last screen slides away, a dashboard beside the application —
  takes the callbacks, theme and brightness of the one that appeared last, and
  of the one that stays when that is gone. A widget that left reset the
  brightness for the other and raised an error, and both drew the
  application's one navigator; the pages now move whole to the later one. A
  host that draws the application at another place of its tree keeps the open
  pages as before.
- An application follows the localizations of its host: the back button, date
  and time choosers and the text selection menu were in English whatever the
  host gave. A document without an `i18n` block takes its direction from the
  host too.
- The volume control of `mediaPlayer`, and a `popupMenuButton` drawn as an
  icon, take their names from the host's words.
- `lockOrientation` is released when no page of the runtime is on screen.
- `===` and `!==` in an expression were always false.
- `then` / `else`, `onTimeout`, `onCancel`, `onComplete`, `onAllComplete`,
  `onAnyError` and the change and drag handlers of several widgets dropped a
  list of actions.
- `rating`, `popupMenuButton` and `textFormField` fired without
  `event.value`; `increment` and `decrement` did not take a binding.
- A page state named like a theme token was hidden by the token.
- A field lost what was typed when widgets above and below it were hidden.
- A `textInput` with `debounce` did not show what its rules said.
- `offlineFallback` follows the network where it has no `isOnline`.
- `sync.status` is `online`, `offline`, `syncing` or `error`; it read `idle`.
- `runtime.platform` names the operating system from 1.5 on; an earlier
  document reads the device class.
- `event.code` and `event.details` of a `tool` action's `onError` carry what
  the tool named: in the body of an `isError` result, in its `error` object,
  or in a `HostError` the host threw. Only the message was carried.
- An `isError` result of a tool on another origin is a failure, and so is one
  with no text. Both ran `onSuccess`.
- `destroy()` completes within five seconds in all, whatever a hook, a tool,
  an unsubscribe or a channel leaves unanswered. It never completed where an
  application's `onDestroy` was not answered. An answer that comes after it
  writes nothing and fires no callback, and a second call joins the first.
- `destroy()` of a runtime still on screen runs `onUnmount` and `onDestroy`
  of the pages, views and widgets it shows, before the application's.
- A trust level set before `initialize` governs the application's `onInit`,
  which ran under `basic`.
- An application opened on an inner route pauses the pages under it: they
  receive `onPause` after `onReady`, and `onResume` when the person comes
  back. They received neither.
- `onPause` waits for `onReady` where the page is covered while `onInit` is
  still under way.
- The platform's back returns to the previous page of an application drawn in
  a host's own navigator, and on the root route is left to the host (spec 06
  §6.6.1). On Android it closed the whole host from the root route, and left
  the application from an inner one.
- `onUnmount`, `onDestroy`, `onPause` and `onResume` act wherever a definition
  is mounted (spec 01 §1.5.2). They ran while the tree was being taken down
  or rebuilt, where a state write failed for a widget a condition removed.
  They now begin once that is done, under the declaration the definition was
  drawn under, and `destroy()` waits for them, five seconds at most.
- `onUnmount` of a page document and of an application runs, when the host
  removes the runtime's widget or destroys the runtime. It never ran. A
  definition the host shows again runs `onMount` again.
- A channel stopped while its transport does not close can be started again:
  the runtime waits five seconds at most for a host's close. A start, a
  `channel.stop` and a `channel.restart` waited for it without end.
- A `client.websocket` of a document that declares 1.5 is tried again only
  under `restartOnError` (spec 08 §8.6.5). It was tried again whatever the
  document wrote; a document below 1.5 keeps that
  (`DslRule.restartAsDeclared`).
- An object or an array written to a file or the clipboard is JSON text (spec
  04 §4.12.3). It was written as `{a: 1}`.
- A path of `client`, `channels`, `permissions`, `sync` or `i18n` reads the
  same alone, inside a sentence and inside an expression, and is drawn again
  when it changes. The state of a channel a page declares is drawn before the
  channel is started. `{{client.*}}` was empty in a sentence and kept for a
  minute.
- `client.httpRequest` and `client.exec` end at a `cancel` by id where the
  action is `cancellable`, and with their page.
- A parameter of the wrong type fails through `onError`; it left the action
  as an unhandled error.
- A byte range of `client.readFile` that cuts a character gives the text it
  holds.
- The result envelope's `timestamp` is in UTC.
- A page's channels end with that page alone, start again when it is returned
  to, and one that is slow to start holds up no other.
- **`excludePaths` holds, for a document of every version.** What a
  declaration leaves out is refused, wherever links lead, and a listing or a
  watch does not hand it over. It was not read. Globs in `paths` admit what
  they match; they admitted nothing.
- `client.listFiles` reads `pattern` as a glob (`*.json`), which failed as a
  regular expression. A document that declares a version before 1.5 keeps a
  pattern that reads as a regular expression.
- `client.saveFile` also reads the suggested name from `defaultName` and
  `suggestedName`, `client.clipboard` reads its operation beside the type
  and as `operation`, and `client.selectFile` hands `defaultPath` to the
  host (`FilePickOptions.defaultPath`).
- `{{channels.<name>.…}}` reads the channel inside a sentence and inside an
  expression, and what was drawn from it follows its state, its messages and
  its errors. It read nothing on a page.
- `{{permissions.<name>.status}}` is no longer told by an answer about one
  file or one of several hosts.
- `onExit` and `onOpenApp` belong to the runtime they are given to: with
  several open, each closes itself. The last one given served all.
  `NavigationActionExecutor.setOnExitCallback` and `setOnOpenAppCallback`
  serve the runtimes that were given none.
- A chooser the person closed answers `CANCELED` for `client.selectFile` and
  `client.saveFile` in a document that declares 1.5 (spec 08 §8.2.5). An
  earlier version receives a success with no data, as before.
- `client.saveFile` works where choosing and saving are one act (Android,
  iOS, a browser): `FilePort.pickSaveLocation` is handed the bytes and
  answers a `SaveLocation`, written or to be written.
- A filter of `*` offers every file; it was handed to the host as an
  extension. `fileInput` offers every file where `accept` holds a MIME
  pattern beside extensions; the pattern's files were left out.
- An answer about `client.listFiles` kept for its path is found again; the
  person was asked at every listing.
- A request whose link leads out of the declared paths is refused before the
  person is asked, not after.

## [0.10.1] - 2026-12-22

### Added
- A page's own `permissions` declaration governs the client actions fired from it (spec 08 §8.4.2). A page reached through a route keeps its declaration; it was dropped, and only the declaration of the root definition applied. Each category the page declares is the page's, each one it leaves out is the application's. `PageDefinition.permissions` carries it, `PermissionsConfig.inEffect` combines the two, and `PermissionManager.checkAndPrompt` · `checkOnly` · `isPathAllowed` · `isDomainAllowed` · `isCommandAllowed` take the page's declaration as `page`.
- A permission declaration written as the specification shows it is read: the nested form (`{"file": {"read": {...}}}`), the field names `paths`, `extensions`, `domains`, `commands` and `methods`, a `maxSize` with a unit (`"10MB"`, powers of 1024; `FilePermissionConfig.parseByteSize`), `system.notification`, and a `system.info` list. Such a declaration was read as declaring nothing, so its actions failed with `PERMISSION_DENIED`. The dotted (`"file.read"`) and short (`fileRead`) spellings and the `allowed*` field names read as before.
- `client.writeFile` and `client.saveFile` write `encoding: base64` content as its bytes, so bytes read with `encoding: base64` are written back unchanged (spec 04 §4.12.3). `append: true` adds the bytes to the end of the file.
- `ResourceResult.errorCode`: a `client://` read or write refused in a browser carries `UNSUPPORTED` (spec 08 §8.2.5); it carried a message only.

### Changed (to what the specification states)
- A channel is held to its category where the declaration in effect declares it (spec 08 §8.6.2): `client.watchFile` and `client.watchDirectory` to the `file.read` paths, `client.websocket` to the `network.websocket` hosts. A channel the declaration does not admit, or whose category the user denied or revoked, stays `disconnected`, its `onError` fires with `PERMISSION_DENIED` and the `channel` action that asked for the start fails with it. A start asked for by a `channel` action prompts the user when the category waits for consent; a channel starting on its own does not start until the consent is given. A document that declares nothing for the category runs its channels as before, at any trust level. A page-scoped channel is held to its page's declaration laid over the application's.
- A page that declares a permission category is held to its own declaration of it. An action the application's declaration admitted and the page's does not is refused with `PERMISSION_DENIED`; before, the page's declaration was not read.
- A `system.info` declaration that lists items (`["platform", "memory"]`) hands back those items only from `client.getSystemInfo`. `true` covers every item as before.
- An encoding name the host does not know fails with `UNSUPPORTED` on `client.readFile`, `client.writeFile` and `client.saveFile`; it was read and written as UTF-8. The names are `utf-8` · `utf8`, `latin1` · `iso-8859-1`, `ascii` · `us-ascii`, and `base64`.
- `client.writeFile` with `encoding: base64` writes the decoded bytes; it wrote the base64 text. Content its encoding cannot carry fails with `INVALID_CONTENT` and writes nothing.
- A `maxSize` that is not a size throws a `FormatException` when the declaration is read.

### Fixed
- A declared file extension matches with or without its leading dot and in any case; `json` did not match a `.json` file.
- `{{permissions.<name>.status}}` reads the permission's status (spec 08 §8.4.5) as an action under it would meet it on that page — `granted`, `denied`, `pending`, `revoked`, `unavailable` — and redraws when the status changes. It read `false`, and inside a sentence or a comparison (`"File access: {{permissions.file.read.status}}"`) it read nothing.
- `{{permissions.<name>}}` reads whether the declaration in effect declares the permission; a `file.read` declared for some paths read `false`. A path under `permissions` that names no permission (`permissions.canEdit`) is the document's own state again; it read `false`.
- `permission` / `revoke` withdraws the grant (spec 08 §8.7); it only wrote the word `revoked` into state. The grants stored for the permission are cleared, a grant the host gave is withdrawn, the next action or channel start under it asks the user again and stays `PERMISSION_DENIED` until the user grants it, an action running under it answers `PERMISSION_DENIED` at the revocation, and a channel running under it (`client.watchFile` under `file.read`) stops with its `onDisconnect`.
- A channel's `onError` receives `event.message`, `event.channel` and, for a refused start, `event.code`.
- `client.websocket` connects in a browser (it used `dart:io` alone and could not).
- `onConnect` of a `client.websocket` channel fires once the socket is open. It fired as soon as the start returned, also when the connection could not be made; the failed connection is now reported through `onError`, and with `autoReconnect: false` it fails the start.
- A channel that cannot start reports it through `onError` and no longer leaves an unhandled error or keeps the channels declared after it from being set up. `event.code` is `UNSUPPORTED` when the host cannot run the channel.
- In a browser, file and command actions and file watches answer `UNSUPPORTED` without a permission prompt first.
- `client.listFiles` on a declared path is no longer refused when the `file.read` declaration names `extensions` (a directory has none); the listing shows the files of the declared extensions and every directory.
- The stored permission decisions are read when a status, a prompt or a channel first needs them; constructing a runtime reads no store.
- A prompt handler the host registered, the grants the host gave and the server the decisions are scoped to are kept when a document's declaration is installed.
- `maxSize` is held against the bytes a write carries: text under its encoding, the bytes base64 content encodes, or the bytes themselves. It was held against the number of characters.
- A consent stored for one path or host admits a channel on that path or host only.
- `PermissionManager.setServerId` reads the decisions of that server; a status is never answered from another server's decisions.

### Added (host API)
- `PermissionStorage.clearEveryServer()` clears every decision stored on the device, whichever server it was stored for — for a host on a device several accounts share. A running `PermissionManager` drops what it holds with it.
- `PermissionManager.recordDecision(permission, decision, {scope})` records a decision the host took from the user on its own surface; it stands as one given in the runtime's prompt. `PermissionManager.hostCannotDo`, `PermissionManager.statusOf`, `isRevoked`, `revocations`, `statusRevision`, `ready`, `canonicalName`, `promptHandler`, `serverId`, `channelRefusal`, `admitChannel`; `PermissionStorage.serverId`. `PermissionManager.grant` ends a revocation.
- `PermissionsConfig.websocket` (`network.websocket`, `{"domains": [...]}`), `PermissionChecker.checkWebSocket`, `checkChannel` and `config`.
- `ChannelManager.startRefusal`, `stopChannelsRequiring`, `ChannelRefused`; `admit(channelId, surface:)` decides a start ahead of it, asking the user on the surface, and answers a `ChannelRefused` when the channel may not start; `declareOnPage` records the declaration of the page that declares a channel. `ClientPermissions.getChannelPermission`.
- `ActionHandler.channelManager` and `permissionStatusRevision`; `StateManager.touch`.

## [0.10.0] - 2026-12-22

### Added
- `client.readFile` reads bytes: `encoding: base64` returns `content` as base64, and `offset` / `length` select a byte range so a large file is read in parts (spec 04 §4.12.2). Text reads take the same range and keep whole characters: a UTF-8 range that would split a character is narrowed to the characters inside it, or widened to one when it holds none. The result carries `encoding`, `offset` and `length` (the bytes actually read, so the next part starts at `offset + length`) and `size`. An `offset` past the end fails with `INVALID_RANGE`; one read above `FileActionExecutor.maxReadBytes` (default 16 MiB) fails with `TOO_LARGE` and `details.limit`. A missing file fails with `NOT_FOUND`.
- `PermissionStorage` and `PermissionDecision` are exported. A host capability that shares the person's consent with the screens — HTTP from an app's JS under one grant per app — reads and writes the same record the `PermissionManager` keeps: the app as the server id, the permission type (`network.http`), the scope (the host name).
- `client.httpRequest` `responseType` (`json` · `text` · `base64`) sets the form of `event.data` (spec 04 §4.12.5); `base64` hands back the body bytes. Absent, the content type decides as before.
- `client.readFile`, `client.writeFile`, `client.listFiles` and `client.exec` refused in a browser carry the error code `UNSUPPORTED` (spec 08 §8.2.5); they carried a message only.

### Breaking (behaviour)
- `client.readFile` `size` is the whole file in bytes. A text read reported the number of characters, which differs for any non-ASCII text.
- A read above `maxReadBytes` — a whole file without a range, or a `length` above it — fails with `TOO_LARGE` instead of loading the whole file; the file is read in parts with `offset` and `length`, as text or as base64.

### Changed
- Depends on `flutter_mcp_ui_core` ^0.7.7 and `mcp_bundle` ^0.4.17.

## [0.9.8] - 2026-12-16

### Fixed
- `theme.fonts` (spec 05 §5.17) is applied. Each family's `weights` files
  load through the same asset resolver as every `AssetRef` (and `http(s)` by
  GET) under an engine family name that carries the file references, so two
  documents' same-named families stay apart. Text naming the family — inline
  `style`, typography roles, `ThemeData.textTheme` — draws with it, with the
  declared `fallbacks` after it and `variableAxes` set from the weight
  (`wght` follows `fontWeight`, other axes their default). An embedded
  layer's family comes from its own theme, else the layer above.
- `fontFamily` as a list (§5.4.2) is the family and its fallback chain; it
  used to fail the text style.
- A typography role's `fontFamily` reaches `variant` text; it was dropped.
- `numberField` keeps what is typed: `-` no longer empties the field and `3`
  no longer turns into `3.0` while typing. Text that is not a number yet
  leaves the binding unchanged; leaving the field shows the display form; a
  value changed from outside replaces the text.
- `numberField` with `decimalPlaces: 0` shows `200`, not `200.0`, and its
  stepper writes integers; typed and stepped values are rounded to
  `decimalPlaces`.
- `otpInput` takes a bound value changed from outside — clearing the binding
  clears the cells — and runs `onComplete` once when the code fills, not
  again for each key pressed on a full code. A key pressed on a filled cell
  replaces its character, and every cell write leaves the caret after it.

### Removed
- The internal `FontManager` placeholder (`src/theme/font_manager.dart`, not
  exported): it loaded nothing yet reported fonts as loaded.

## [0.9.7] - 2026-12-15

### Added
- `view.route` (spec 02 §2.13.1): with an application source, the page of
  that key in its `routes`, shown as part of the application — its theme and
  language layer with the page's own `theme` over it, its state and
  lifecycle, the page's initial state for keys the application lacks, the
  page's lifecycle. A key `routes` does not hold, or `route` on a source that
  is not an application, fails the view to its `fallback`.
- `ThemeManager.setLayerTheme` — replaces an embedded layer's own theme.

### Fixed
- Navigation from inside an embedded application moves within its view,
  among its own routes. It moved the embedding screen instead. Back returns
  through the pages the view moved to, then leaves. A move an embedded scope
  cannot take is reported to the action, never performed on the embedder.
- Two `view`s of one source side by side failed the whole row with a
  duplicate-key error.
- A dashboard shown through `view` ignored its `dashboard.onTap` and
  `dashboard.refreshInterval`. Both now hold as on a host's dashboard
  screen; parts with their own tap keep it.

## [0.9.6] - 2026-12-15

### Fixed
- An embedded document reads its own `i18n` block (spec 12 §12.10). A `view`
  handed the embedded subtree the embedder's table, so a board's page with
  its own translations showed `!!indoorAir` on every tile.
- `view.theme: "own"` takes effect. The value was accepted and ignored; the
  embedded subtree always drew with the embedder's theme.
- `view` enforces a nesting depth and detects a source that embeds itself
  (spec 06 §6.11.4); either fails that view to its fallback instead of
  recursing. `ViewFactory.maxDepth` (default 8) is the host setting.

### Changed
- Theme and language resolve over the layer chain (spec 06 §6.11.5): an
  embedded document's own items first, the embedder's for what it does not
  declare, enforcing layers before both. `view.theme` defaults to `own` — a
  document with no theme of its own looks the same as before — and
  `view.i18n` is new; `"inherit"` on either puts the embedder first.
  A layer's color scheme is one unit; mode and the active locale are items.

### Added
- `theme.enforce` and `i18n.enforce`: a document's theme or language comes
  first for everything it embeds.
- `i18n.locale`: a document's own choice of active locale, literal or bound
  to its state (`{{app.language}}`), before the host's `setLocale`.
- `MCPUIRuntime.enforceHostBrightness` / `enforceHostLocale` (and on the
  engine, `ThemeManager`, `I18nManager`): the host's value comes before every
  document's choice, for a user who asked for one setting everywhere.
- `ThemeManager.embedded`, `I18nManager.embedded` and the
  `PresentationLayer` chain they share.

## [0.9.5] - 2026-12-15

### Fixed
- A document's `light` or `dark` theme is kept under a host brightness
  (spec 05 §5.2). `setHostBrightness` overrode every mode, so a bundle that
  chose its scheme, in its definition or in state `theme.mode`, always showed
  the player's. The mode now resolves by one rule for the colour tokens,
  `flutterThemeMode` and the render cache alike: the document's mode, and
  for `system` the host brightness, else the platform's. The colour path
  also reads the state key `theme.mode` now; it read only
  the declared mode, so a state switch to `dark` gave a dark scheme with light
  colour tokens.
- A declared `theme.mode` bound to state (`{{app.themeMode}}`, spec 05 §5.2)
  works. The binding text was taken as the mode and refused, so the theme
  was not applied at all. The bound value now stands in for the declared
  mode and is re-read on every state change; a value other than `light`,
  `dark` or `system` counts as `system`. A binding wins over the state key
  `theme.mode`.
- The active form factor follows spec 14 §14.1.3: the page's
  `responsive.formFactor`, then the application's, then a `FormFactorScope`
  the host placed above the runtime, then the window width. The runtime
  covered every host scope with one derived from width and read neither
  document pin. `{{runtime.formFactor}}` resolves to the active class.
- Custom width boundaries (spec 14 §14.1.2) are applied. `theme.breakpoints`
  validated but the width classification used fixed values. The boundaries
  now come from `theme.breakpoints`, overridden per boundary by the
  application-level `breakpoints`; a boundary left out keeps its default.
- An embedded `view` stopped updating. Its origin subscriptions were keyed by
  connection and uri across all views, so when a tile was rebuilt the new
  view's subscribe replaced the old view's watch and the old view's
  `onUnmount` then cancelled the new one's. Subscriptions are now per
  embedded scope.
- An embedded `view` threw on every update after the element it was first
  built under was replaced (a Null check from `MediaQuery`). It renders
  through its own element, and readers of a render context's build context
  skip one that is no longer mounted.
- One failed render of an embedded `view` keeps the last frame on screen and
  the next update renders again, instead of ending the tile's updates.

### Changed
- Depends on `flutter_mcp_ui_core` ^0.7.4 (application and page schemas accept
  `responsive`).

## [0.9.4] - 2026-12-15

### Added
- One plot engine (`lib/src/widgets/advanced/plot/`) under every plotting
  widget: axes with `step`, nice (1-2-5) `ticks` and `log` scale; number
  `format` (`decimals`, SI prefix, grouping); measure (`unit`, `min`, `max`,
  `decimals`, `normal`, `limits`, `deadband`) with ISA alarm levels and
  hysteresis; samples `{t, v, q}` with OPC UA quality and `staleAfter`;
  faithful drawing (per-pixel min/max by default, LTTB, gaps, clip marks);
  a summary for assistive technology and `summaryTo` (spec 1.4
  §10.2.2–§10.2.7).
- `trend` (§10.33): time-based live plot. A ring buffer per series kept
  across rebuilds, `roll` and `sweep` with trigger, left and right axes,
  limits and normal band, held readings, single and dual cursors, zoom with a
  "Live" return, `onLimit`, `summaryTo`. 10 000 samples draw in one frame.
- `linearGauge` (§10.34), `xyPlot` (§10.35, linear or log axes, cursors,
  zoom) and `spectrum` (§10.36, windowed FFT or supplied bins, dB, averaging,
  peaks, waterfall).
- `gauge` takes `measure`, `unit`, `decimals`, `normal`, `limits`,
  `deadband`, `setpoint`, `ticks`, `quality`, `timestamp`, `staleAfter` and
  `onLimit`. A gauge without them draws as before.
- `chart` options `padding` (number, sides or `auto`), `frame`, `axisLabel`,
  `strokeWidth`, `xAxis`, axis `step` / `ticks` / `scale` / `format`, and
  `datasets[].strokeWidth`. `graph` takes `measure`, `padding`, `axisLabel`,
  `xAxis`, `width: "fill"` and sample objects in `data`. Defaults are
  unchanged.

### Fixed
- A small `graph` (under about 60 px) drew nothing: the fixed 40/20 padding
  took the whole plot. Padding now never takes more than half a side.
- Category labels on the x axis overlapped when there were many; overlapping
  ones are left out (`labels: "all"` keeps them).
- Axis labels ignored the system text size; they follow it now.
- `gauge` did not repaint when only a segment's colour, the angles or the
  range changed.

### Changed
- Depends on `flutter_mcp_ui_core` ^0.7.3 (the schema that accepts the new
  widgets and keys).

## [0.9.3] - 2026-12-14

### Added
- `client.notification` posts through a host port (spec 04 §4.12.9).
  `RuntimeCapabilities(notification: NotificationPort)` takes it; the port
  receives a `NotificationRequest` (`title`, `body`, `icon`, `severity`;
  `message` is read when `body` is absent) and answers null once posted or a
  `NotificationFailure`. Outcomes reach `onSuccess` / `onError`:
  `{shown: true}`, `NOTIFICATION_PERMISSION_DENIED` (OS permission refused),
  `NOTIFICATION_DISABLED` (this app's notifications turned off),
  `NOTIFICATION_FAILED` (anything else, including a port that throws).
  Without a port it answers `UNSUPPORTED` as before.
  `RuntimeCapability.notification` joins the declared set and the conformance
  claim's optional map when a port is wired.

### Fixed
- `client.*` arguments resolve their bindings. A button hands its action
  over unresolved (its `onSuccess` / `onError` bind `{{event.*}}` only once
  the result exists), and nothing on the `client.*` path resolved `params`,
  so `{{...}}` reached the executors as text — a notification body read
  `{{notifyMessage}}`, `client.storage` stored under the literal
  `{{storageKey}}`, file paths and URLs were the template. Arguments now
  resolve once, in the dispatching context, before the permission gate (which
  therefore weighs the path, URL or key actually used); `type`, `bindResult`
  and the callbacks keep theirs for the result.
- Trust levels recognise the permission names the gate asks with. The level
  table was keyed by shorthand (`http`, `systemInfo`, `notification`,
  `clipboard.read`) while `PermissionManager` asked with the
  `ClientPermissions` constants (`network.http`, `system.info`, ...), so HTTP,
  notifications, the clipboard and system info fell through to the unknown
  default and opened only at `full`. Levels now follow spec 08 §8.4.3:
  `basic` = system info, notification, clipboard read; `elevated` = also file
  read, HTTP, WebSocket, clipboard write; `full` = also file write, exec. The
  shorthand spellings keep resolving to the same levels.
- An action with no mounted `BuildContext` is checked against the trust level.
  That path checked only grants and allowlists, so a declared file read or
  HTTP request ran at any level, `untrusted` included.
- `media.*` acts on a `mediaPlayer` that is on screen but still opening
  (spec 04 §4.9). The player registered only once the host's open returned,
  so a Play pressed in that window got `MEDIA_TARGET_NOT_FOUND` and was
  dropped, with nothing retrying it. The action now waits for the open
  (up to 15 s); a failed open, or a host without
  media, is `MEDIA_FAILED` with the open's error on every call; a player that
  left, or an id no player has, stays `MEDIA_TARGET_NOT_FOUND`.
- The stdio example servers (`example/demo_mcp_server`, `example/demo_ui`) and
  the server snippets in the getting-started guide and the counter and
  realtime-dashboard examples exit when the client closes the connection.
  They waited on a future that never completed, so every closed client left a
  server process behind.
- README Quick Start draws a single `page`: it wraps the `buildUI()` result in
  a `MaterialApp` unless the definition is an `application`, which builds its
  own. Copied as written, the sample threw "No Directionality widget found"
  for a page.

### Changed
- A clipboard read prompts the user every time (spec 08 §8.4.3), whatever the
  trust level, `requireConfirmation` or a remembered decision; the answer is
  not stored, and with no surface to ask on the read is refused. A clipboard
  write is unchanged apart from needing `elevated`.
- `media.*` on a player whose open failed, or on a host without media, returns
  `MEDIA_FAILED` instead of `MEDIA_TARGET_NOT_FOUND`.
- `flutter_mcp_ui_core` floor `^0.7.2`.

## [0.9.2] - 2026-12-02

### Fixed
- `numberField.thousandSeparator` takes `string | boolean` (spec §2.6.12):
  `true` groups with `,`, a string is the separator, `false` leaves the
  digits ungrouped. `true` was used as the separator text, so 1250.5 showed
  as `1true250.50`.
- `numberStepper` reads its `binding` (§2.6.0). It only wrote it, so a stepper
  bound to a value showed `0`, below its own `min`. With nothing bound and no
  `value` it starts at `min`, or `0` without one.
- One §2.6.0 rule for every input widget: the bound path is shown, an explicit
  `value` + `onChange` pair wins over it, and the declared `value` stands
  while the path is empty. `numberField`, `numberStepper`, `rating`,
  `rangeSlider`, `checkbox`, `toggle` and `textInput` each had their own
  reading; `textInput` dropped the declared value under an empty path and
  ignored the explicit pair, the others ignored one of the three.
- `listItem` `title` / `subtitle` show an unresolved binding as empty
  (§3.3). They fell back to the raw expression, so a row without `email`
  showed `{{item.email}}`.
- `lottieAnimation` and `map` keep their declared `width` / `height` as empty
  space when the host supplies no surface (their `width` / `height` are fixed
  sizes). They collapsed to
  nothing, so the page laid out differently with and without the capability.
- `runtimePackageVersion` (the conformance claim's implementation version) is `0.9.2`.

### Changed
- `flutter_mcp_ui_core` floor raised to `^0.7.1`.

## [0.9.1] - 2026-12-02

### Changed
- `mcp_bundle` floor raised to `^0.4.16` (expression integer literals are integers).
- `runtimePackageVersion` (the conformance claim's implementation version) is `0.9.1`.

## [0.9.0] - 2026-11-30

### Breaking (behaviour)
- `UIDefinition.dslVersion` resolves per spec §1.7.1 through core 0.7.0: an
  absent or unrecognised root `version` is `1.0` (it was `1.4`), and `1.0`–`1.2`
  keep their stamp.
- The root `version` is never treated as the application's release number
  (spec §11.6.2):
  - `BundleUiReadAdapter.toDefinition` no longer copies the manifest's release
    number into the definition's `version`; the inline form declares `1.0`.
    The release number is served by `toAppInfo`.
  - Metadata read from the definition root (`appMetadata`) no longer carries
    the root `version`; the release number arrives with `ui://app/info`.
- `ApplicationDefinition.version` defaults to `1.0` when the definition
  declares none (it was `1.0.0`).

### Added
- A root `version` that is not a DSL version this runtime implements is
  logged as a warning (resolved value and where a release number belongs);
  the document still opens.
- `chart` (`line` · `area` · `bar`) and `graph` read the value axis, joins,
  markers and references of spec §10.2.1: `yAxis` `min` · `max` · `minSpan` ·
  `unit`, `curve` (`linear` · `monotone` · `step`), `points` (`all` · `none` ·
  `last`), `pointRadius`, `referenceLines`, `referenceBands`. `chart` takes
  them in `options` (and per dataset for `curve` · `points` · `pointRadius`),
  `graph` as top-level properties. Both draw through one implementation.
  Without them a chart draws as before.

### Fixed
- `chart` redraws when its values change and their count does not (a rolling
  buffer). It compared only counts and flags, so a live series kept showing
  the values it first drew.
- `graph` draws `area` and `scatter` (both declared, neither drawn), and a
  single value no longer divides by zero.
- `slider`, `datePicker` and `timePicker` draw `label` as the field label
  above the control (spec §2.6). The slider passed it to the value indicator
  shown only while dragging, and the pickers showed it only until a value was
  set. The slider's indicator now shows the value.
- A responsive value carrying only `default` (`columns: {default: 3}`) is
  resolved (§14.2.1 step 3); it was ignored and the slot took its own default.
- The app cache no longer reads the root `version` as a release number: a
  definition alone carries none (spec §11.6.3), so `CachedApp.version` is empty
  for it and `isUpdateAvailable` reports no update when either side is unknown
  (it compared DSL versions as release numbers, defaulting to `1.0.0`).
- `runtimePackageVersion` (the conformance claim's implementation version) is
  `0.9.0`.
- Examples declare the DSL version (`1.4`) in the application `version`.
- `client://temp` test no longer shares a file name with another test file
  running in parallel.

### Changed
- `flutter_mcp_ui_core` floor raised to `^0.7.0`.

## [0.8.9] - 2026-11-10

### Fixed
- A binding expression whose condition held `??` or `?.` before the ternary
  `?` (`{{(a ?? 0) > 0 ? x : y}}`) was split at the first `?` of `??`, so the
  condition was cut short and the value came out null (a progress bar fed
  such a value drew as indeterminate). The ternary split now takes the first
  conditional `?` at the top level, skipping `??`, `?.`, string literals and
  parentheses, and the matching colon is found by the same rule (spec 03
  §3.2.3: `?:` binds loosest, below `??`).

### Changed (dependency)
- `mcp_bundle` floor `^0.4.14` (the current release).

## [0.8.8] - 2026-11-03

### Fixed
- Option and item labels written as `{{binding}}` or `i18n:` strings are resolved
  in `segmentedControl` (all three variants), `checkboxGroup`, `radioGroup` and
  `popupMenuButton`. These read their list verbatim and drew the expression as
  written, so a localised app could not translate the choices; the other choice
  widgets already resolved the whole list first.

## [0.8.7] - 2026-11-02

Requires `flutter_mcp_ui_core` 0.6.13 (`slots` declared as an object, `state`
schema with `computed` and `watchers`).

### Fixed
- Expressions: array and object literals (spec 03 §3.2.1). `x ?? []` failed with
  `Array index without property name` once `x` was null, because `[]` was read as
  a path. `[1, a, 'x']`, `{a: 1}` and nested forms evaluate, and an array
  argument keeps its commas (`f([1, 2], 3)`).
- Bindings in text-valued properties are resolved where they were drawn as
  written: `dialog` action button labels (alert and simple), `navigationRail`
  and `bottomNavigation` labels and tooltips, `select` placeholder, `tabbar`
  labels, `alertDialog` / `simpleDialog` widget actions and options, the
  `appBar` close tooltip and the chip avatar text.
- `iconButton` reads icon names through the same resolver as `icon` (names such
  as `chat` and `restart_alt` drew the error icon), and accepts a binding or the
  codepoint / name-object forms.
- Template slot with `fallback: null` renders nothing; it drew the slot node.
- i18n: a flat dotted key (`"nav.home"`) resolves as well as nested objects
  (spec 12 §12.1: a map of key to string); nested and flat may be mixed.
- Services: `params` bindings are resolved at each call, and the result target
  is read from `binding` (spec) as well as `resultPath`.

## [0.8.6] - 2026-10-13

### Fixed
- Icon names: every Material icon resolves — all `Icons` names
  (`fact_check`, `groups`, `home_outlined`, …) and the font's own names where
  they differ (`10k`, `class`, `3d_rotation`), from a table generated from
  the Flutter SDK (`tool/generate_material_icons.dart`). Short legacy names
  still resolve; an unknown name still draws `help_outline`.
- Five short legacy names that are also Material icon names now draw that
  Material icon (spec §2.5.4): `cut`, `paste`, `tag`, `wallet`, `water`
  (were `content_cut`, `content_paste`, `label`, `account_balance_wallet`,
  `water_drop`).

## [0.8.5] - 2026-10-12

### Added
- `ToolCallSignal.current` — inside a tool executor, completes with
  `cancelled` · `timeout` · `pageRemoved` when the runtime stops waiting for
  the call, so the host can cancel it (`RequestOptions(cancel: …)`).

### Changed
- App title, page titles and navigation item labels resolve bindings
  (`{{i18n.*}}`, state) and follow the locale and the state.
- Pushed pages show the back button; the host close button is on the root
  page.

### Fixed
- `tool` actions: `cancel` ends a `cancellable` action's wait (`onCancel`,
  error code `CANCELLED`, `onError` skipped), removing the page ends the
  waits started from it, `timeout: 0` waits without limit on both the local
  and the origin path, a timeout reports `TIMEOUT` and is never retried, and
  a late result is dropped (spec §4.15 · §4.16).

## [0.8.4] - 2026-10-03

### Added
- `ThemeManager.scoped()`, `navigatorFor(RenderContext)`,
  `ActionHandler.navigatorKey` / `navigationHandler`,
  `DialogService.navigatorResolver` — the per-runtime pieces of the fix
  below.
- `MCPUIRuntime.conformanceClaim` — the runtime's conformance claim in the
  shape of spec §18.8 (`ConformanceClaim.toJson()`), listing the Profiles of
  §18.1 (`DslProfile`). It is derived from what is wired, so it never lists a
  Profile the runtime cannot honour: Core, Client, Bundle and Template always;
  Advanced when the §10.1 catalogue is registered and audio, video, web view,
  map and PDF are wired (§18.5 — chrome without the behaviour is not
  conformant); Composition with a host definition resolver; Payment and
  Location with their ports. `runtimePackageVersion`, `advancedCatalog` and
  `advancedBehaviours` are exported with it.

### Deprecated
- `ConformanceChecker` and `ConformanceLevel` — the v1.0 core / standard /
  advanced levels, judged by registered widgets only. Use
  `conformanceClaim`.

### Changed
- `physics` is the one name for scroll response on every scrollable, with
  the values `bouncing`, `clamping`, `never` and `always` (spec §17.3.2,
  §17.3.1a). `scrollView` and `pageView` read `physics` first and
  `scrollPhysics` as its legacy name; `pageView` accepted only
  `neverScrollable` and now takes the full set. The legacy values
  `neverScrollable`, `alwaysScrollable` and `tabBarView`'s `bounce` / `clamp`
  are still read. All eight scrollables read the value through one function,
  `readScrollPhysics`, which resolves bindings and responsive values — six of
  them read the raw property, so a bound `physics` was ignored.
- Requires `flutter_mcp_ui_core` ^0.6.9 (schemas declare `physics` on
  `scrollView` / `pageView`).

### Fixed
- Two documents on screen at once — two apps side by side, a dashboard, a
  preview beside its editor — no longer act on each other. Measured before:
  a navigation action in one app moved the other.
  - Navigation, dialogs and snack bars act on the runtime's own navigator
    when it drew one (an application), else on the navigator around the
    widget that acted (a page inside its host's navigator), else on the
    process-wide `NavigationService` key (`navigatorFor`). The process-wide
    key alone answered for whichever runtime attached last.
  - A shell's route → tab handler is held per runtime
    (`ActionHandler.navigationHandler`); `registerNavigationHandler` no
    longer writes the process-wide slot, so the shell registered last no
    longer takes every runtime's navigation.
    `NavigationActionExecutor.setGlobalNavigationHandler` stays as the last
    fallback for hosts that set it directly.
  - Dialogs go through one `DialogService` per runtime, so a dialog open in
    one document no longer refuses the next one in another.
  - Each runtime has its own theme (`ThemeManager.scoped()`): renderer, root
    contexts, dialog colors and computed values read the engine's theme, and
    `destroy()` resets that one. Two apps with different palettes drew with
    whichever was set up last. `ThemeManager.instance` remains the default
    outside an engine.
  - A page is told it was covered or uncovered (`onPause` / `onResume`) by
    its runtime's own route observer, and by the shared one a host may have
    put on its own navigator.
- A runtime placed where another one was now starts: `buildUI` keys its
  widget by engine. The second runtime used to inherit the first one's widget
  state, was never marked ready, and showed the progress indicator for good.
- `flow.alignment` (`start` · `center` · `end`) places each run along the
  main axis. It was stored and never used, so every value drew as `start`.
- A `flow` with no height limit — in a column inside a scroll view — draws.
  It was laid out by Flutter's `Flow`, which takes all the space it is given;
  given an unbounded height it failed the page (a `RangeError` in release,
  reported from Studio; present in 0.8.3). It is now laid out by `Wrap`, which
  sizes to its runs, with the same spacing, runs and alignment.
- A `list` or `grid` with no `padding` no longer takes the device's safe-area
  inset. Flutter's list and grid fill a missing padding with
  `MediaQuery.padding` along the scroll axis — inside a card or a scroll view
  too — so a phone's status bar put its height between a heading and the list
  under it (47 points on an iPhone-shaped view; reported from a served
  template). The spec gives `padding` no default and leaves system insets to
  `safeArea` (§2.4.13); a missing `padding` is now zero, and a written one is
  used as before. The inner lists of `codeEditor`, `dataTable`,
  `fileExplorer`, `combobox` and `multiSelect` take no inset either.
- A `textInput` with both `binding` and `debounce` now follows its binding
  when the bound value changes from outside — a reset, a cleared draft, a tool
  answer merged into state (§2.6.0: binding is two-way). It kept the text it
  was built with until the page was rebuilt from scratch, while the same field
  without `debounce` already followed. A change that arrives while a keystroke
  is still waiting on the debounce does not overwrite the typing: state holds
  the older value at that moment.

## [0.8.3] - 2026-10-01

### Fixed
- A `list` or `grid` with `shrinkWrap: true` inside a `scrollView` took the
  vertical drag, so the page around it could not be scrolled. With no
  `physics` given, Flutter treats a vertical list or grid without a controller
  as the primary scroll view and forces always-scrollable physics on it — a
  view already at its full height still claimed every drag. A shrink-wrapped
  view with no author `physics` is now not the primary scroll view: at full
  height it leaves the drag to the enclosing scroll view, and when a bounded
  parent caps it below its content it still scrolls itself. A view with
  `physics` set, or without `shrinkWrap`, behaves as before. §2.15 directs
  authors to `shrinkWrap` in exactly this placement.
- `list` and `grid` honour the `primary` that `scrollBar` sets on its child,
  so a scrollbar keeps painting against the view it wraps. They previously
  ignored it and attached only because Flutter's default happened to agree.
- An application's `i18n` block (§12) is loaded. No earlier release read it,
  so every `{{i18n.key}}` rendered as the bare key. Now:
  - `text`, `pluralization`, `numberFormat`, `dateFormat`, `textDirection`
    and `locales` load when the document starts. The first locale is the
    host's language when the document carries it — the same tag, else the
    same language (`ko` reads `ko-KR`) — and `defaultLocale` otherwise (§12.6).
  - A key missing from the active locale reads `defaultLocale`; missing there
    too, it shows as `!!key` and logs one warning per key per locale (§12.7).
    `I18nManager.translate` and `i18n:` strings follow the same rule; they
    used to return the bare key.
  - `{{i18n.key:xx-YY}}` reads that locale (§12.2.3);
    `{{i18n.itemCount({count: n})}}` selects a plural form by CLDR category,
    falling back to `other` (an explicit `zero` form answers for 0), and
    `{{i18n.currency(price)}}` / `{{i18n.shortDate(day)}}` format for the
    active locale (§12.2.2–§12.5). A binding containing braces is no longer
    cut at the first `}` inside a sentence.
  - `MCPUIRuntime.setLocale` / `locale` switch and read the active locale; the
    page redraws with every binding resolved again (§12.6).
  - An RTL locale lays the document out right to left, and the document's
    `textDirection` overrides the script (§12.8). A document without `i18n`
    leaves direction to its host.
  - Each runtime has its own `I18nManager` (`I18nManager.scoped()`), so two
    documents open at once keep their own text and locale.
    `RenderContext.i18nManager` carries it; `I18nManager.instance` remains for
    code that renders outside a runtime.
  - `I18nLoader.loadFromMcpFormat` reads the §12.1 shape (`text`, …). It read
    a `translations` key that no spec version defines, and it no longer acts
    on `remoteUrl`, which §12 does not define either —
    `I18nManager.loadTranslations` still loads a remote file.
- A responsive object (§14.2.2) is picked for the current form factor on every
  numeric, string, enum and token slot. Only `grid.columns`, container padding
  and a few others picked it; elsewhere it read as the default
  (`itemAspectRatio: {default: 0.95, medium: 1.25}` drew at 1.0 on a desk
  screen). A scalar read (`resolve<num>`, `resolve<String>`,
  `resolve<bool>`, and the `read*` helpers through the new `readScalar`)
  picks; a read that asks for a map or for `dynamic` does not, so a
  configuration map keyed by size names (`theme.breakpoints`) keeps every
  entry. Slots that read a dimension without their render context now read it
  through `readDimension`, which also resolves bindings they used to drop.
- The widget cache keys on the active locale and form factor. A cached widget
  built for one language or one window size answered after a switch or a
  resize.

### Removed
- The `addRandomWidget`, `deleteRandomWidget`, `shuffleWidgets`,
  `clearWidgets` and `addHeavyWidget` actions, and `TestActionExecutor`. They
  are not spec actions and answered success without doing anything; an
  undefined action type now reports `Unknown action type` (§6.13).

### Changed
- Requires `flutter_mcp_ui_core` ^0.6.8, whose schemas accept a responsive
  object wherever §14.2.2 does — a root document using one was refused at
  load.
- Adds `intl` ^0.20.2 for `numberFormat` and `dateFormat` (ECMA-402 option
  semantics per locale). Date symbols for every locale are initialised when a
  document with an `i18n` block loads.

## [0.8.2] - 2026-09-28

### Changed
- Requires `flutter_mcp_ui_core` ^0.6.7: the schemas documents are validated
  against now declare `TextStyle.lineHeight` as the canonical line height and
  `height` as its deprecated alias (spec 1.4 §5.4.2, §17.3.2). Rendering is
  unchanged — both names were already read (0.8.1).

### Note — 0.8.1
- 0.8.1 also added the public function `readLineHeight` (exported with
  `widget_factory.dart`), which its entry did not list.

## [0.8.1] - 2026-09-27

### Fixed
- Line height is read under both names the spec gives it — `lineHeight`
  (05_Theme §5.4.2: below 16 a multiplier, 16 and above px) and `height` (a
  multiplier) — in theme typography and in every widget `style` (`text`,
  `richText` spans, `textField`, `dropdown`, `animatedDefaultTextStyle`),
  through the core's `lineHeightMultiplier`. Before, the theme read only
  `lineHeight` and always as px, and widget styles read only `height`, so:
  a theme written with `height` lost its line heights; `lineHeight: 1.5`
  rendered at about 0.03; a widget `style.lineHeight` was ignored; and
  `style: "{{theme.typography.X}}"` did not render the line height
  `variant: "X"` did.
- A widget style's px `lineHeight` with no `fontSize` of its own divides by
  the size of the variant it layers on.

### Changed
- Requires `flutter_mcp_ui_core` ^0.6.6.

## [0.8.0] - 2026-09-15

### Breaking
- An `onError` hook report no longer carries `error`. It was the old name for
  `message`, announced for removal in 0.7.11; read `message`.
- `location` answers only to a person's act. Dispatched from a lifecycle hook,
  a watcher, a channel event, a `lazy` load, a widget's failure report or a
  tool call's `onTimeout` — or from anything such a dispatch awaits — it fails
  with `LOCATION_UNAVAILABLE` before the host's port is asked. A document that
  asked for a position from `onMount` now gets `onError`. It also refuses when
  the widget that dispatched it is no longer mounted.

### Added
- `DispatchOrigin` — what set a dispatch going: `act`, `lifecycle`, `timer`,
  `binding` or `runtime`. A host that dispatches on its own initiative wraps
  the call in `DispatchOrigin.run`, so an action that answers only to an act
  can tell.

### Fixed
- Replacing the permissions configuration
  (`ActionHandler.setPermissionsConfig`) reset the trust level to `basic`, so
  a level the host had lowered to `untrusted` stopped refusing client actions,
  `payment` and `location`. The level already set now carries over.

### Changed
- Log and error messages no longer cite specification sections or documents,
- The package no longer carries `var/folders/…` — temporary files a test once wrote under the package directory and that were committed with it.
  which ship with neither this package nor its hosts. The lifecycle alias and
  duplicate-hook warnings no longer promise a change in 0.6.0, and the
  deprecations that named 0.6.0 now name a future breaking release.

## [0.7.12] - 2026-09-11

### Added
- `file:` is an asset form (`AssetForm.file`). It is what a host produces when
  it resolves `bundle://` before the runtime sees the document (§6.12.7
  placement 1, "a local path"), and the runtime filed it under `unknown`, so
  every image in an installed bundle took its fallback while the sound beside
  it played — the sound player took the path, the image resolver did not.
  Builds with a filesystem declare and draw it (`FileImage`); the web build
  does not declare it and takes the declared fallback (§6.12.4). Hosts
  switching exhaustively over `AssetForm` gain a case.
- `PaymentOutcome.deliveryFailed` → `onError` with `PAYMENT_DELIVERY_FAILED`
  (§4.24.1). The payment surface completed but what it bought did not reach
  the party that has to act on it — a device that never received the
  authority (platform spec 21 §6.1 step 7). A host that reported this as
  `PAYMENT_UNKNOWN` would send the person to pay again.

### Fixed
- A widget that cannot be built is logged once, on every path, in every
  build mode — the same rule 0.7.11 applied to the `onError` hook. A debug
  build logged a throwing factory twice (once at the catch site, once while
  building the replacement), and inside an `errorRecovery` subtree the
  escaping failure reached the hook but not the log in a release build, so
  a host that installed only `MCPLogger.onRecord` did not see it. The log
  record now also carries the exception and its stack trace where there is
  one.
- `resource` actions resolve bindings in `uri`. `{{…}}` in `uri` was sent to
  the host verbatim (`state://rider/{{rider}}`), so a page could not subscribe
  to a resource named by its own identifier, while the same expression in a
  tool's `params` resolved. `subscribe`, `unsubscribe`, `read` and `list` now
  see the resolved address, and the subscription is registered under it —
  the uri a `notifications/resources/updated` will carry.

## [0.7.11] - 2026-09-11

### Changed
- The plugin `onError` hook carries one set of keys from every sender:
  `source`, `message` (the human-readable reason, always present), and
  `widgetType` from the renderer or `actionType` from the action handler —
  always present, `null` when the definition named no type. Before, the
  reason arrived as `error` from two senders and as `message` from the
  third, and `widgetType` was omitted when the type was missing, so a host
  had to know each sender to read one report.

### Deprecated
- `error` in the `onError` payload. It still carries the same value as
  `message` in this release and will be removed in a later one; read
  `message`.

### Fixed
- A widget whose factory throws is reported to `onError` once. The render
  path reported the exception and then reported it again while building the
  replacement, so every such failure reached the hook twice. Inside an
  `errorRecovery` subtree, where the exception escapes to the recovering
  widget, it is still reported once.

## [0.7.10] - 2026-09-05

### Added
- `kanban.height` — the board's height, said in place. The board cannot
  size to its content (each column scrolls), so it fills its parent and the
  parent has to be bounded (§2.15); until now the only way to bound it was
  to wrap the board, while `tree` and `dataTable` took a `height` of their
  own. No default is invented when neither is given: a made-up height
  would be a layout that looks deliberate and is not. Measured by sbuilder
  in the App Builder preview.

## [0.7.9] - 2026-09-05

### Added
- `buildUI` and `buildDashboard` take an `onResourceRead` handler, and the
  shell widgets carry it to the engine beside subscribe and unsubscribe.
  The engine had the slot; nothing reached it — the widget layer re-set
  every handler from its own fields on build, so a read handler set on the
  engine directly was wiped to null, and every host's `resource read` fell
  to the legacy fallback that borrows the subscribe handler. The fallback
  stays for hosts that register no read handler.

## [0.7.8] - 2026-09-04

### Changed
- Floors `mcp_bundle` at `^0.4.10`.

### Fixed
- `dataTable`: `editable: true` renders editable cells on the default render
  path. Only `virtualScroll` and `resizableColumns` selected the grid whose
  cells are fields, so a table marked editable on its own drew a Material
  `DataTable` of plain text and `onCellEdit` never fired. The grid now also
  carries what the Material path had: a sortable column's header tap
  dispatches `onSort` (toggling direction on the current sort column, as
  `DataTable` does) and `columns[].align` is honoured. An editable or
  resizable table that is not `virtualScroll` lays out every row instead of
  clipping to a fixed viewport with its own scroll.
- `dataTable`: an editable cell is keyed by its row's identity, not its
  position, and follows its value when the row under it changes. Cells were
  keyed by index with `initialValue`, which is read once — so after a
  header tap re-sorted the data, the fields kept the text they were built
  with while `onCellEdit` named the row now at that position: the number
  typed sat visually in one line and was reported for another. Measured
  on the unpublished 0.7.8, before it went out.
- `dataTable`: a sort compares two numbers as numbers whatever their
  subtype. The comparator took the numeric path only when both values had
  the same runtime type, so an `int` and a `double` in one column fell to
  string comparison and `617.5` sorted after `2160`. Measured on the
  unpublished 0.7.8.
- `gantt`: the time header places a label where the thing it names is. A
  unit of a day or longer names a span, so its label is centred in the
  cell between two ticks — over the bar it dates; a shorter unit names a
  point, so its label sits beside the tick and reads the hour (with the
  date where the day turns). Every label sat beside its tick and read
  `m/d`, so a day view made the reader map a label to the cell after it
  and an hour view printed the same date at every tick. A label that
  would overlap the previous one is dropped rather than drawn over it, and
  the last cell boundary gets its tick.
- `kanban`: an optimistic move stays on screen while the bound `columns`
  data is unchanged, and is replaced only when the data changes. The board
  compared incoming data by identity, and the factory parses `columns`
  into a fresh list on every build — so the state write `onCardMove` makes
  was itself the rebuild that put the card back. Compared by content now.
- `kanban`: a drop is accepted anywhere in a column — on a card (its upper
  half inserts before it, its lower half after) and in the space below the
  last card (appends), not only in the gaps between cards, which left a
  column with cards in it mostly not a drop target.
- `gantt`: `showDependencies` draws dependency arrows — from the end of each
  task a row depends on to the start of the row's task, with a bar's drag
  preview moving its arrows. `dependsOn` was parsed and the flag passed down,
  and the only painter was the axis. The arrow layer ignores pointers so a
  bar under an arrow still drags.
- `gantt`: the progress fill is the bar's colour over the completed fraction
  and the remainder is its lighter tint. It was inverted — the done part was
  the light one — so a 30 % task read as 70 % complete.
- `tree`: an expandable node is a drag source and a drop target. Only leaves
  were wrapped, so with `draggable: true` a group could not be dragged and
  nothing could be dropped *into* one — `event.position: "inside"` on a
  group, the reparenting §10.11 names, was unreachable. The drop edge is now
  measured against the target row rather than the whole tree, the feedback
  rides on the pointer so the reported offset is the pointer, and a node is
  refused as a drop target for itself or anything in its own subtree.
- `calendar`: `onChange` `event.value` is an ISO date (`2026-09-18`), as the
  spec says and as `events[].date` is written, not a timestamp with a
  midnight tail. `event.date` is unchanged.

## [0.7.7] - 2026-08-27

### Fixed
- `PluginHookType`, `PluginHookCallback`, `PluginHookContext` and
  `PluginHookManager` are exported. The barrel exported `plugin_system.dart`,
  which only *imports* the hook library, and an import is not a re-export — so
  a host could not name the type it was being asked to handle. Since 0.7.6 the
  `onError` hook is the only signal a release build gives for a widget that
  could not be built, which made this the absence of that contract rather than
  a smaller version of it.

### Added
- `MCPPlugin.hooks` — a plugin declares the hooks it listens on the way it
  declares `widgets` and `actions`. Registration happens when the plugin loads
  and is undone when it unloads, so nothing has to touch the manager singleton
  to keep the lifetimes right. A host with no plugin of its own can still
  register on `PluginHookManager` directly.

### Added — `location` (UI DSL §4.25, Location Profile)

- `LocationPort`, `LocationPrecision`, `LocationFix`, `LocationFailure`, and
  `RuntimeCapabilities.location`. Single-shot only: §4.25 defines one question
  and one answer, and a document that could follow someone is a different power
  from one that can ask where they are.
- `LocationActionExecutor` enforces the ceiling on the way back as well as on
  the way out — a port that answered finer than it was asked does not reach the
  document. The runtime is the last place that can tell.
- A refusal is routed to `onError` as `LOCATION_DENIED` and never re-asked; an
  absent port, a port that threw, and no fix answer `LOCATION_UNAVAILABLE`. A
  silent no-op is non-conformant (§18.12.3).
- Refused at trust level `untrusted` before the port is reached (§7.3.6).


### `payment` — asking the host to take money (DSL §4.24, §7.3.5, §18.11)

`{"type": "payment", "itemId": …}` dispatches through `PaymentPort`, wired on
`RuntimeCapabilities` beside sound and media — per runtime, because which
origin served the document is what decides who gets paid. The runtime hands
over what the document declared and nothing else: resolving the receiving
party, assembling the payment address, choosing the surface, rendering a
provider choice, minting the return address with its per-request token and
matching what comes back are the host's, because a runtime that assembled the
address would let a rendered document choose where money goes.

`seller` is **optional**. A document served by a device does not name who is
paid — that follows from which device it is, and the host establishes it by
verifying the device's identity. `PaymentRequest.seller` is null there, and a
host that cannot resolve the party answers `unavailable`; falling back to a
default party is a payment to the wrong person.

`amount` is carried only for items the payment surface prices as
customer-entered — a tip, a donation, a counter total. The runtime checks that
it is a positive number and passes it on; whether this item takes one is the
surface's answer. Out-of-range values are refused there rather than clamped.

Outcomes map onto the §4.17 envelope: `success` carries `{status: "success"}`
to `onSuccess`; cancel, an unrecognised outcome and a port that throws reach
`onError` as `PAYMENT_CANCELLED` / `PAYMENT_UNKNOWN`; a host that cannot open
the surface, and a runtime with no port at all, answer `PAYMENT_UNAVAILABLE`.
Nothing but `success` reaches `onSuccess`, and a port that throws is reported
as unknown rather than failed — a host that broke *after* opening cannot say
the payment did not happen.

**Coming back is not paying.** `success` means the person returned from the
payment surface. Anything of value released on `onSuccess` has to be confirmed
server-side by whoever releases it (§4.24.2).

Refused before the port is reached at trust level `untrusted` (§7.3.5) — the
document names the seller. A document with no permissions block is not treated
as untrusted; unknown trust would otherwise refuse every ordinary document.

`RuntimeCapability.payment` joins the declared set, so a host can be asked what
it supports rather than discovering it from a failed payment.

### The failure hook has a public door

`PluginHookType`, `PluginHookCallback` and `PluginHookManager` are exported
from the library. `plugin_system.dart` imported the hook types without
re-exporting them, so the type a host had to name to subscribe was not
reachable from the public entry point — and 0.7.6 made that hook the only
signal a release build gives for a widget it could not build.

`MCPPlugin.hooks` declares them the way `widgets` and `actions` are declared:
registered when the plugin loads, undone when it unloads, and registered
before the widget and action registrations so a plugin hears the events those
themselves fire. A host with no plugin can still register on
`PluginHookManager` directly.

## [0.7.6] - 2026-08-12

### Fixed
- `onSuccess` / `onError` take one action or a list of them, as every other
  action slot does; a list runs in order (`sequence`, §4.6). A list used to be
  dropped without running and without an error, so the tool succeeded and the
  state it was meant to write stayed at its initial value.
- An embedded `application` renders `dashboard.content` (§11.9) before falling
  back to its initial route. Only `routes` was read, so an application that
  presented itself the way §2.13.1 embeds it showed "Unavailable".

### Changed
- A widget that cannot be built is reported (log + plugin `onError` hook, with
  the widget type) and drawn only in a debug build. Release builds collapse the
  slot instead of painting the message. Spec §18.2.1.
- `sliverList` / `sliverGrid` / `sliverFixedExtentList`: `items` holding widget
  nodes renders them, as `children` does. Items that are not widget nodes and
  have no `itemTemplate` render nothing and log why.

## [0.7.5] - 2026-08-11

### Every accepted spelling is now drawn, not just every canonical one

The conformance matrix walked canonical widget names only. Four layers each
held an opinion of which spellings a document may carry — the registry's
`aliases:`, `17_Naming.md` §17.3.1, the generated JSON Schema (which
`initialize` runs as a **load gate**), and this package's factory
registrations — and nothing compared them. They had drifted in both
directions, and line coverage could not see it: `registry.register('decoratedBox', …)`
runs at boot whether or not any document with that spelling was ever opened.

- `decoratedBox` — registered here, registered as an alias of `box` by the
  spec, and **rejected by the schema**, so a document using the spelling the
  spec promises did not open at all. §18.2.10 says a runtime MUST accept every
  registered alias.
- `circularProgressIndicator` — added in 0.7.4 and named by §2.5.14, but the
  registry never learned it, so the same load gate refused it. The 2026-08-10
  `progressBar` change had landed in the runtime and the prose and nowhere
  else; its other half, `indicatorType` defaulting to `circular`, is now
  declared too.
- `constrainedBox` — registered here and named by nothing. Declared as a `box`
  alias rather than dropped: widening costs nothing and the registration was
  already shipping.
- `text-form-field` — declared by the registry and accepted by the schema, and
  **not registered here**, so the document loaded and the field drew an
  unknown-type box. Registered.

The matrix gained the axis that finds these: every spelling any layer calls
legal is rendered as its canonical's own document, with the canonical render
as the control. Two harness defects surfaced while building it — a constant
frame key was letting pixels leak between renders in one test (an unknown
widget type produced no error box at all), and the paint assertion was being
demanded of synthesized documents that have nothing to draw.

### `scrollView.slivers` draws as slivers

**Acceptance was never the problem.** The schema has carried `scrollView.slivers`
and the five `Sliver` shapes since 1.4, and a sliver document loads on 0.7.4 as
well as on this release — measured on both. What it did not do was *lay out* as
slivers: this package had no sliver support, so the entries were placed as
ordinary children and `sliverAppBar` reached the widget registry, found no
factory, and drew an unknown-type box in the middle of the page.

(Worth stating plainly because the other changes here are load-gate changes.
Reading this one as "documents that were rejected now load" sends a consumer
looking for a validation failure that never happened.)

Sliver mode now builds a `CustomScrollView` — `sliverAppBar` (collapsing,
pinned/floating/snap/stretch, `flexibleSpace` or a `background` wrapped for
it), `sliverPersistentHeader` (held between its declared extents),
`sliverList`, `sliverGrid`, `sliverFixedExtentList`, the latter three taking
the same `children` / `items` + `itemTemplate` pair the list widgets take. A
shape the spec does not define is reported in place rather than skipped.

### `sliverAppBar` can name the surface the reader is left with

A collapsing bar shows two surfaces in turn: the hero (`background` /
`flexibleSpace`) while expanded, and the bar itself once the hero has faded
out. A `title` colour chosen to read against the hero stops reading at exactly
the moment the bar collapses — and the document had no way to say otherwise.
Measured on a real screen: white on navy while open, the same white on the
theme surface once collapsed.

`backgroundColor` and `foregroundColor` are declared on `sliverAppBar` and read
by the factory. Declaring `backgroundColor` before this did nothing and said
nothing — the registry did not accept the key on the route that reaches the
screen, and the factory never read it.

### Sliver mode stopped differing from linear mode in silence

Reported from a real screen, all three found by measuring rather than reading:

- **A `scrollView` with `slivers` drew nothing in an unbounded parent** — the
  same widget with `children`, in the same slot, drew. No error, no log. Linear
  mode had carried an unbounded-parent fallback all along; sliver mode did not,
  and the difference reached the author as a blank area. Sliver mode now takes
  the same fallback.
- **`items` accepted only a binding string** on `sliverList` / `sliverGrid` /
  `sliverFixedExtentList`, while `list` and `grid` take an array or a binding.
  The ordinary inline form was refused **at load** in slivers and nowhere else.
  Widened to the same contract the list widgets use; the factory already read
  both.
- **`TableRow.cells` carried a `minItems: 1`** — left behind when the narrowing
  that file describes was reverted — so `rows: [{"cells": []}]` was refused at
  load while `rows: [{}]` opened. The description one line below said the
  refusal must not happen. Removed.

### Shapes that cannot be drawn still open

Three documents passed the load gate and were then refused on screen: a
`conditional` with neither `condition` nor `switch`, a `tabBar` whose tab named
no label and no icon, a `table` whose row carried no cells. Declaring the
missing key required in the schema is the obvious repair and the wrong one —
validation runs when a document loads, so a narrowed schema does not deprecate
a field, it stops the whole document opening and takes a page of good widgets
with it (spec §1.7.5).

So the runtime absorbs them instead:

- a conditional with nothing to test is not true — it shows its `else` /
  `default` branch, or nothing, and never `then`;
- a tab naming neither label nor icon draws as an empty tab instead of tripping
  Flutter's assertion;
- a table drops the rows it cannot lay out and draws the rest.

### Also

- `HostPlatform` and the `client.platform` family, `signature`'s `data:` URI
  contract and the `progressBar` shape rules are now what the spec says they
  are — the three prose sections were written on 2026-08-10 against this
  behaviour and are part of this cut.
- Coverage 99.35% (8,750 → 8,816 tests). The tail of that push is in the
  entries above: most of these defects were found by rewriting a test that
  asserted nothing into one that reads the result.

### Silences, every one of them measured by someone else

### A list slot reads empty rather than painting a stack trace

Measured on the published 0.7.4, in the shape that happens during
ordinary editing: a list property bound to a path whose state holds a scalar —
a response still loading, a value half-typed. `resolve<List<dynamic>?>` threw,
and the renderer answers a throw by painting a red
`Error rendering …: 'String' is not a subtype of 'List<dynamic>?'` box over the
widget's own area.

Four widgets did that (`tabBar`, `dataTable`, `bottomNavigation`,
`resizable.handles`); two others (`kenBurnsImage`, `visibility`) already
degraded quietly, which is the behaviour the other four now share. The scalar
slots were fixed in 0.7.3 — the list slots were the same defect one type over,
and they were found because a consumer kept measuring after the first report
was closed.

- `readList` / `listOf` joins the tolerant readers (`readBool`, `readNumber`,
  `readDimension`, `readActions`), and the 25 factories that read a list slot
  now go through it. A wrong-shaped value reads as EMPTY — what the widget
  draws for no data anyway — so the mistake stays visible as an empty widget
  rather than as an exception on screen.
- `bottomNavigation` draws nothing at all below two items: Flutter asserts on a
  shorter list, so tolerating the shape without that would have traded a cast
  error for an assertion.

### Collection properties on a state path

`rows.isEmpty` / `.isNotEmpty` / `.first` / `.last`.
`rows.length` answered from the start and the others answered null, so a
document that hid an empty section with `{{rows.isEmpty}}` never hid it, with
nothing said. (The parenthesised method spellings always worked, which is what
made the property spellings look supported.)


Every item here rendered as *nothing* — or as a stack trace where a widget
belonged — rather than as an error a document could act on. That is the shape
that costs a day: the screen looks finished, or broken in a way that reads like
the runtime is broken, and no channel says which.

One more, found while covering `client.*` with tests: `client.theme` reported
the OS preference while every other `client.theme.*` path read the host theme,
so an app running dark on a light OS answered `mode: light` beside dark colours
and a document choosing an asset by mode chose the wrong one.

### A predicate written the ordinary way

`filter(rows, (r) => r.ok)` answered with an empty list. Only the bare
`r => …` spelling parsed as a lambda; the parenthesised one fell through to the
operator branch, came back as a value, and `filter` read that value as a
property NAME — so the shorthand added in 0.7.3 turned a null into an empty
list. Both were wrong. `(r) => …` now parses, the way `(acc, i) => …` already
did.

### A chain of more than one call resolved to nothing

`filter(rows, 'done').map('name')` read correctly; adding one more link —
`.join(', ')`, or `.length` — did not. The receiver test insisted the whole
receiver be a *single* balanced call, so a receiver that was itself a chain was
rejected, the expression fell through to a path lookup, and the whole thing
resolved to null: a blank where a joined list or a count belonged.

The test now accepts a close-paren followed by `.` as the chain continuing,
which is the only thing it can be. Anything else after the close is still two
terms with an operator between them, and is still refused.

### A call's result can be read like a path

`rows.length` answered 3 and `filter(rows, 'ok').length` answered nothing —
the same reading of the same list, one through a path and one through a call.
§3.6.4 makes the method form equivalent to the function form, so the receiver
is now an expression rather than only a path. Two consumers wrote the "N of M"
form and both read a blank; the first attributed it to their own chain, which
is what a silent answer earns.

### A child in a slot its parent never reads

`{"type": "box", "content": {...}}` — `box` reads `child`, so the node was
never mounted: no widget, no error, no pixels. Every downstream reading was
consistent with it ("the surface is never called" → "the capability must be
absent" → "the shared byte path is broken"), and a colleague walked that whole
chain before finding the slot name. The runtime cannot render what it does not
know about, but it can say that something was declared and dropped — §6.13's
rule applied to a slot rather than to a capability.

Reported through the log, never drawn: an error box here would change screens
that carry harmless extra keys. Once per (widget, key) per renderer — a host
that opens a second document still hears about that document's own.

### The error boundary could not recover, and six more

None of these came from a consumer — they came from replacing tests that
asserted nothing with tests that read the result. Each one is the same shape as
the rest of this release: the runtime returned success for something it had not
done.

`ErrorBoundary` / `ErrorRecovery` were the worst of it. They were 49% covered
and the uncovered half was every path that runs when a document actually
fails, so six defects sat in the widget whose entire job is to be correct on
the worst day:

- **The retry strategy could never retry.** `ErrorRecovery` wraps an
  `ErrorBoundary`, and the boundary holds the error it caught. Clearing the
  recovery's own error rebuilt the same boundary element, which went straight
  back to its error surface — so retry, reset, ignore and the dialog's OK were
  all no-ops on screen. The boundary is now keyed per recovery attempt, so the
  child is genuinely built again.
- **One failure was handled twice.** A failed build arrives through
  `ErrorWidget.builder` AND through `FlutterError.onError`. The host's
  `onError` fired twice per failure, two dialogs stacked, and the error route
  was pushed twice.
- **`setState` was called during build.** That is where a build failure
  arrives; marking the element dirty mid-build trips an assertion in debug and,
  in release, lands on a frame the framework has already walked past — so a
  failed build could leave the old content on screen with no error shown at
  all. The state is recorded synchronously and repainted after the frame.
- **`dialog` and `navigate` never ran.** `showDialog` / `Navigator.push` from
  inside build is illegal, so both strategies asserted instead of acting. They
  now run after the frame that raised the error.
- **The boundary took the host's error channel and did not give it back.** It
  replaced `FlutterError.onError` and then called `FlutterError.presentError`
  rather than the handler it displaced — so a host's crash reporter received
  nothing while any boundary was mounted. `ErrorWidget.builder` had the same
  shape of bug across a rekey: the replacement saved the outgoing boundary's
  override as "the original", leaving the global pointing at a defunct State.
  Both are now restored properly, the builder through a stack that survives
  nesting and out-of-order disposal.

### The app cache was write-only, and what it did load was thrown away

Two faults, one behind the other.

- The cache LOOKUP reads `domain`/`id`/`version` from the top level of an
  application — the v1.0 shape every bundle uses. The cache WRITE read them
  only from an `mcpRuntime` block, and filed everything else under
  `unknown:unknown`. The reader never looked there, so nothing written was
  ever found.
- Behind that, the cached *state* was applied before the definition was
  initialised, and initialising a definition replaces the whole state map. So
  every cached value was discarded a moment after being loaded, with a debug
  line saying it had been loaded.

A host priming the cache to resume where the user left off got a fresh start
and no way to tell. The write now files an application under the identity it
declares, and the cached state is applied *after* initialisation: the
definition's `initialState` is where a first run begins, the cache is where
this user actually was.

### A cached widget belonged to whoever built it first

Found by writing the input-widget tests: the widget cache was one process-wide
map, and a cached widget is **not** a pure function of its definition — the
closures inside it hold the `RenderContext` that built it, its state manager
and its action handler. Two documents that render the same widget definition
therefore shared one widget, and the second document's `binding` writes landed
in the FIRST document's state. Nothing on screen said so: the field accepted
the text and the second document simply never saw it.

`MCPUIRuntime.destroy` already cleared the singleton to stop closures leaking
into the *next* session — the comment there names the hazard. Two runtimes
alive at once, which is a dashboard tile beside an open app, had no such
protection.

Each renderer now owns its cache (`WidgetCache.isolated`); the enable/disable
switch stays global, because that is a host policy rather than a property of a
document. `WidgetCache.instance` is unchanged for hosts reading statistics.

### `{{sync.*}}` never resolved

§3 lists `sync.` as a read-only namespace for offline sync status, and the
runtime carries a `SyncBindingResolver` that answers every path in it. Nothing
ever handed that resolver a `SyncManager` — `setSyncManager` is called nowhere
in the package — so it took the "not configured" branch every time and answered
null. Because the resolver intercepts `{{sync.…}}` *before* the binding
engine's own path handling, the engine-backed fallback further down was
unreachable dead code.

A badge bound to `{{sync.pendingCount}}` therefore rendered empty, which reads
as "nothing pending" — the opposite of what it is there to say. The engine now
wires the resolver when it builds the sync manager.

### `{{sync.status}}` in a sentence still said nothing

The same binding takes two different paths depending on whether text sits
beside it: alone it goes through `SyncBindingResolver`, interpolated it goes
through the binding engine's own `sync.` handling. The second one read the
status as `syncManager.status.name` — and `.name` is an *extension* getter on
`Enum`, which does not resolve on a dynamic receiver. The engine is held as
`dynamic` there to break an import cycle, so that call threw
`NoSuchMethodError` on every read, the surrounding catch swallowed it, and
`'Sync: {{sync.status}}'` rendered as `Sync: ` while the badge beside it read
`idle`.

`lastSyncTime` had the mirror-image gap: the interpolated path answered it, the
resolver knew only `lastSyncAt`. Both spellings now answer from both paths, and
the status name is read without depending on static extension resolution.

### Every state read built the whole state into a string, and threw it away

`debug` takes a `String`, so its argument is built at the call site whether or
not logging is on. Three of those arguments interpolated the ENTIRE state map —
one on every `get`, one on every `set`, one on every simple binding — and a
fourth called `toString()` on every value written, to fill a map whose values
are never read.

Reads are the hottest path there is: every binding, every frame. So the size of
a document's data became the speed of its screens, and quadratically: a list in
state was re-serialised once per binding that touched anything. Measured on an
accumulator `reduce`, which reads once per row — 5,000 rows did not finish
inside a **ten-second** budget before; the same 5,000 rows take about **30ms**
now, and the cost is linear in the list again.

Two smaller things fell out with it: a host object whose `toString` throws no
longer takes a state write down with it (`set` is not in the business of
printing what it stores), and a document with no computed properties does no
invalidation work at all.

Found by asking whether an unreachable `catch` could be driven from a test.

### A trust level granted after startup was kept where nobody reads it

`setTrustLevel` applies the level to the permission manager, and when there is
none — a host that supplied its own implementations for every client action,
which `registerExecutor` is public in order to allow — it stored the level in
the field that `initialize` consumes. `initialize` has already run by then, so
the field is never read again: the host believed it had granted `full`, and the
runtime went on refusing at whatever level it had. It now says the grant was
not applied instead of filing it somewhere nothing looks.

### A pinned view mode changed the layout but not the numbers

The widgets read their form factor through `FormFactor.of(context)`, which
honours a `FormFactorScope` — that scope is how a host pins a view mode, and
how a derivative player flags `embedded`. The picker for responsive VALUES
(`{compact: 8, expanded: 24}`) read `MediaQuery` width directly instead, so
the two disagreed: a window pinned to `expanded` laid out wide and took its
spacing, columns and sizes from `compact`. And `embedded` could not be picked
at all — width alone never says it — so every `embedded:` variant in every
document was dead text.

Both now come from the same answer.

### A live region bound to a changing id kept announcing the old one

`LiveRegion` subscribed in `initState` and never again, so a `regionId` that
changes — one status line serving several forms, the ordinary way to write it —
left the widget listening to the region it was created with: the new id was
never registered, `announce` on it warned "live region not found", and the
screen reader kept being handed the previous region's last announcement. The
old region also stayed registered for the life of the process, because only
`dispose` removes one.

The third widget in this release with the same shape, and the second found by
writing a test rather than by a report.

### A terminal went quiet the moment it mattered

`terminal` copied its `lines` once in `initState` and never read them again, so
a console bound to state — a build log, a device session, anything filled by a
tool response or a channel, which is to say filled AFTER the widget is on
screen — showed whatever happened to be there at mount and nothing after it.
The same shape as `networkGraph`'s late nodes in 0.7.4, and the third time this
class of defect has been found: state that arrives after the first frame.

Bound lines are now read on every change, trimmed to `maxLines` as before. A
rebuild carrying the same lines is left alone, so a command the user just typed
keeps its echo until the document's own state catches up.

Found while asking whether an unreachable `addLine` was dead code. It was not
dead — it was the imperative half of an output path that had no working half.

### `MCPUIRuntimeHelper.render` built a new runtime on every rebuild

The future was created inside `build`, so a theme change, a rotation or a
parent's `setState` constructed and initialised a whole new `MCPUIRuntime`
while the previous one was dropped without ever being destroyed — each keeping
its channels, its state and its subscriptions for the life of the process. And
a dropped future that then fails has nobody listening: the refusal arrived as
an uncaught zone error rather than as the error screen the builder beside it is
written to draw, so a document the runtime could not parse took the app down
instead of showing what was wrong with it.

The runtime is now created once per document and destroyed when its host goes
away, including when the host is torn down while `initialize` is still in
flight. A different document gets a fresh host — a teardown followed by a
setup, in that order — because `destroy` resets process-wide state (the theme
manager, the navigation service, the binding caches) that an overlapping
successor has just set up.

### And elsewhere

- **`numberField`'s stepper could not read its own field.** It parsed the
  displayed text with `num.tryParse`, which answers null for anything carrying
  a thousand separator or a `format` wrapper — so stepping a formatted `1,000`
  landed on `1`. The value is now recovered from the text before stepping.
- **`numberField`'s `onChange` could not see `{{event.value}}`.** The
  substitution was hand-rolled and only reached keys inside `params`, so the
  ordinary spelling — a `state` action whose `value` is `{{event.value}}` —
  received the literal string. It now publishes the event through a child
  context like every other input widget, and the `params` substitution is kept
  for documents already written against it.
- **`combobox`: arrow-up from a fresh field skipped the last option.** The
  modular wrap ran from "nothing highlighted" (`-1`) to the second-to-last
  match instead of the last.
- **`inkWell` built only the first of its `children`.** The slot is declared
  in the schema and every entry after the first was accepted and dropped —
  no error, nothing on screen. They are now stacked, the way `renderPage`
  stacks a list of children.
- **`simpleDialog.onSelect` could not see what was picked.** The chosen value
  was written into the action map as `selectedValue` and never published as
  `event`, so the ordinary spelling — `value: "{{event.value}}"` — resolved to
  nothing: the document learned that a choice had been made but not which one.
  (`selectedValue` still arrives, for documents written against it.)
- **A one-item bottom bar took the whole application down.** Material's
  `BottomNavigationBar` asserts on fewer than two destinations, and the
  application shell handed it whatever the document declared — so an
  `application` with a single navigation item rendered a red screen instead of
  its page. That is a legal document, and it is the shape a bundle has while
  it is still being written. A single destination needs no switcher, so the bar
  is now omitted and the page opens. (The `bottomNavigation` WIDGET was
  hardened for this earlier in this release; the shell was not.)
- **`textInput`'s reveal toggle and phone prefix reached almost nobody.**
  There are two field builders in the factory — one for a debounced field, one
  for every other field — and `showToggle` (§2.6.5) plus `defaultCountry`
  (1.4) were implemented only in the first. A password field asking for a
  reveal control got none, and a phone field naming a country got no dialling
  prefix, on the path almost every document takes.
- **Two notifications raised in the same millisecond collapsed into one.**
  `showInfo` / `showSuccess` / `showError` / `showWarning` derive their id from
  `DateTime.now().millisecondsSinceEpoch`, so an error and the warning
  explaining it — or a batch reporting each item — shared an id and the manager
  kept only the last. A sequence number now distinguishes them.
- **A one-off background service could never retry.** It cleared its own
  running flag before the tool returned, and every retry checks that flag — so
  `retryOnError` on a one-off was accepted and silently dropped.
- **`AccessibleFormField` never announced that an error was fixed.** The clear
  branch tested the error state *after* `setState` had already replaced it, so
  it was null exactly when the branch needed it not to be. A screen-reader
  user heard about every mistake and never about the correction.
- **One plugin failing to unload stranded the rest.** `unloadAllPlugins` let
  a `PluginException` out of its loop, so a plugin whose `dispose()` threw
  stopped the shutdown where it stood and every plugin below it in the load
  order stayed loaded — widgets, actions, services and timers still attached.
  On a host tearing documents down that is a leak per document. Each failure
  is now logged and the loop continues.
- **`client.exec` could answer with empty output.** `stdout` and `stderr` were
  collected on stream subscriptions that were never awaited, and `exitCode`
  resolves while the last chunk is still in the pipe. A command whose whole
  output is one short line hit this routinely, and the document was handed
  `stdout: ""` for a command that printed. Both streams are now drained before
  the result is built.
- **A second dialog reported success without opening.** `DialogService.show`
  declines while another dialog is up and answers `null`; the `alert` and
  `simple` branches set their result to `true` regardless. Two taps in quick
  succession, or a batch declaring two dialogs, told the document the user had
  been asked. The executor now checks first and reports (§6.13).
- **`cacheFirst` served an expired entry forever.** The strategy tested
  `isUsable`, which is true for `stale` as well as `ready`, so a resource past
  its `ttlSeconds` was returned from cache on every subsequent read and the
  fetcher was never asked again. A document declaring a 60-second ttl could
  show an hour-old value for the life of the process. Only a fresh entry
  short-circuits now; a stale one goes back to the source, and
  `fallback.useLastKnown` still hands the old value back if that fails.
  (Serving stale data on purpose remains `staleWhileRevalidate`.)
- **"Remember this decision" did nothing for `client.exec`.** The shell prompt
  raised its dialog with no scope, so the decision was stored under a null
  scope while `PermissionManager` looks one up by the executable name. The
  stored grant was never found and the user was asked again on every run — the
  checkbox they had ticked did nothing. The prompt now carries the executable
  as its scope, matching the lookup. (`file.*` and `http` already passed their
  path and host.)
- **`channel` backpressure `latest` kept everything.** The collapse was
  scheduled on a microtask, which always runs between two stream events, so
  the strategy behaved exactly like `buffer` — a document asking for "only the
  current reading" got every reading. It now defers to the next event-loop
  turn, which is where a burst actually collapses.

### `errorRecovery` could not recover

The widget exists to catch a child that will not build and put something
usable in its place — a `fallback`, a type-specific `handler`, an `onError`
report to the document's own server. None of it could ever run. The renderer
answers a failed build by returning its inline error card, so by the time
control came back to `errorRecovery` there was no exception left to catch: the
child had already been replaced, and every branch below the `try` was
unreachable. A document could declare all three and get the runtime's red box.

- The renderer gained a rethrowing entry point, and `errorRecovery` uses it —
  a depth counter rather than a parameter, because the failure is usually not
  in the immediate child but somewhere below it, and the nested render calls
  run on the same renderer.
- `onError` is now deferred to after the frame. It runs inside `build()`, and
  almost every useful `onError` writes state — which marks a listening
  ancestor dirty mid-build and throws. Reporting the failure must not itself
  be a second failure.

### A tab whose route failed reported it at the top of the app, not on the tab

The shell called the page loader from inside `build`, which runs again on
every state change — so a route that fails produced a fresh rejected future on
every frame, and `TabBarView` mounts only the tabs near the current index, so
most of those futures had nobody listening. The failure surfaced as an
unhandled async error (a red frame in a test run, a `FlutterError` in the
field) instead of as the error page the `FutureBuilder` draws when that tab is
actually opened.

Each route now has ONE future for the life of the shell, marked handled so an
unopened tab's failure waits for the tab rather than escaping. As a
side-effect the loader is no longer re-entered on every frame for a page it
has already loaded.

### A route with a parameter could not be opened

`/users/:id` is declared as a pattern and pushed with the parameter filled in.
Flutter's `routes:` table is keyed by exact string, so `/users/42` matched
nothing: the substitution in `_buildRouteWithParams` and the extraction in
`parseRoute` both existed with no path between them, and every parameterised
page in a document was unreachable. `RouteManager.onGenerateRoute` resolves a
pushed name against the declared patterns, and the four shells that build a
`MaterialApp` now wire it beside `routes`.

### A page heard `onPause` twice, or never

`onPause` / `onResume` were fired from two places: the page widget, which
subscribes to the navigator through `RouteAware`, and `RouteManager`, from its
own page stack. The launch route is never pushed, so it was never on that
stack — the first page's hooks came only from the widget. Every page after it
got both. A hook that runs twice runs its teardown twice, which is how a
subscription is released out from under its second subscriber. `RouteManager`
now only moves the Navigator; the widget that can see the route change owns
the report. (The same double-fire was already recorded, and fixed, for the
replace branch.)

### And elsewhere, in the same pass

- **A `list` bound to a value that is not a list painted a stack trace.** The
  same defect as the list slots at the top of this release, one layer down:
  `items` was cast rather than read, so a binding that had not resolved yet —
  or an object where the document expected a collection — replaced the list
  with a red box. It now reads as empty, which is what the `emptyMessage`
  branch is for.
- **…and that `emptyMessage` could not draw either.** It coloured itself from
  `Theme.of(context.buildContext!)`, asserting a field that is nullable, so
  the empty-list branch threw wherever the render context had no build
  context. The theme is now read through a `Builder`, at the list's own place
  in the tree.
- **A `tooltip` with a `richMessage` did not build at all.** `Tooltip` asserts
  that at most one of `message` / `richMessage` is given, and the factory
  passed an empty string for the first — which is still given. Declaring the
  rich form replaced the whole tooltip, and its child, with an error box.
- **A `chip`'s avatar icon was always a ✕.** The factory resolved it through a
  local switch that knew three names and answered `Icons.close` for everything
  else, while the delete icon in the same file already went through the shared
  resolver. `avatar: {"icon": "home"}` drew a close glyph.
- **A `simpleDialog` option's icon was dropped unless it was one of 25.** Same
  shape, other direction: the local switch answered null for any other name,
  so a declared icon rendered nothing and said nothing. Both now use the
  shared resolver, which draws the missing-icon cue for a name it does not
  know.
- **`dateRangePicker` opened its dialog from a context it should not have
  asserted.** `context.buildContext!` is nullable and belongs to the render
  context, not to the widget — where it was set at all, it could point at a
  different subtree than the one the user tapped, which is the Navigator the
  dialog would have been pushed onto. The picker now opens from its own build
  context.

### `reduce`'s accumulator form never accumulated

`items.reduce((acc, item) => acc + item.price, 0)` — the spelling §3.6.3 and
the spec's own example use — answered its seed, unchanged, for every list. The
loop passed each ITEM as the lambda's first parameter, so `acc` inside the body
resolved to the item, `acc + item.price` was not a number, and nothing was
added. `_evaluateLambdaBody` could already bind both parameter names; nothing
ever called it that way. A total that silently equals its seed reads as "no
data", which is the one interpretation that stops an author looking at the
expression.

The single-parameter form (`(item) => item.price`, mapped then summed) is
unchanged, and a non-numeric seed — a string, a list — now survives the
accumulator form.

### A property on an object answered null; the same property on a list answered

`{{rows.isEmpty}}` on a list reads a boolean. `{{form.isEmpty}}` on an object
read NOTHING — and so did `.length` and `.isNotEmpty`. The Map cases were
written, but they sat below a branch that matches any Map and indexes it by
key, so they could never run: an object has no key called `isEmpty`, the index
answered null, and a section hidden on "no data" stayed visible with nothing
said. This is the collection-property defect fixed at the top of this release,
one type over. A real key still wins over the property.

### And elsewhere, again

- **`mode: "horizontal"` on `menu` took the page down.** The entries are
  `ListTile`s and a Row gives its children unbounded width, which is the one
  thing a `ListTile` asserts on. A declared, spec'd mode (§2.8.9) was a layout
  assertion, not a menu. Each entry is now sized to its own content.
- **A literal `selectedKey` could never match.** §2.8.9 declares
  `string | binding`, and a bare string is indistinguishable from a state
  path — so the path was read, found nothing, and the branch written for the
  literal was unreachable. The path is still read first; the literal is what is
  left.
- **`format.number(v, "decimal")` printed 1,234.50 for 1,234.5.** `0` after
  the decimal point is a required digit and `#` an optional one — the whole
  difference between a price and a quantity — and the formatter counted
  characters, so `#,##0.##` behaved as `#,##0.00`.
- **A markdown heading deeper than six levels kept one of its hashes.** The
  level was clamped to six and then used to slice the marker off, so
  `####### deep` rendered as "# deep".
- **`ServiceLocator.get(optional: true)` threw instead of answering null.**
  `null as T` is a cast error for every non-nullable T, which is every type a
  caller writes — so the degrade path a widget uses to survive a service its
  host did not wire raised `type 'Null' is not a subtype of T`. An optional
  lookup now answers null when the type argument can hold it, and otherwise
  says, in the exception, what to write instead.

### A tab's icon came out as the wrong glyph

`tabBar` resolved a tab's `icon` through a local switch that knew three names
and answered `Icons.tab` for everything else — so a declared icon drew a
plausible WRONG glyph rather than the missing-icon cue, which is the harder of
the two to notice. It now goes through the shared resolver, like the chip
avatar and the simpleDialog option earlier in this release. That is four
copies of the same private icon table found in one pass — `chip`'s avatar,
`simpleDialog`'s option, `tabBar`'s tab and `textFormField`'s prefix — and the
shared resolver is the only one that carries the whole vocabulary. (The one in
`segmentedControl` stays: it answers null for an unknown name and the control
falls back to the segment's LABEL, which is more use than a missing-icon
glyph.)

### A signature could not be submitted

§10.19 says the binding holds "base64 PNG or SVG path", and its own
`onSignatureEnd` example writes `{{event.value}}`. Neither existed.

- The binding received an internal stroke dump — `{strokes, strokeCount,
  timestamp}` — which no document can render and no server stores as a
  signature.
- The event carried no `value` at all, so the spec's own example wrote NULL:
  the user signed and the form submitted nothing.
- `toImage`, which produces exactly the PNG the spec describes, was written
  and called from nowhere.

A finished stroke now encodes the pad and hands the document a
`data:image/png;base64,…` string, on the binding and on `event.value`.
Clearing puts the binding back to null. The stroke coordinates stay reachable
as `event.strokes` for a document that wants the vector rather than the
picture.

**Behaviour change**: a document that was reading `strokeCount` or `strokes`
off the *binding* must read them off the event instead. The binding now holds
the picture.

### A dragged Gantt bar reported where it started

`gantt` with `editable: true` moves a bar under the finger and reports the new
dates through `onTaskChange` — and it reported the dates from the bar's last
BUILD, not from the last drag update. The frame after the final update has not
been built when the gesture ends, so the tail of every drag was lost, and a
quick drag reported the task as unmoved: the server was told nothing had
changed, and the next refresh put the bar back.

### A plugin's services were registered under the wrong name, and never removed

`MCPPlugin.services` is a `Map<Type, Service>`, and the manager registered each
entry with `register<T>(service)` — which takes its key from the STATIC type of
its argument. That type is `Service`, so every plugin's services landed on one
key: the first plugin's service answered every lookup, the second overwrote it,
and `get<MyService>()` found neither. Unloading called `unregister()` with no
type argument at all, which infers `dynamic` and removed nothing, so a service
outlived the plugin that answered through it.

`ServiceLocator` gained `registerByType` / `unregisterByType` for the case
where the type travels as data, and the plugin manager uses them.

### One row without the sort field took the whole resource down

A `client://` resource can declare a `sort` step. The comparator substituted an
empty STRING for a missing field and handed it to `Comparable.compare` beside a
number, which throws — so a single row missing the field threw out of the
comparator and took the list, and the fetch around it, with it. A missing field
now sorts to one end, and mixed types compare as text.

### A poll channel's and a system monitor's first event reached nobody

`SystemMonitorChannel.start` created its broadcast controller and then emitted
the first reading synchronously — before any consumer could listen, because
`stream` answers `Stream.empty()` until `start` has run. Every consumer does
`await start(); stream.listen(...)`, and a broadcast controller drops what it
emits with no listeners, so that reading was thrown away every time. A
dashboard bound to the channel sat empty for a full interval and then filled
in, which reads as a slow backend rather than as a dropped sample.

`PollChannel` had the same shape and the same fault: a document refreshing on
a thirty-second poll waited the whole interval for its first update, which
reads as a slow server rather than as a dropped event.

Both now emit the first event on the next turn of the event loop, and `stop`
cancels it along with the interval timer.

### A `deep` watcher fired on every write

`state.watchers` with `deep: true` exists to fire only when the CONTENTS of a
map or list change. It fired on every write of an identical collection: the
baseline it compares against is a clone, cloning re-types (`{'a': 1}` is a
`Map<String, int>`, its clone a `Map<String, dynamic>`), and the comparison
rejected on `runtimeType` before it looked at a single key. A document
watching a fetched object deeply ran its actions once per poll.

### `errorBoundary` could not catch either

The same defect as `errorRecovery`, in its sibling: the renderer answers a
failed build with its own inline card, so the boundary's `catch` never ran —
its `fallback`, its default surface and its `onError` were all unreachable
from any document. Both now render their child through the rethrowing form.
(The fallback path too: a fallback that itself failed used to draw the
renderer's card rather than the boundary's default surface.)

### Every directed graph rendered as an undirected one

Three faults on the same edge, each of which alone would have hidden the
others.

- `directed` was read only per edge. §10.13's own example declares it on the
  graph — "topology-oriented defaults (hierarchical layout, directed edges)" —
  so the documented form drew plain lines. A graph-level `directed` is now the
  default for every edge, and an edge may still say otherwise.
- The arrowhead's direction vector was divided by the *square* of the edge
  length, so its size was `10/|d|` rather than `10`: sub-pixel for any edge
  longer than ten logical pixels, which is every real edge.
- The arrowhead's tip sat at the target node's centre, and nodes are painted
  after the edges — so what did get drawn was covered by the very node it
  pointed at. The tip now sits on the node's rim.

The result was a dependency graph that shows what is connected but never which
way anything points, with nothing said. Verified by counting the pixels in the
edge colour: a directed edge now paints more than a plain one.

### A radar series ignored `borderColor`

Every other series type takes `borderColor` as the line colour, which is what
§10 says it is. The radar polygon read only `backgroundColor`, so a document
that coloured its series the documented way got the palette default on that
one chart type — with a legend beside it in the colour it asked for.

### `timeField` opened its picker from a context it should not have asserted

`context.buildContext!` is the render context's stored context, and it is
nullable: asserting it made the tap throw wherever it was unset, and where it
was set it could belong to a different subtree than the one the user tapped —
which is the Navigator the dialog would have been pushed onto. Same fix as
`dateRangePicker` earlier in this release: the picker opens from the widget's
own build context. `dateField` had it too — all three date/time pickers
asserted the same nullable field.

### A refused `client://` URI said the wrong thing

`ClientResourceSchemes.parse` returns null for two unrelated reasons — a
malformed URI, and a path traversal segment (§8.3.3) — and the resolver
reported both as "Failed to parse URI". An author who wrote
`client://file/data/../secrets` was told their URI would not parse, which it
would; what happened is that the runtime refused to follow it. The two are now
distinguished, in the same words the per-scheme checks already use.

### A faded-out transport still took the tap

`mediaPlayer` hides its controls after a few seconds of playback by animating
them to zero opacity — and an `AnimatedOpacity` at zero still hit-tests. So the
tap meant to bring the transport back landed on the invisible play button
underneath and paused the media instead. The overlay is now ignored for hits
while it is hidden.

### The time picker opened at the wall clock, not at the time already chosen

`datePicker` opens on the date the binding holds; `timePicker` opened on
`TimeOfDay.now()` regardless. Correcting 09:30 to 09:35 meant spinning the dial
back from whatever the current time happened to be, every time.

### A navigation rail replaced the selected destination's icon with a house

`selectedIcon` is optional, and an absent one means "the same icon" — Material
resolves it that way from a null. The factory substituted `Icons.home` instead,
so the one destination the user is looking at showed something the document
never declared.

### A navigation rail could not report which destination was chosen

The index was substituted into an `index` KEY of the action map, which no
action reads. The standard spelling — `state.set` with
`value: "{{event.index}}"` — therefore wrote null. The handler now publishes
`event.index` into a child context, so the placeholder resolves wherever the
action puts it.

### The bar form of `progressBar` skipped the common wrappers

`visible`, `tooltip` and `click` (§2.2) apply to every widget, and the linear
branch applied none of them; it also never read `minHeight`, so a declared bar
thickness left every bar at the 4dp default. Both shapes are now built by the
per-shape factories that already existed in the file and had never been wired
to anything.

### The progress shape can now be named by the widget type

§2.5.14 gives `progressBar` a `type` property with `linear` and `circular` in
it, and that property is unreachable: the widget type and the property share
the key, and `extractProperties` strips it. `indicatorType` was the only way
to say it. The widget types now carry the shape as well —
`linearProgressIndicator` defaults to linear and `circularProgressIndicator`
(new) to circular, with `indicatorType` still overriding either. Before this,
`linearProgressIndicator` drew a spinner: a name that stated the shape and
then drew the other one. `progressBar` / `progress` / `loadingIndicator` are
unchanged.

### A doubly-parenthesised expression resolved to nothing

`((a + b))` — what a generator produces when it parenthesises something that
was already parenthesised — had only its outer pair stripped, leaving
`(a + b)` to be read as a state PATH. The path does not exist, so the binding
answered null and the label went blank. The strip now repeats while the
remaining pair still wraps the whole expression.

### `flow` showed one enormous child and nothing else

The delegate never overrode `getConstraintsForChild`, so every child inherited
the flow's own constraints — TIGHT whenever the flow sits in a sized box,
which is the ordinary case. Each child was forced to the full size of the
flow, so the first one filled it and every other one was placed off the bottom
edge. A tag list rendered as a single enormous tag, with nothing to say why.

Children size themselves now; the flow only places them, which is what a flow
layout is.

### `mediaQuery` breakpoints were not responsive at all

The widget matched against `xs` / `sm` / `md` / `lg` / `xl`, and the
breakpoint system answers with the §14.1.1 classes — `compact`, `medium`,
`expanded`, `large`, `extraLarge`. Nothing ever matched, so the exact-match
branch never ran and the fallback loop returned whichever key came first in
that obsolete list, at every window width: a phone layout on a desktop, or the
reverse, depending only on declaration order. The classes are now the spec's,
the old spellings are accepted as aliases so shipped documents keep choosing
the same layout, and a `default` key is honoured per §14.2.1.

### A `listTile` icon name outside four words drew an arrow

The tile carried its own icon table with `arrow_forward`, `arrow_back`,
`check` and `close` in it, and answered a forward chevron for anything else —
so `leading: "home"` drew an arrow. Same shape as the four tables already
folded into the shared resolver this release, one widget over: a plausible
wrong icon, which is harder to notice than a missing one.

### `expanded` / `flexible` with any wrapper asserted instead of laying out

Both are `ParentDataWidget`s: the surrounding `Row`/`Column` reads them by
looking at its own direct child. The factories applied the common wrappers
(`visible`, `tooltip`, `click`) *around* the widget, which hid it from the row
— so a document that declared `flex` and `tooltip` on the same node got a
Flutter parent-data assertion, a red rectangle, rather than a layout.

The wrappers now go inside, which is where the renderer already puts its own.

### Every `drawer` threw before it drew anything

The default header read the colour scheme through `context.buildContext!` —
outside any `if`, so it ran for every drawer, including the ones that supply
their own children and never reach the default. A render context with no
stored build context made that a null assertion, and the drawer became an
error card. The theme now comes from the drawer's own build context, and the
default header is built only when there is nothing else to show.

### A `radio` declared with only a `binding` would not select

The change callback was installed only when `onChange` was also declared, and
the label's tap handler read the legacy `bindTo` alone. So the shortest
correct form — a radio, a value, a binding — rendered and did nothing, and a
labelled radio ignored taps on its label. Both paths now go through the one
handler, which writes the binding first and dispatches `onChange` after.

### Forty-six dimension slots dropped a bound value

§3 says every value may be written as a literal, as `{value, unit}`, or as a
binding. `parseDimension` reads the first two and answers null for the third,
so any slot using it silently reverted to its default the moment a document
bound it — and a size that changes is *only* ever bound. `animatedContainer`
was the sharpest case: its `width`/`height` came back null, so the box had
nothing to animate between, which is the one thing the widget exists to do.

The tolerant reader (`dimensionOf`) already existed — a note above it records
nine such slots being fixed "so the next slot inherits it instead of repeating
the defect". Forty-six had not. They now all read through it: same answers for
a number and for `{value, unit}`, and a binding resolves.

### One stray keystroke emptied a `numberField`

`FilteringTextInputFormatter.allow` takes a pattern matching allowed
*characters*. This passed it anchored whole-string patterns (`^-?\d*$`), and a
string that does not match in full produces no matches at all — so the filter
kept **nothing**. A letter, or the thousand separator the field itself
displays, wiped the digits the user had already typed and took the binding to
null with them.

`thousandSeparator` was unusable for the same reason: the field renders
`1,234,567` and `onChanged` strips the separator before parsing, but the
formatter deleted the whole text the moment one was typed. The two halves of
the widget contradicted each other.

The filter is now a character class, and it includes the declared separator.

### The runtime asked the operating system directly, in three places

`client.platform`, `client.getSystemInfo` and the system-monitor channel each
ran their own ladder of `Platform.isAndroid` / `isIOS` / `isMacOS` / … and each
carried its own `kIsWeb` guard in front of it. Three independent readings of
one fact, which can disagree; a guard that has to be remembered at every new
call site; and no way for the embedder — which is the layer that actually knows
— to say otherwise.

The `client://` resolver's own web guards went the same way, so a document on
a browser now gets a named refusal from every filesystem scheme — and the
cache, which is not a filesystem, keeps working.

`dart:io` is now read in one file, which the web build never compiles, and
everything above reads `HostPlatform`. A host that knows better than the
process does (a kiosk shell, a remote session) states it with
`HostPlatform.override`, and the derived answers (`category`, `isWeb`) come
from the same value rather than being read again.

### The platform-split widgets could not be tested at all

`voiceInput` and `pdfViewer` reach the browser through a conditional import
that resolves to a no-op stub everywhere else. Off the web their factories
could only ever take the "not available here" branch — so everything below it
went unverified on *every* platform, not just off the web: the transcript
reaching its binding, the live-capture indicator, the maximum-duration
cut-off, and the whole §10.25 open-parameter fragment that decides which page
a PDF opens on.

Neither of those is browser code. Both factories now read their platform
entry points through a `@visibleForTesting` seam, so the logic that is not
browser-specific is exercised on any platform. Production still reads the
platform; nothing about the browser path changed.

### A debounced field lost its debounce as soon as it was wrapped

The debounced path built the field, then took the result apart and rebuilt a
`TextField` around its own handler and controller. That recognised exactly two
shapes — a bare `TextField`, or a `Focus` around one. A document that also
declared `visible`, `tooltip` or `click` got a wrapper back, the rebuild did
not recognise it, and the built field was returned untouched: no debounce, and
driven by a different controller than the one holding the debounced value.

The builder now takes the controller and the change handler as arguments, so
the debouncer owns both and everything the document wrapped around the field
comes back intact.

### A phone field showed its dialling code twice

`defaultCountry` set `prefixText` — which is what draws the code — and *also*
seeded the controller with the same string. So the code appeared twice
(`+82+82…` the moment anything was typed), and the seeding wrote into the
field without writing to the binding, so what was on screen and what the
document held disagreed from the first frame. Only the debounced path ever
showed it, because that path threw the seeded controller away.

The prefix is decoration now, and only decoration.

### A pasted one-time code landed entirely in the first cell

`otpInput` exists because a row of text inputs cannot distribute a pasted or
autofilled code across its cells — and the field carried `maxLength: 1`, whose
formatter truncates the arriving string to one character before `onChanged`
runs. So the distribution code never saw more than one digit, and the widget
behaved exactly like the composed version it replaces. The cells are kept to
one character by the distribution itself, which is what it was written to do.

### A page given as `{appBar, body}` could not draw its bar

`Scaffold` needs a preferred size and the `headerBar` factory hands back a
`Builder` around the bar — so the cast to `AppBar` threw, and the whole page
became an error surface. The rendered bar is now given a preferred size when
it does not carry its own.

### A `webView` given inline HTML showed nothing at all

The engine-absent path reported "no web view capability" for every case,
including the one that needs no engine: markup the document supplied itself.
The preview that shows it — labelled as source, with a badge when scripts are
off — sat in the file unreachable, and the document got a blank box plus an
`onError` for content it had already provided. Inline HTML now renders; a URL
with no engine still reports the absence, unchanged.

### `dialog` could not reach its own `alert` and `simple` forms

The widget type and the dialog's kind are both spelled `type`, and
`extractProperties` strips that key before the factory sees it — so the
property was always absent and every `dialog` was the custom form. `dialogType`
is the reachable spelling, matching `mediaType` on `mediaPlayer` and
`indicatorType` on `progressBar`. Additive: nothing that renders today changes.

## [0.7.4] - 2026-08-08 — a topology that arrives late is still drawn

`networkGraph` copied its node list once, in `initState`, and never again. A
bound `nodes` resolves from state, and in an app that state arrives after the
first frame — so the layout kept the empty list it was born with and the panel
stayed empty for good. `edges` looked fine the whole time because the painter
reads those on every paint: the two halves of the same widget disagreed about
whether late data counts.

Now the node list is re-read (and re-laid-out) when the declaration changes,
compared by what the document declares rather than by object identity — the
resolver hands back a fresh list every rebuild, and comparing references would
relayout every frame and throw away a drag.

### How it survived the previous cut

0.7.3 typed `nodes` / `edges` as bindable and shipped a test that passed, and
the note that went out said the runtime had always drawn a bound topology. Both
were measured wrong:

- the first probe returned the *same* pixel count for literal and bound. An
  identical number is a reason to distrust the measurement, and it was read as
  proof instead;
- the unit harness puts state in place before the first build. An app puts it
  there after. That difference is the whole defect, so the harness could not
  see it.

A five-way control (state visible as text · literal/literal ·
literal+bound edges · bound nodes+literal edges · both bound) is what
separated them. The regression here reproduces the ordering — empty state,
first frame, then the data — and fails without the fix.

## [0.7.3] - 2026-08-07 — the runtime answers for the spec's own examples

Six binding defects, all of them written down in the specification as its own
examples, all of them present in every release back to 0.5.1. None of them was
found by this package's 5,600 tests, because no test read the spec: the schema
says a document is well formed and the widget suites cover the paths their
author thought of. The first person to execute §3.6.1's own line was an author
following the document, after upload.

### The gate that ends this class

`test/spec/spec_expressions_test.dart` runs the forms §3 documents against the
engine, and `test/spec/input_binding_readback_test.dart` asks every input
widget the §2.6.0 question. Both are backed by a mechanical inventory: every
`{{ … }}` in the 1.4 prose is extracted (`tools/spec_codegen/bin/spec_examples.dart`)
and an expression that appears in NO bucket fails the suite — so a new example
cannot land unanswered, and nothing lands in "skip" without a written reason.
Its live half (`tool/capability_probe/run_corpus.py` in appplayer_core) reads
the same corpus off a painted screen.

The previous cut fixed two holes in the same argument parser (commas inside
quoted arguments, nested calls) and walked past the third, because nothing
enumerated the forms.

### Fixed

- **A function argument may be an operation.** §3.2.1's grammar makes an
  argument an `Expression`, and §3.6.1's example is `round(price * quantity, 2)`.
  Arguments that were not literals, paths or nested calls fell through to the
  path branch, so `floor(9 / 2)` became a lookup for a variable *named*
  `9 / 2` → null → an empty string on screen. Silent: an author sees `2:5`
  render as `:`.
- **A leading sign is not a binary operator.** `-1.57 + (value / max) * 6.28`
  (§10's gauge needle) split at index 0 and answered with the right-hand term
  alone — a needle drawn at the wrong angle, reported by nothing.
- **`filter(list, 'prop')`** — §3.6.2's truthy shorthand. Only the 3-argument
  and lambda forms existed, so §3.6.1's `length(filter(items, 'completed'))`
  answered 0 for every input, which reads like real data.
- **`reduce(list, (acc, item) => …, initial)`** — §3.6.3's accumulator form.
  Only single-parameter lambdas parsed, so the spec's own example returned its
  initial value: a total of 0 that reads like an empty cart.
- **`page.` and `state.` prefixes** — §3.5 makes `page.` the explicit alias of
  the bare resolution target (v1.0) and §17.2.5 lists `state.` as its synonym;
  §16.1.1 writes `{{state.isActive ? 1.0 : 0.3}}` as its own example. Neither
  resolved: the store was asked for a key literally called `page.count`.
- **`slider` read its binding back.** §2.6.0 is normative that `binding` is
  two-way — "the runtime reads the current value from the path and writes user
  input back". Only the write half was wired, so a bound slider sat at its
  minimum while the value beside it was right. The read-back matrix now covers
  the input widgets; `slider` was the one that failed it.

From documents written by following the spec.

### The matrix now asks whether anything was drawn

`widget_render_matrix_test` enumerated every declared widget and passed each
one that built without an error widget. A heatmap clamping every cell to one
colour, a chart plotting nothing, a player over a source that will not open —
all of those build cleanly and leave the page empty, which is the shape of
every defect an author reported from a screen. The matrix now screenshots the
frame and requires pixels on top of the page background, with host
capabilities wired (so `mediaPlayer` is exercised rather than reporting an
absent host) and state seeded from the bindings each spec example reads.

Turning it on immediately found: `heatmap` (below), `spreadsheet` reading
nothing, and six widgets that threw a **cast error** when a bound path held an
unexpected shape — `bottomNavigation`, `dataTable`, `kenBurnsImage`,
`resizable`, `tabBar`, `visibility` painted a red error box over the page
instead of ignoring the value. A mistyped binding is an authoring mistake, not
a reason to take the screen down; all six now read through the tolerant
helpers.

### heatmap

- **The scale comes from the data when none is declared.** `minValue` /
  `maxValue` are optional, and defaulted to 0..1 — so a heatmap of anything
  larger (a defect rate of 1.5..6.2, a temperature, a count) clamped every cell
  to the top colour: one flat block that looks finished and says nothing.
- **A fractional value is no longer printed as an integer.** Cells were rounded
  to whole numbers always, so 1.8 and 2.4 both read `2` — on a heatmap of rates
  or averages, where the first decimal is the signal, that is a wrong screen.
- **`showLabels` is documented for what it does.** The registry said "draw the
  numeric value inside each cell", which is `showValues`; it actually turns on
  the row and column labels. An author who declared `rowLabels` and saw nothing
  read the blank axis as their own mistake.

Measured on a built app before this cut went anywhere.

### A note on what these fixes change for documents already in the field

Four of them make a binding that read `null` read a value. That is the spec's
answer, and a document cannot have depended on the correct one — but it can
have been written around the wrong one, and some of those documents belong to
other people (a marketplace bundle is not ours to re-author). Specifically:
`page.` / `state.` prefixes now resolve, `filter(list, 'prop')` returns rows
where it returned none, a function argument that is an operation produces a
number where it produced an empty string, and `slider` follows its `binding`.
Where a `binding` sits beside a declared `value`, §2.6.0's precedence decides
and the declared value still stands while the path is unset — so a document
that never populates that path looks exactly as it did.

Reported as a live path by mark (Cloud's launcher model stacks renderers) and
(bundles that declare both on a slider, where the `value`
turned out to be a binding to the same unset path — no visible change there).

### Two documents can be on screen at once

Found by running the two live gates back to back instead of one at a time: the
second one opened its bundle, was told `ok`, and read the launcher. A gate that
reports on the wrong screen is worse than no gate.

- **The navigator key is the engine's, not the process's.** Every document that
  declares routes builds a `MaterialApp`, and its key came from the
  `NavigationService` singleton — so a second mounted document put the same
  `GlobalKey` in two places, Flutter truncated the tree at the second, and the
  first was torn out of its parent. One `Duplicate GlobalKey` line in the log
  was the only trace. `NavigationService.attach` now points at the front app's
  navigator, so navigation actions still act on what the user is looking at.
- **The route observer is the engine's too.** A `RouteObserver` may be attached
  to one navigator at a time (`observer.navigator == null` is asserted), so the
  shared instance failed the moment a second document mounted — which is what
  `onPause` / `onResume` hang from.


## [0.7.2] - 2026-08-07 — the alias is inferred from too

`mediaPlayer` opens `src ?? source` and 0.7.1 inferred the kind from `source`
alone, so a document written with the legacy spelling pointed at an `.mp3`,
inferred nothing, and fell back to video — the host was asked for the video
capability and an audio-only one reported it absent. Both now read the same
value. Reported against the published cut.

## [0.7.1] - 2026-08-07 — the spec states the standard, the runtime keeps reading the legacy

Backward compatibility is measured here, not asserted: `compat_probe_test`
runs 577 documents from this workspace through the last pre-1.4 registry, the
published one, and this tree. **A document the published registry accepts and
this one does not now fails the suite** — widening is free, taking a form away
closes bundles that are already in the field.

Result of that gate today: **0 documents lost**, 57 gained (forms that were
rejected at load and are accepted again).

### Legacy values are declared, not advertised

The registry gained `legacyValues:`. Those spellings go into the schema — so a
bundle carrying one still opens — and stay out of the prose, the generated
tables and anything that offers an author a choice:

- `linear.distribution` — `space-between` / `space-around` / `space-evenly`
- `qrCode.errorCorrection` — `L` / `M` / `Q` / `H`
- `codeEditor.theme` — `light` / `dark`
- `Color` — the pre-M3 slot names (`divider`, `foreground`, `textOnSurface`,
  `textOnPrimary`, `textOnSecondary`, `textOnBackground`, `textOnError`).
  These now *resolve* as well as validate: each maps onto the M3 role it meant,
  so a document that used to load and paint nothing paints the right colour.

A new audit section (`drift_audit` §L) reports any spelling the runtime renders
that the schema refuses, so this class cannot come back silently.

### Declared defaults now say what the runtime does

`drift_audit` §M compares each registry `default:` against the literal the
factory falls back to. Ten disagreed; in every case the implementation was
left alone and the documentation corrected, because the default is what a
document that says nothing already gets:

`gauge.strokeWidth` 20→10 · `gauge.labelFormat` `{value}`→`{value}%` ·
`gauge.startAngle` 135→-220 · `gauge.sweepAngle` 270→260 ·
`heatmap.showValues` false→true · `signature.showGuide` false→true ·
`codeEditor.theme` vsLight→dark · `terminal.prompt` `$`→`$ ` ·
`timeField.use24HourFormat` true→false · `timePicker.use24HourFormat`
false→true. (The last two disagree with each other; both are documented as
implemented rather than unified, because unifying them would change screens
that never named the property.)

### Visible without declaring anything

Four changes alter what an existing document draws even if it declares none of
the properties involved:

- **chart** — the entry reveal declared by `options.animation.duration`
  (default 1000 ms) now runs. `options.animation.duration: 0` restores the
  instant draw.
- **calendar** — the month fits the box it is given instead of scrolling, and
  a month that begins on the week's first day no longer carries a leading week
  of the previous month.
- **networkGraph** — the graph is fitted to its box (placements were built
  around a fixed centre of 200,200) and each `layout` draws its own shape.
- **codeEditor** — Tab indents by `tabSize` instead of moving focus.

`colorPicker` keeps its preset swatches: the registry said `pickerType: wheel`
while no implementation ever drew one, so the default is now `palette` — what
every picker has always shown — and `wheel` / `both` are opt-in.

### Also in 0.7.1 — validation that was declared but never applied

**Additive only.** A schema narrowing is a bundle break, not an authoring
hint: the runtime validates documents *at load*, so a slot that stops
accepting a value stops the bundles carrying it from opening. Nothing here
narrows anything — measured, not assumed (see below).

**A `validation` block written to `07_Security.md` §7.2.1 produced no rules at
all.** The section publishes two shapes and says a runtime MUST support both.
Shape B is an array keyed `rule`; this engine only ever read `type`, and its
switch had no default, so an array in the published spelling parsed to an
empty rule set — and an empty rule set validates everything. Shape A, the
constraint object, was answered with "legacy validation format detected" and
discarded. The workspace corpus holds **117 Shape B blocks, every one of them
already in the `rule` spelling**, so every declared constraint in it was
inert: the field accepted anything, quietly, and nothing anywhere said so.

- `rule` is read, and `type` still is. Documents authored against the shipped
  engine keep validating; documents authored against the published spec start.
- Shape A parses. `kind` becomes the matching rule, `maxLength` and `pattern`
  become their own, and they compose — `{kind: email, maxLength: 12}` now
  rejects on either.
- `phone`, `number`, `integer` and `date` are implemented. §7.2.1 published
  them; the enum had no entry, so they parsed to nothing even under the right
  key. Each checks shape only: an empty value is `required`'s business, so
  "optional, but must look like a phone number" stays expressible.
- An unrecognised rule or kind is now reported. A constraint nobody parses is
  one the author believes is running, and a typo used to be indistinguishable
  from a field with no rules.

**This changes behaviour for existing bundles, deliberately.** A form whose
`required` rule was inert will start refusing empty input. The author declared
that constraint; applying it is the fix, not a regression — but a bundle that
had come to depend on the constraint *not* running will behave differently.

**`box.margin` now takes the M3 spacing token, like `padding`.** Both slots
have always resolved it through the same helper; only the declaration was
narrower, which made the token unauthorable rather than unrenderable. A token
the theme does not declare produces no inset and is now reported once per
distinct value — `"16px"` in a padding slot has always resolved to nothing,
and saying so is the whole of the fix. The registry still accepts it:
tightening that pattern would stop published bundles from opening.

Verified additive by differential: 20 value shapes × 2 slots run against the
published registry and this one — **0 narrowed, 7 widened, 33 identical**
(`test/spec_compliance/box_spacing_widening_probe.dart`).

## [0.7.0] - 2026-08-05 — vector assets, and the ink that was painted under the page

**SVG draws, in both the image and the icon slot, on every platform including
the web.** `IconRef` has named `data:image/svg+xml` as an ordinary form since
1.4 and `icon`'s own example in the registry is `assets/icons/heart.svg`, so a
runtime that could not draw them made the spec's shipped example false. Vectors
take a picture widget rather than an `ImageProvider`, so the scheme dispatch
lives in `AssetResolver.vectorWidgetFor` beside the raster one — §6.12 requires
one resolution path for every `AssetRef` slot, and two dispatches would drift.
All five forms resolve: `data:`, `assets/`, `bundle://`, `client://` / origin
(asynchronous, with the slot's loading state while the read is in flight), and
network. Icons tint through a colour filter, which is what makes §2.5's "`color`
applies to the SVG form" true rather than aspirational. Adds `flutter_svg`.

**A tile reading `SVG not supported` was removed — it violated §6.12.4.** That
section forbids rendering the runtime's limitation in place of the asset, with
`Base64 not supported` as its example; an undecodable payload takes the slot's
declared fallback and the reason goes to the diagnostic channel. It was shipped
for one round, verified as correct by a live check, and was wrong the whole
time.

**Ink is painted where the document can see it.** `ListTile.tileColor`,
`selectedTileColor` and the splash / focus / hover overlays are painted into the
nearest `Material`, which is normally the app's — below every background the
document paints on the way down. A page with its own background therefore
covered them completely: the properties validated, rendered no error, and drew
nothing. Both widgets now own a transparent `Material`, which is the fix
Flutter's own assertion names. Measured live: 0 → 7,054 splash pixels with the
page background in place.

**Union-typed slots read every branch they declare.** `Dimension` slots were
read as `as num?` in 40 places, so the `{value, unit}` object and the binding
form threw on sight; `Action` slots were cast to `Map<String, dynamic>?` in 120
places, so a list of actions rendered a cast error, and the common `click` slot
accepted a list, rendered without complaint, and did nothing when tapped. Enum
slots resolve their binding before matching. `EdgeInsets` accepts a binding, per
entry as well as whole — `{left: "{{sidebar.width}}", top: 8}` is the shape
documents actually write.

**Properties the registry declared and the factory ignored, implemented:**
`dataTable.filterable` / `resizableColumns` / `virtualScroll`,
`tree.checkable` / `checkedKeys`, `textInput.showToggle` / `defaultCountry`,
`numberField.showStepper`, `codeEditor.copyable`, `list.overscan`.

### Also in 0.7.0 — expressions the spec's own examples use

**A `validation` block does something.** The rules were parsed, `validate` was
called on every keystroke, and the result was dropped — under a comment saying
it would be used "later if needed". A field declaring `required` or
`minLength` therefore accepted anything, which reads as input that was always
valid. The message now shows on the field; an explicit `error` still wins.

**§3.8 computed properties and §3.9 state watchers reach a document.** Both
were implemented and wired only to a runtime `services.state` block, so a page
or application that declared them the way the spec writes them — inside its own
`state` — got nothing at all: a computed value that never appeared and a
watcher whose actions never ran, neither of which reports anything. They are
read from the definition's `state` now, in the spec's own shape
(`"total": "{{a + b}}"`, dependencies detected from the expression) as well as
the older `{expression, dependencies}` wrap.

**`debounce` on a text field took the page down.** The debounced field looked
its own factory up as `TextField` while the registry key is `textInput`, so
the lookup returned null and the `!` threw during `initState` — every document
that declared `debounce`, which is the property a search box exists to use,
replaced its page with a null-check error. Both lookups use the canonical key
now, and the window itself is pinned: held until it closes, only the last
value in a burst delivered, and the caret never waits on it.

**A bound `selectedDate` moves the calendar.** The date was read once in
`initState`, so a calendar bound to state kept showing the month it first
rendered — a server push or a date picked elsewhere on the page changed
nothing, with no sign that anything had been asked of it. Its day-select event
also reports `event.value` now, alongside the `event.date` it already sent:
every other input reports `value`, and that is what a document binds by habit.

**`channel.send` on an inbound-only channel is reported.** It logged one debug
line and returned, so a document sending on an `mcpStream` got a success it
could not tell apart from a delivered message.

**A comma inside a quoted argument ended the argument.** `format(price,
'#,##0.00')` — §3.6.1's own example — arrived as three arguments, so the
pattern lost its grouping and its decimals and `1234.5` came back as `1235`.
`split(text, ',')` had the same shape. The splitter respects quotes now, as it
already respected parentheses.

**A nested call was read as a variable name.** An argument that was itself a
call fell through to the path branch, so `length(filter(items, 'completed'))`
— again the spec's example — looked up a variable literally named
`filter(items, 'completed')`, found nothing, and answered 0 for every input.

**`min` / `max` take the arguments they are documented with.** §3.6.1 writes
`max(a, b, ...)`; the implementation handled exactly two, and a third made the
whole call resolve to null — which a document shows as an empty value rather
than as an error.

**`map` accepts a lambda.** `filter` and `reduce` both read one; `map` went
straight to the property-name branch, stringified the lambda into a property no
item carries, and returned every item unchanged — the input list, which reads
as a mapping that did nothing rather than one that never ran.

**`{{runtime.version}}` reports the version this package implements.** It
answered a hardcoded `1.1`, two cuts stale and a number nothing else in the
system used; it reads `MCPUIDSLVersion.current` now.

**Client resources**: a workspace or temp file could be written and then not
read back. The containment check resolved the *target* through symlinks and
compared it against an unresolved root, so any workspace reached through a
link — `/var/folders/…` on macOS, and anything under it — rejected its own
files as escaping. Both sides are resolved now. A custom resource provider
that throws is reported as a result rather than escaping to the caller, and an
unknown file extension is treated as binary, which is what its own
`application/octet-stream` content type already said.

**Channels**: stopping a channel moves its state. The subscription was
cancelled but `_channelStates` stayed on `connected`, so `getChannelState` and
every binding reading it reported a live channel that would never deliver
again — and `toggleChannel`, reading the same stale picture, refused to turn it
back on. A channel action naming a channel that was never declared is reported
(`NOT_FOUND`) instead of returning success, which left a page waiting for data
with `onError` never firing.

**Dialogs**: `showOverlay` never worked — it looked for an `Overlay` *above*
the overlay's own context and threw every time; it reads the navigator's
overlay now. `showInput` disposed its controller while the dialog was still
animating out, tripping a framework assertion in debug and leaving a listener
on a dead object in release.

**Batch**: an empty `actions` list is a batch with nothing to do rather than an
authoring error — a document that builds its actions from a filtered list
produces one legitimately. A *missing* list is still an error.

**Error boundary**: the global `FlutterError.onError` and `ErrorWidget.builder`
are restored when the boundary is disposed. Both were taken over and never
given back — and `ErrorWidget.builder` was assigned from `build`, so the last
boundary to build owned the application's error surface for the rest of the
process, including after it was gone.

### Also in 0.7.0 — a shell app can reach its own pages

**A route declared in `routes` was unreachable inside a navigation shell.**
Four things had to line up and none of them did. The shell's `MaterialApp` was
built with `home:` and no `routes:` table, so no named route resolved there.
The shell registers a handler that maps a route to a tab index and returns
`false` for anything else — its own comment says "let other handlers process
this" — but the executor read that `false` as a refusal and stopped, so the
fall-through to the navigator never ran. The tab strip itself was placed with
`DefaultTabController(initialIndex:)`, which only applies at creation, so a
route-driven switch moved `_currentIndex` and the navigation state while the
screen stayed where it was. And that controller's listener was attached inside
`build`, stacking a new one on every rebuild.

Now: the document's routes are registered in both branches; a declining
handler hands the route on instead of ending it; a programmatic index change
drives the controller (a user tap still moves the controller first, and the
shell follows it — pushing back in that direction fought the gesture); the
listener attaches once.

**A launch route is honoured wherever there is a shell.** The shell picked its
tab from `appDefinition.initialRoute` and never consulted `RouteManager`, so
three stations opening the same application at `/kiosk`, `/pos` and `/kds` all
drew the first tab (reported 2026-08-03; present since 0.1.0). It
reads `RouteManager.initialRoute` now, which is the requested route when the
document declares it and the document's own otherwise. A launch route that
names a declared page with no tab of its own — the usual shape of a scanned
code — opens over the shell once the first frame exists, so back returns to
the tab the document names.

**`ComputedManager`**: every computed property threw. `_recompute` hands
`BindingEngine` a `SimpleComputedContext`, and the engine's resolution chain
asks for `themeManager` before it knows whether the path is a theme path — the
context was written to refuse, so nothing resolved. Watchers primed their
baseline only when `immediate: true`, so the first change reported `null` as
the old value and setting an unchanged value counted as a change. And
`dispose` cleared its own maps while leaving its closures on the shared
`StateManager`, so a discarded manager kept delivering for the life of the
state object.

### Also in 0.7.0 — one reading of `Color`

**Four color parsers became one.** The warning below was added to
`WidgetFactory.parseColor` and then the axis was measured properly: three more
parsers answered the same question differently, so whether a document was legal
depended on which property it landed in. The page renderer took `pink` and
`transparent` — neither is in §5.3.4 — knew no scheme slot at all, so a page
`backgroundColor: "primary"` was silently dropped, and read `#fff` as
`0xFF000FFF`, a near-black blue, where the spec says white. The theme took
`rgb()` and nothing else: no three-digit hex, none of the ten names. A dialog
parsed `#RRGGBB` without an alpha channel, producing `0x00RRGGBB` — fully
transparent, for a background that had been asked for explicitly. All four now
call `DslColor.parse`, which is §5.3.4 and nothing else: scheme slot, hex in
three lengths, the ten basic names, and `rgb()`/`rgba()` (accepted here for the
first time — the spec rated it SHOULD and the runtime rejected it).

**Three holes in the warning itself.** A malformed hex (`#12345`) returned null
without a word, which is the failure the warning exists to stop. A valid scheme
slot read on a surface with no theme was reported as *not a color*, sending an
author to fix a correct line. And the warn-once set was an unbounded
process-wide `Set` — colors arrive from state, so it grew for the life of the
process; it is capped at 128 distinct values and says when it stops.

An unresolved binding reaching the parser stays silent: it is the binding
layer's failure, and naming it a color error points at the wrong line.

### Also in 0.7.0 — `lazy` implements what it declares, and an unknown colour says so

**An unrecognised colour name is reported.** `parseColor` returned null and
the widget drew with no colour at all. Found on a live marketplace shelf: two
bundles used `color: "tomato"` and went through publish, approval, purchase
and install, then drew an uncoloured box on the buyer's screen with nothing
anywhere to read. `Color` takes hex, the ten basic names and the Material 3
scheme slots — §5.3.4 says CSS keyword colours are not canonical — so the
document is wrong, and the schema says so wherever a document is validated. An
installed bundle is not, which is why the screen had to. Once per distinct
value: a colour is read on every rebuild.


Found after 0.6.1 shipped, by fixing a harness rather than by a report.

**`lazy.content` accepts the source form.** §10.22 gives it two — an inline
widget, and `{ source: "ui://..." }` naming a fragment to fetch. Only the
first was implemented: a source went to the renderer as-is, which answered
`Widget type is required`, because a source is not a widget. Resolution is
delegated to `view` rather than rebuilt — `lazy` decides *when* a subtree is
built, `view` decides *what* a source resolves to — which also carries
`placeholder` and `onError` through to surfaces that already implement them.

**`onLoad` and `onError` fire.** Both were read into locals and silenced with
an `unused_local_variable` ignore, so a document that declared them waited for
something that never came.

Prose §10.22 named the `trigger` values `viewport` / `immediate` / `manual`
while the registry and the runtime have always used `visible`; a document
written from the prose failed schema validation. The prose now matches.

**Why it took this long to see.** Every spec-compliance suite judged a frame
after a single fixed 50 ms pump. `lazy` materializes from a post-frame
callback, so its failure arrived after the assertion had already passed — the
harness reported clean on a widget that drew an error box. The suites now
settle (capped at one second, because an indeterminate progress indicator
never settles and the default budget grinds for ten minutes before saying so).
Re-run across all five axes, `lazy` was the only thing hiding there.

## [0.6.1] - 2026-08-03 — documents the schema accepts now draw

**Every branch of every declared union now draws.** A property typed
`number | binding` was read as `properties['x'] as String?` in seven widgets:
the cast throws the moment an author writes the number the schema plainly
allows. `resizable.width` and `.height`, `pdfViewer.page` and `.zoom`,
`popover.open`, `stepper.currentStep`, `mediaQuery.condition`, `grid.columns`
and `chart.data` all took the page down on a document that validates.

Nothing caught it because nothing asked. The render matrix draws the examples
the spec ships, and those examples happen to use the *other* branch — so the
number form of `resizable.width` had never been rendered once.
`widget_union_branch_test` closes that: 141 branches, one document per branch,
built by overriding a single property on a document already known to draw.

**Two-way properties wrote to the wrong place.** The path was taken raw, so a
document written the documented way — `"width": "{{panel.width}}"` — read
through the resolver from `panel.width` and wrote back to a key literally
named `{{panel.width}}`. The read worked, the drag persisted nowhere, and no
frame ever looked wrong. `twoWayPath` unwraps the braces and rejects an
expression, which has no single target to write to.

**`IconRef` means all three of its forms, everywhere.** The primitive says a
name, a `{codepoint}` object and a `{uri}` object are accepted anywhere an
icon is taken; seven slots accepted only the string, and two of those carried
private icon tables that had drifted from the shared resolver. Fixing the
crash surfaced two slots that were not drawing the author's icon at all —
`accordion.icon` was read and never used, and `link.icon` drew `Icons.link`
whatever the document said.

**`grid.columns` accepts the responsive object the spec documents.** It never
did; the property was read as `int?`. The registry described that object with
a `{default, sm, md, lg}` vocabulary that appears nowhere else in the spec —
it now names the §14.1.1 form-factor labels the picker actually resolves, and
`pdfViewer`'s page and zoom are described as the one-way values they are,
because an embedded viewer reports nothing back.

An out-of-range `selectedIndex` on `bottomNavigation` now clamps instead of
tripping a framework assertion and taking the page with it.

**A definition-level `onInit` can call a tool again.** The hook runs inside
`initialize` (§1.5.2 puts it before the first render) and the tool executor was
registered from `buildUI`, so an application whose `onInit` loaded its first
data reached nothing at all — no error to the author, and the server never saw
the call. `initialize` now takes `onToolCall` too. A host that passes it only
to `buildUI` keeps working and is told what happened: the "no executor
registered *at all*" case is reported apart from "that tool is not registered",
because the two send the reader to different places.

**`kanban` joined §2.15.** It grew per-column scrolling in this cut, which is
what makes a widget need a bounded parent, and the hand-written list did not
follow. `bounded_parent_axis_test` now pins that list against what actually
happens under a scrolling page — including that the `sizedBox` remedy the
section prescribes works.

**A tab bar no longer rebuilds the page you came back to.** Every branch of
the application shell built its body from a `FutureBuilder` keyed on the
current route, so switching destroyed the outgoing page and built the incoming
one from nothing — `onInit` → `onMount` → `onReady` again, tools called again,
images fetched and decoded again, on every tap. A page that loads its data in
`onInit`, which is the shape §1.5.3 shows, re-fetched on every visit.

Pages now stay mounted: leaving one fires `onPause`, returning fires
`onResume`, and it is the same instance in between. A page is built on its
first visit, so six tabs do not run five `onInit`s before anyone has opened
them.

`onPause` / `onResume` had in fact never fired for a routed page at all. A
page covered by a pushed route is not disposed either — `dispose` never runs
and nothing else reports the change — so it heard nothing on the way out and
nothing on the way back. Both paths now report: the pushed-over case through
`RouteAware`'s `didPushNext` / `didPopNext`, which is the framework's own
answer to that question, and the shell case through the shell that owns the
selection. A `resume` with no `pause` before it no longer fires — §1.5.2 draws
them as a pair, and a page built already-selected was reporting `onReady` and
then immediately `onResume`.

What a paused page contains is paused too. An instance-level `lifecycle`
block heard `onInit` → `onMount` → `onReady` when its page opened and then
nothing ever again — leaving the page paused the page, not the widget inside
it, so a timer or a subscription started on mount kept running behind a tab
nobody was looking at. Embedded `view` definitions follow the same way.

Each page hook is now dispatched under its own event name. All seven were
labelled `mount`, so a host listening for `pause` would have heard nothing and
one listening for `mount` would have heard every hook. Nothing registers such
a listener today, which is why it was invisible.

**A destroyed page no longer fires `onPause`.** §6.8.3 said the unmount
sequence opened with it; §1.5.1 defines the same hook as losing focus *without*
being destroyed, and §1.5.2 draws it as half of `(onPause ↔ onResume)*`. The
spec contradicted itself — its own back-navigation line resumed a page the
line above had destroyed — and the runtime followed the wrong half. On a
routed page that made `onPause` fire *only* on the way to destruction while
`onResume` never fired at all, so a draft save or a timer stop written there
appeared to run and was discarded with the instance. §6.8.3 now splits on the
one question that decides it: does the outgoing instance survive?

§6.12.8 says what was previously nowhere: an asset carried as bytes through
state gives up its identity, so it is re-sent and re-parsed on every delivery
and the host never sees a reference it could apply a size policy to. §1.5.2
says the other thing that was nowhere: returning to a page is a new instance,
not a resume, so a fetch in a page's `onInit` runs on every visit.


**Two deprecation warnings were pointed at the wrong people.**

The legacy `tools.<tool>.result` mirror warned where it is *written* — on
every successful tool call. An author using auto-merge, which is the
recommended path and the common one, was told about a deprecation they cannot
act on; an author who actually reads that namespace heard nothing, because
reading a value that is present succeeds quietly. When the mirror goes, the
second author is the one whose document stops resolving. The warning now fires
at the read, once per path. The mirror itself still writes: removing it today
would break those readers silently, which is the failure the warning exists to
prevent. Its "removal in 0.6.0" line is gone too — this release is 0.6.1 and
the mirror is still here, so the sentence had stopped being true.

A theme that declares a role Material 3 retired (`background`, `onBackground`)
now says so rather than quietly resolving to the replacement.

**Chart padding scales with the box.** Every paint method opened with a flat
40px gutter and returned early when it left no room. A 140-tall chart with a
legend has 77px for the plot, so it drew a panel and nothing inside it — no
exception, no error widget, no warning. Turning the legend on by default made
that the common case; the flat number is what made it silent.

**`data:` images are decoded once per URI.** `MemoryImage` keys on the byte
list's identity, so decoding the same URI again produced a provider Flutter's
image cache had never seen: every rebuild re-ran the base64 decode and the
image decode for a picture that had not changed. Bounded at 64 entries,
oldest-first — a document can name any number of data URIs, and holding all of
them trades a stutter for a leak.

**`label` is declared on the eleven input widgets whose factories already read
it.** `otpInput` and `rating` are left alone: theirs do not.


**Three properties were declared, validated, and never drawn.** A new suite
asks what a widget *shows* rather than whether it drew — the render matrix
cannot tell a working widget from one that ignores half its document, because
both produce a clean frame.

- `chart` read only `showLegend`, a name that appears nowhere in §10, and
  defaulted it to false. A chart written the documented way — with
  `options.legend.position` — declared its dataset labels and drew no legend
  at all. The position is now read and honoured (`none` hides it); the legacy
  flag is consulted only when the documented property is absent, so a stale
  key cannot override the spec'd one.
- `scrollView` read `child` and ignored `children` and `slivers`, both of
  which the registry declares. Its own example scrolled an empty viewport.
  Slivers are laid out in order rather than dropped: this scroll view cannot
  host the sliver protocol, and content in the wrong arrangement beats content
  that vanishes.
- `floatingActionButton` required an undeclared `isExtended` flag before it
  would draw its `label` — which §2.8.7 documents as "Extended FAB label",
  with no such flag anywhere. Supplying a label now asks for the extended
  form; `isExtended` still wins when set explicitly.

**Theme roles resolve the same from both positions.** `{{theme.color.<role>}}`
went through a path that only knew what the bundle had declared, while
`color: "<role>"` derived the rest from `seed` — so a seed-only theme answered
one way in a colour property and returned empty to a binding. §5.3.1 says the
missing roles derive; that is now true from either.

**`MCPLogger.onRecord`** lets a host receive the runtime's diagnostics.
Without it they reach `dart:developer` and nobody else, which is the wrong
audience for a message aimed at whoever wrote the document — a theme role
declared and dropped, for instance. Records reach an installed sink in every
build mode; `enableLogging` still governs only the developer-log path.
Declaring a role Material 3 retired (`background`, `onBackground`) now says so
instead of quietly resolving to its replacement.


**`registerWidget` may now be called before `initialize`, and validation
honours what it registers.** It used to throw before initialization, which
made host widgets impossible to use as documented: schema validation runs
inside `initialize`, so a type registered afterwards was rejected in the very
document that introduced it, and the host was told its own extension was
malformed. Offering an extension mechanism and refusing what it produces is a
contract disagreeing with itself. The extension's own subtree is the host's
contract and is not checked; everything around it still is, so an unregistered
type stays the error it should be. `registerAction` is unchanged.

`StateChangeEvent` is exported alongside `StateManager` — a host bridging two
runtimes has to name the type it receives from `StateManager.stream`.


**Widgets are now drawn before release, not only validated.**
`test/spec_compliance/widget_render_matrix_test.dart` renders every widget in
the registry — each example the spec ships for it, plus a document synthesized
from its required properties — and fails on a drawn error widget as well as on
a thrown exception, since the renderer reports a broken widget by painting a
red box rather than by throwing. The first run failed 29 of 158. Everything
below is what that found; none of it was new breakage, and none of it was
reachable by schema validation, unit tests or a build, all of which were green.

- **`resolve<T>(null)` threw whenever `T` was non-nullable.** Factories were
  written as `resolve<String>(properties['x']) as String? ?? ''` — the author
  expecting null and supplying a fallback — and the cast threw before the
  fallback could run, so **every one of those fallbacks was dead code**. That
  is why `markdown` never once resolved the `content` alias its own source
  comment says it accepts, and why any binding that had not been set yet
  crashed the widget rather than falling back. Fixed at 26 call sites.
- **JSON integers were cast straight to `double`.** `"width": 640` threw in 19
  places across 8 widgets. They now go through `parseDimension`, which takes
  both the number and the `{value, unit}` object the schema allows.
- `dataTable` read `sortColumn` / `sortAscending` without resolving them,
  though the spec declares both `binding` — the documented form threw. Both
  were also read and discarded behind `ignore: unused_local_variable`, so the
  documented sort did nothing at all. It now dispatches `onSort` from sortable
  headers with `event.column` and applies the sort to the rendered rows.
- `staggeredGrid` cast `columns` to a number, though §declares
  `number | object` and its own example passes the responsive
  `{ default, md, lg }` map; `scrollDirection` was read and discarded, so
  `horizontal` looked like it had taken. Both honored.
- `stepper` required each step's `title` to be a widget while §2.6.20's
  example writes a string, falling back to a `titleText` key that appears
  nowhere in the spec.
- `splitter` read `sizes` as a string only, so the literal array in its own
  example threw. `segmentedControl` asserted when its bound selection had no
  value yet — the normal state of a fresh document. `dragTarget` rejected the
  `children` form the registry documents. `webView` called `setState` from
  `initState`, so any platform without a web view failed the whole page
  instead of reporting through `onError`.


`dateTimePicker.dateFormat` / `timeFormat` and `pdfViewer.showZoom` were
declared in the spec and never read by their factories, so setting them did
nothing. Found by the drift audit once its prose parser learned to read table
rows that name two properties in one cell.

`dateFormat` / `timeFormat` substitute the common pattern tokens (`yyyy`,
`MM`, `dd`, `HH`, `hh`, `mm`, `ss`, `a`); the bound value stays ISO-8601
regardless, so this changes only what the closed field shows. `showZoom: false`
pins the view, since the PDF open-parameter set has no control for hiding the
zoom widget on its own.

Picks up `flutter_mcp_ui_core 0.5.1`, whose schema stops silently accepting
malformed children. The floor stays `^0.5.0` — this is the same 1.4 cut,
finished, not a second one. Two documents in this package's own suite were
relying on the gap: the `demo_ui` timeline fixture bound its entries to
`events`, which the factory does not read (that panel had been rendering
empty), and a form-flow document carried `marginTop` / `marginBottom` inside
`style`, which nothing reads.

## [0.6.0] - 2026-08-03 — One asset path, 23 widgets, openUrl (spec 1.4)

### Changed — documentation

- README states 1.4 rather than 1.3, and its Quick Start compiles. It showed
  an `MCPUIRenderer` widget that **has never existed** in this package, with no
  Flutter import. Rewritten around `MCPUIRuntime.initialize` + `buildUI()`,
  including the point that `buildUI()` supplies its own MaterialApp when the
  definition declares navigation — wrapping it in another is what made every
  test in the showcase example see two Scaffolds.

### Fixed — the report that started this

A server read its own bundle, resolved the assets to `data:` URIs and put them
in state, and **neither widget that can paint an image could show them**.
`image` rendered the words "Base64 not supported" where the picture belonged.
`box.decoration.image` was the only field in its own resolver that never went
through `context.resolve`, so a bound source arrived as the literal
`"{{item.picture}}"` and matched no scheme.

Both were symptoms of one absence: every factory hand-rolled its own
`startsWith` chain, and between all of them only `http(s)`, `assets/` and
`data:` were ever handled — exactly the three a **synchronous** loader can
build. `bundle://` and `client://` were declared by the spec and implemented
nowhere.

- **`lib/src/assets/`** — `AssetRef` parsing, `AssetResolver` with injected
  readers for bundle / client / origin sources, and `AssetRefImage` so the
  asynchronous forms wait inside an `ImageProvider` and widgets stay
  synchronous (spec §6.12.5).
- `supportedForms` is honest by construction: a form appears only when the
  reader serving it was injected, so a runtime cannot declare more than the
  host wired (§6.12.4, §18.2.12).
- `image` / `avatar` / `icon` / `box.decoration` converge on that one path.
  `avatar` and `icon` consequently accept `data:`, `bundle://`, `client://`
  and the object form, where they used to accept two schemes and one.
- No `dart:io`: `client://` is an injected port, so the runtime still builds
  for web and each host supplies the reader its platform can honour.

### Changed — narrowing (why this is a minor)

- An empty string is no longer a valid asset source. A source that may be
  absent is expressed as a binding; the runtime treats a binding resolving to
  empty as unresolved (§6.12.2a, §6.12.4).
- `segmentedControl` renders its three variants differently. All three
  resolved to `SegmentedButton`, so a document declaring `tabs` or `buttons`
  got the same control and its declaration meant nothing.

### Added — 23 widgets

**Core** `fileInput` `multiSelect` `combobox` `otpInput` `dateTimePicker`
`accordion` `popover` `menu` `contextMenu` `breadcrumb` `pagination` `link`
**Advanced** `qrCode` `barcode` `pdfViewer` `diffViewer` `richTextEditor`
`splitter` `resizable` `kanban` `gantt` `spreadsheet`
**Client** `voiceInput`

Each carries the part its composition drops. `otpInput` distributes a pasted
or autofilled code across cells and declares one-time-code intent through a
single field — a row of `textInput`s has neither. `combobox` owns focus: the
list never takes it, arrows move a highlight without moving the caret, Escape
closes without clearing. `accordion` keeps collapsed panels in the tree, since
a removed subtree reads to assistive technology as content that does not
exist. `kanban`'s drop targets are the gaps between cards, so a move reports
*where* it landed. `gantt` lays header and rows from one scale, which is what
a grid-based composition cannot keep aligned through scroll. `spreadsheet`
evaluates formulas through the binding engine — the §7.1 sandbox — or not at
all, and `formulas` is off by default.

`qrCode` and `barcode` carry pure-Dart encoders rather than a dependency: this
runtime is embedded in several hosts, so a rendering dependency here is one
all of them take on every platform. Both refuse rather than emit something
wrong — a payload past capacity, contrast below 3:1, an EAN-13 whose check
digit does not match.

`pdfViewer` and `voiceInput` split by conditional import. The web branch works
for real (the browser's own PDF support; `SpeechRecognition`); the branch that
cannot reports through `onError` rather than rendering a control that does
nothing.

### Added — `navigation.openUrl` (spec §4.3.3)

Core had no way out of the application. Opening is the host's act, so the
runtime enforces the §7.3.4 scheme policy — `javascript:`, `data:`, `file:`,
`blob:`, `vbscript:` refused before the host is asked — and delegates through
a callback, the shape `openApp` and `exitApp` already use. Every refusal
reports: no handler, a host that declines, and a host that throws all fail
loudly, because a silent no-op is indistinguishable from a broken document.

### Added — 17 palette aliases

`dataGrid` `treeView` `meter` `video` `audio` `modal` `dialog` `alert`
`confirmDialog` `toast` `skeleton` `tag` `steps` `scrollArea` `numberInput`
`dropdownMenu` `code` `label`, plus `autocomplete` `collapsible` `hoverCard`
`navLink` on the new widgets. Accepted on input, never emitted.

### Fixed — an intermittent lifecycle test, and the code under it

`ResourceEntry.updateState` compared age with a strict `>`, so `Duration.zero`
— which means "already stale/expired on load" — only took effect if the clock
had ticked between `markReady` and the call. The same assertion passed or
failed by scheduling, and the suite failed intermittently on a different case
each run. Now inclusive; non-zero durations are unaffected, since age crosses
those between ticks either way.

### Dependencies

- `flutter_mcp_ui_core ^0.4.3 → ^0.5.0`, `mcp_bundle ^0.4.8 → ^0.4.9`
- adds `web` — reached only through conditional imports, never compiled into
  native builds. `isA<JSFunction>` was avoided so the SDK floor stays at 3.0.

## [0.5.4] - 2026-07-31

### Fixed — `registerAction` could not be called from outside the package

`MCPUIRuntime.registerAction(String type, ActionExecutor executor)` is public, but neither `ActionExecutor` — the type it asks for — nor `ActionResult` — the type that must be returned — was exported from the library. A host had no way to name either, so the method was unreachable and custom action executors could not be supplied at all.

Both are now exported. Additive: no existing name moved or changed. A regression compiles a host-defined executor against the library barrel, which is the only thing that can catch this — every in-package test names the types through their source files and passes regardless.

### Fixed — a definition's own initial state discarded `entry.*` and `identity.*` (§8.9)

A host adopts the entry and identity, then the definition's initial state is installed as a wholesale replacement of the state container — which cleared the roots they had just been published into. Every `entry.*` / `identity.*` binding then resolved to `null` for any definition declaring `state.initial`.

The symptom is silence rather than an error. A deep-linked screen renders with blanks where the link's parameters belong and reads as an ordinary visit by someone who is not signed in, which is precisely the reading §8.9.6 reserves for a runtime that does not implement this section at all.

Both definition types were affected through different calls — an application replaces the container, a page initializes it — and every sample document is a page. Routing was never affected: a launch route is read from the session rather than from state, so the deep link landed on the right screen and only its parameters went missing. `identity.*` recovered on the next promotion, since that writes a single path; `entry.*` never returned, because nothing re-adopts it.

`StateManager` now takes reservations: `reserveHostRoot(root)` marks a root as held on behalf of someone other than the document, and both `setState` and `initialize` carry reserved roots across a replacement. `EntrySession` reserves `entry` and `identity` when it is constructed. A reserved key present in the incoming state does not win — §8.9.2 makes these read-only to the document, so a collision is shadowing rather than supplying.

The reservation is registered rather than named inside `StateManager`, so a container that holds no host facts — an embedded scope's own state tree (§6.11.3) — reserves nothing, and a document there may keep its own state under those names.

**Why it shipped:** the §8.9 suite booted definitions with no `state.initial`, which is the one shape that hides this, and the launch-route assertions read the session object rather than a binding. Both gaps are closed: the regressions now cover application and page, and assert through resolved bindings.

## [0.5.3] - 2026-07-28 — Composition Profile: rendering definitions from other origins (spec 1.4)

Implements the consumer side of composition. Spec 1.3 §11.9 `dashboard` already said how an application presents itself *when embedded* — nothing said how an application *embeds*. This release adds that, so one bundle can compose several MCP servers into one product.

### Fixed — lifecycle hooks (spec §1.5, §6.8, §9.9.1, §18)

Auditing the seven hooks of §1.5.1 against this runtime found that no mount path implemented the full set, and that hooks were being dropped before execution ever came into it. A page written exactly the way §6.8.1 shows it — subscribe in `onReady`, release in `onDestroy` — parsed as a page with no hooks at all, so a device's live reading streamed when the page was embedded and sat blank when the same page was opened on its own, with every layer beneath reporting success.

**Parsing.** `LifecycleDefinition.fromDefinition(definition)` replaces `fromJson(lifecycleObject)`:
- Reads **both placements** §1.5.3 allows — top-level hook fields on the definition and a grouped `lifecycle` object — and merges them. Only the grouped form was read before.
- Accepts **a single Action** as well as an array (§1.5.1). A bare Action returned null, which is a hook that never runs.
- The canonical name is **`onInit`** (§1.5.1). `onInitialize` is accepted as a deprecated alias.
- `onEnter` / `onLeave` are not spec hooks — §6.8.3 already routes a page through `onMount` / `onUnmount` — so they are folded onto those as deprecated aliases.
- A hook named in both placements is an error per §1.5.3; until 0.6.0 it warns (`LifecycleDefinition.aliasWarnings`) and keeps one copy, so a document that used to load still loads. `fromJson` remains as a deprecated shim. Both removals land in 0.6.0 alongside the deprecations already announced for that release.

**Execution.** New `LifecycleRunner` owns hook order for every mount site; a site now says only *when* it mounted:
- **Routed pages** run `onInit` / `onReady` / `onDestroy`, which they never did — they ran only `onEnter` / `onMount` / `onLeave` / `onUnmount`, two of which are not spec hooks.
- **Applications** run `onMount` / `onUnmount`, and take `onPause` / `onResume` from the parsed definition rather than only from a legacy runtime-config path that a document could not reach.
- **Embedded `view`s** release on unmount. The embedded path started subscriptions and never ended them, so a tile that went away left the node streaming to a scope nobody read.
- **Teardown has one owner** — the widget that mounted the definition. Navigation used to tear the outgoing page down as well; with `onLeave` folded onto `onUnmount` that overlap would have fired the same hook up to three times and `onDestroy` twice.

**Placements that were never implemented at all:**
- **Instance-level hooks on any widget** (§6.8.2) — a widget's own `lifecycle: {}` block was read nowhere, so it was silently dropped. New `LifecycleHost` wraps a widget only when it declares hooks.
- **Template instances** (§9.9.1, and a MUST in §18) — a template's `onMount` / `onUnmount` fire once per instance. `UseTemplateFactory` ran neither.

Covered by `test/runtime/lifecycle_matrix_test.dart`: the same document mounted as a routed page, as an embedded `view`, and as an instance-level block must run the same hooks in the same order. Each path passed its own tests in isolation before, which is why the divergence stayed invisible.

### Added — entry & identity (spec 1.4 §8.9)

A definition is often reached from outside the app — a scanned code, a tag, a link — and the viewer may or may not be signed in. This adds the consumer side of that: what a document may read about its arrival, and the one transition it may request.

- **`entry.*` / `identity.*` bindings** — `entry.route`, `entry.params.*`, `entry.issuer.*`, `entry.grant.scope`, `entry.canSteward`, `entry.notice`, `identity.state`, `identity.subject.*`, `identity.canPromote`. Read-only, and `null` on a runtime whose host wired nothing (§8.9.6), so a document written against §8.9 degrades to its guest rendering instead of failing.
- **`identity.promote` / `identity.release` actions** — carry no credential in either direction; the result reports only whether the transition occurred. Unsupported (not failed) when the host wired no handler.
- The value types (`EntryContext` / `IdentityContext` and friends) live in `flutter_mcp_ui_core` alongside the other spec types; this package re-exports them and owns the behaviour. A type that only a Flutter runtime can name is a type an authoring tool or validator cannot check.
- **`EntrySession`** on the runtime — the host adopts an entry, adopts or replaces the principal, and registers promotion handlers. Replacing the principal re-evaluates bound expressions **in place**: the document is not rebuilt and its state is not discarded (§8.9.4).
- **Launch route** — `MCPUIRuntime.initialize(..., launchRoute:)` opens the definition at a requested page instead of its own `initialRoute`, and `entry:` implies one when the entry named a route. The two are kept apart deliberately: §8.9.1 reserves the `entry.*` tree for definitions reached from **outside**, so an in-app `navigation.openApp` sets only the route. Folding it into an entry would make every app-to-app open read as a scan to a document asking how it was reached. A route the document no longer declares is **not** honoured silently: the runtime falls back and reports `RouteManager.launchRouteMissing`, because a stale binding that renders the home page looks exactly like a working one.

`entry.params` is a separate root from `route.params` by design — route parameters say where in the document the viewer is, entry parameters say what was scanned to get here, and only the latter survives internal navigation.

**These bindings are not authority.** They decide what a screen offers; every privileged operation is still authorized at the serving origin (§8.9.5).

Two guards found by mutating the harness rather than by review:
- A `state` action targeting `entry.*` / `identity.*` is rejected (`READ_ONLY_BINDING`) instead of silently dropped.
- Resolution has a **dedicated branch** ahead of the generic fallback. Without it the fallback searches page and app state first, so a document could set its own `page.entry` and forge both `canSteward` and a launch route. Pinned by `test/entry/entry_identity_test.dart` "document state cannot shadow entry.* or identity.*" — the first version of that suite passed with the branch removed, which is what surfaced the hole.

### Added
- **`view` widget** (`src/widgets/utility/view_factory.dart`, spec §2.13.1) — embeds a `DefinitionSource` anywhere in a tree. Accepts all four source forms (§1.9.1): an inline definition, a `ui://` uri on the current origin, a qualified `{ $ref, from }` reference to another origin, or a binding to a definition held in state. Supports `props` / `fallback` / `loading` / `onError` / `theme`.
- **`MCPUIRuntime.registerDefinitionResolver(resolve)`** — the host seam, mirroring `registerStreamSource`. The runtime never learns how a connection is opened; establishing outbound connections is a host capability (§6.11.1). Held on `Renderer` (root contexts are created on demand) and carried down by `RenderContext.createChildContext`.
- **`RenderContext.createEmbeddedScope({props, inheritTheme})`** — the isolated scope an embedded definition renders in (§6.11.3, §7.10.1). A fresh `StateManager` is what makes the isolation real; `props` is the only embedder→embedded channel, and `localVariables` are deliberately not inherited.
- **`RouteValue` widened to any `DefinitionSource`** (`src/routing/route_value.dart`, spec §1.2.1) — a whole route may be another origin's page. Origin-carrying route values normalise to a page whose content is a single `view`, so the route surface and the widget surface cannot drift apart; both go through one implementation. Inline `PageDefinition` route values (a v1.0 spec form this runtime had never supported) now work too, as does the v1.3 `{page, transition}` wrapper.

### Changed
- `RouteInfo.pageUri` typed `String` → `dynamic`. A route value is no longer necessarily a uri. Source-compatible (Dart implicitly downcasts from `dynamic`), and a uri route still yields a `String`; only the new structural forms differ. No consumer outside this package's own tests reads it.
- Page caching keys through `routeValueCacheKey()` in both consumers (`RouteManager`, `ApplicationShell`). Structural routes key by route path, not by uri — two routes reading the same uri from **different** origins must not share a cache entry, which would render one device's UI on the other's route. The same key is used by the lifecycle lookups so `onEnter` / `onLeave` / `pagePause` keep firing for composed routes.
- `flutter_mcp_ui_core` floor raised `^0.4.2 → ^0.4.3` (the regenerated widgets schema carrying `view`). Consumers should bump to `^0.5.3`.

### Security
- Registering a resolver is how a host **claims** the Composition Profile. Without one, `view` fails closed and renders its `fallback` — it does **not** resolve a foreign `$ref` against the host's own origin, which would put one server's UI under another's identity (spec §7.10.1 rule 6, §18.7.3).
- An embedded scope cannot read the embedder's state, and failure is contained per view: a dead origin renders that view's `fallback` while its siblings and the embedding page keep rendering.

### Fixed — analyser cleanup shipped in the same cut (62 issues → 0)

Not cosmetic-only; three of these change behaviour and are called out as such.

- **`BuildContext` used across `await` (6 sites)** — `PermissionManager._promptUser` / `checkAndPrompt` and `ClientActionHandler` could raise a dialog on an element that had already been unmounted (a page popped while the action was in flight), which throws. All six now re-check `context.mounted` first; a gone surface yields "no decision" instead of an exception. One pre-existing `// ignore: use_build_context_synchronously` was replaced by a real guard. **Behaviour change**: a permission prompt whose surface disappeared mid-flight is now declined rather than throwing.
- **`Radio` / `RadioListTile` migrated to a `RadioGroup` ancestor** — Flutter deprecated the per-widget `groupValue`/`onChanged` pair. `radioGroup` now wraps its tiles in one `RadioGroup`; the standalone `radio` widget carries its own single-item group so DSL documents are unchanged. **Behaviour change**: the widget tree gains a `RadioGroup` node, which downstream widget tests that assert on tree shape may see.
- **`SemanticsService.announce` → `sendAnnouncement`** — the replacement requires a `FlutterView`, and these call sites are manager classes with no `BuildContext`, so they now resolve the same implicit view the deprecated call used internally. **Behaviour change**: with no implicit view (multi-window / view-less embedder) an announcement is skipped rather than asserted.
- `cacheExtent` → `ScrollCacheExtent.pixels(...)` in `listview_factory` / `virtualized_list` (typed replacement; same pixel value, DSL key unchanged).
- `Matrix4.scale` / `translate` → `scaleByDouble` / `translateByDouble`.
- Deferred-renderer placeholders in `phase_2_4_factories` no longer bind unused locals (the property reads that record author intent remain).
- Legacy-form bundle adapters (`bundle_page_adapter`, `bundle_ui_adapter`, `ui_definition`) read deprecated inline fields **on purpose** — that is what makes older bundles keep working. Those reads now carry a single-line `// ignore:` with the reason stated, instead of appearing as unresolved debt.
- Assorted lints: `curly_braces_in_flow_control_structures`, `prefer_const_constructors`, `unnecessary_brace_in_string_interps`, `no_leading_underscores_for_local_identifiers`, a nullable `TabController` that is non-nullable.

`dart analyze lib` is now **No issues found**, and the publish dry-run no longer reports an analyser warning.

### Notes
- Purely additive for existing documents: `from` absent means the current origin, so every 1.3 document keeps its exact meaning.
- Tests: 21 new (`test/widgets/v14/` — `view` 10, `RouteValue` 11). **4341/4341 green** (full suite, re-run after the cleanup above).

## [0.5.2] - 2026-07-19 — `client.mcpStream` channel type: MCP-server-pushed live streams (spec 1.3 §8.6.2)

### Added
- **`client.mcpStream` channel type** — the first channel that carries an MCP-server-**pushed** live stream. The prior five types cannot: `client.poll` re-invokes a tool on an interval (pull) and `client.websocket` is a raw socket outside MCP. `client.mcpStream` subscribes a host-registered stream source identified by its `uri` scheme and forwards each server push through the normal channel machinery (lifecycle, backpressure, `onMessage`/`onError`/`onConnect`/`onDisconnect`). `McpStreamChannel` (`src/channels/channel_types/mcp_stream_channel.dart`) implements it; `ChannelManager._createChannel` gains the case with a **late-bound** resolver (the channel is created at page init but the host registers its source after runtime init, so resolution is deferred to `start()`).
- **`MCPUIRuntime.registerStreamSource(scheme, open)`** — the host seam. A host wires a real transport per uri scheme (e.g. `ble` → a BLE scan hub) while the runtime stays transport-agnostic; all schemes share one resolver on the channel manager. Mirrors `registerToolExecutor`.

### Changed
- `flutter_mcp_ui_core` floor raised `^0.4.1 → ^0.4.2` (the regenerated page schema listing `client.mcpStream`); `mcp_bundle` floor raised `^0.4.0 → ^0.4.8` (floors-at-latest on cut). Consumers should bump to `^0.5.2`.

### Notes
- Purely additive and version-neutral: a runtime predating the type hits `_createChannel`'s `default` branch and ignores the unknown type (graceful coexistence). The `major.minor` DSL-version gate (`MCPUIDSLVersion`) is unchanged — `since v1.3`.

## [0.5.1] - 2026-05-23 — spec compliance Round 2 + mcp_bundle 0.4.0 cascade

### Changed (cascade)
- `mcp_bundle` caret bumped from `^0.3.0` to `^0.4.0`. The downstream `UiSection.pages` field switched to `Map<String, PageDefinition>`; this runtime's `bundle/bundle_page_adapter.dart` now iterates `uiSection.pages.values` so bundle activation still walks every page. Consumers should bump to `^0.5.1`.
- `flutter_mcp_ui_core` caret bumped to `^0.4.1` (mcp_bundle cascade).

### Added
- MCP wire shape unwrap — tool responses shaped as `{content:[{type:'text', text:S}], isError:bool}` now unwrap and JSON parse `S` before auto-merge (spec §3.10).
- `StateChangeEvent.source` canonical enum (`action` / `tool` / `subscription` / `system`) per spec §3.11. `mergeState` defaults to `'tool'`, `StateActionExecutor` to `'action'`, resource notification to `'subscription'`, `updateAll` to `'system'`.
- `RenderContext.onResourceRead` / `onResourceList` — separate host callbacks for spec §4.5 `read` / `list` sub-actions (fallback to `onResourceSubscribe` for backward compat).
- `onSubscriptionError` callback — spec §4.5 named field, dispatched when host subscribe handler throws. `event.{uri, binding, message}` child context.
- Non-Map response `event.value` wrap — spec §4.4.2: list / scalar / null tool responses expose `event.value = <response>` (with other `event.*` keys null).
- Common `click` field auto-wrap (spec 1.3.4 §2.2) — `WidgetFactory.applyCommonWrappers` now wraps any widget carrying a `click: Action` property in a `GestureDetector` and dispatches the action through `RenderContext.actionHandler` on tap. Universal across all 97 factories that call `applyCommonWrappers`; pure layout / decoration widgets (`box`, `card`, `linear`, `stack`, ...) become tappable without nesting a `gestureDetector` wrapper. `click` is resolved through the binding engine, so action maps may be supplied inline or via `{{...}}` binding. Click is applied BEFORE the enabled-state wrap so `enabled: false` (IgnorePointer) correctly suppresses the gesture surface. Widget-local activation slots (`button.onTap`, `iconButton.onTap`, `richText.spans[].onTap`, ...) remain canonical for those widgets and are unaffected.
- 26 new regression cases under `test/spec_compliance/runtime_spec_fix_2026_05_14_test.dart` locking the above.
- 6 new regression cases under `test/renderer/widget_factory_test.dart` for the common `click` field: GestureDetector wrap shape, end-to-end tap → action dispatch, tooltip + click coexistence, backward-compat no-click pass-through, non-Map click ignore, and `enabled:false` suppression via IgnorePointer.

### Deprecated
- Envelope `{success, result, message}` auto-unwrap — slated for removal in 0.6.0. Warning logged once per process.
- `tools.<tool>.result` namespaced mirror — slated for removal in 0.6.0. Warning logged once per process.

### Changed
- `runtime_engine.handleResourceNotification` / `handleMCPNotification` no longer apply `content[binding]` heuristic — raw content stored at binding per spec §4.5.
- Lifecycle `_renderContext` null short-circuit replaced with explicit error log.

### Fixed
- **Storage, one-shot reads and permissions did not scope to the origin
  either.** A `resource` read from an embedded subtree returned the embedder's
  resource under the embedded document's uri (a wrong answer, not a missing
  one); two devices on one screen shared a single storage key space, so the
  second to write a key silently overwrote the first and each read the other's
  value back as its own; and an embedded document could prompt for — and be
  granted — a permission the embedding app never held, which let any embedded
  server escalate through the screen it was given. Reads now route through
  `registerOriginResourceReader`, storage keys are prefixed by the scope's
  origin, and a scoped action is refused before any prompt when the embedder
  does not hold the permission.
- **An embedded subtree rendered against its origin but did not act against
  it.** `view` brought another origin's UI in; every `tool` action inside it
  still took the app's own path and landed on a session with no client for that
  device, so a composed screen looked finished and did nothing (observed as
  `session.tool.no_client` while both tiles rendered). `RenderContext` now
  carries an ambient `origin` — set on the embedded scope, inherited by every
  descendant, never read from the renderer because an origin scopes a subtree
  rather than a tree — and a scoped `tool` action routes through the host's
  `registerOriginToolCaller`. A scoped subtree with no bridge reports rather
  than redirecting: running one device's tool name against another server is
  worse than failing.
- **The resolver did not reach the context a page renders with.**
  `registerDefinitionResolver` stores it on the `Renderer`, and each
  `RenderContext` copied the field at construction — but two of the five
  construction sites did not, including the router's, which is the path a
  bundle takes. A host that had claimed the Composition Profile therefore saw
  `view` report that the runtime does not implement it. `RenderContext`
  now reads through to its renderer, so the profile reaches the tree by
  construction rather than by every construction site remembering; an
  explicitly-set resolver still wins.
- `ApplicationDefinition.fromUIDefinition` narrowed `routes` to
  `Map<String, String>`, so an application carrying a v1.4 route that names
  another origin (`{"$ref": ..., "from": {"connection": ...}}`) threw while
  parsing and the app could not open at all. The error named a type cast, not
  routes, so nothing pointed at composition. Routes now keep their declared
  shape.
- Tool responses arriving in MCP wire shape were merged as `content` / `isError` literal keys instead of unwrapped — now spec §3.10 compliant.
- `TemplateParamDefinition.validate` now skips declared-type and enum checks when the supplied argument is a binding expression (`"{{...}}"`). Mirrors the same fix in `flutter_mcp_ui_core`'s `TemplateDefinition.validate`; covers the extended-template (`resolveExtended`) path. Previously a template param declared `type: boolean` rejected every expression-bound argument (always a String at validate time), causing `use` invocations to surface the `Template not found:` placeholder. Spec §9.3.1 mandates only required / default / enum / validator and expressions resolve at runtime so cannot be compared against the enum list here either. Non-expression arguments still take the type / enum path unchanged. Regression: full templates test suite 88/88.
- `TemplateRegistry._substituteValue` now type-preserves whole-value placeholders. A param value shaped as a single `"{{name}}"` (with no surrounding literal text) was previously stringified by `_substituteString` via `value?.toString()` — a List param landed in the expanded template body as `"[a, b]"`, a Map as `"{x: 1}"`, an action Map (`{type:"tool",...}`) as `"{type: tool, ...}"`. Downstream factories receiving those props could no longer cast back to `List` / `Map<String, dynamic>?` (observed runtime: `'String' is not a subtype of type 'Map<String, dynamic>?'` from `inkWell.onTap` when a `template params.onActivate` action Map was forwarded into a nested `use`). The substitution now short-circuits whole-value placeholders to the raw param value; partial placeholders (`"Hello {{name}}"`) still take the string path unchanged.
- `ListViewWidgetFactory._ensureStableConstraints` is now orientation-aware. The defensive guard that wraps the ListView in a `SizedBox` when the parent supplies an unbounded constraint previously only checked `hasBoundedHeight`, so a `list` with `orientation: 'horizontal'` mounted inside a `Row` with a `Spacer` / `Expanded` sibling threw `Horizontal viewport was given unbounded width` at layout time (followed by a cascade of `RenderBox was not laid out` exceptions). The guard now branches on `scrollDirection`: horizontal lists check `hasBoundedWidth` and fall back to `SizedBox(width: MediaQuery.size.width)`; vertical lists keep the existing `hasBoundedHeight` / `SizedBox(height: ...)` path. Author intent is unchanged — explicit `shrinkWrap: true` or a parent-supplied size still short-circuits the guard.
- `text` widget pins `theme.color.onSurface` when `style.color` is unspecified. Spec §5.4.2 deliberately omits a `color` field on typography roles (Material 3 separates typography from colour), so `variant`-only / no-`style.color` text returned `TextStyle(color: null)` and Flutter fell through to the ambient `DefaultTextStyle.of(context).color` — which inherits from an ancestor `Theme` whose brightness can briefly diverge from the ThemeManager's effective mode during host tab transitions (an AppRendererScreen remount sees a stale `MediaQuery` / `Theme(brightness:)` frame before the host wrap re-applies its override). Visible in dark mode only — both ambient branches yield near-black under light, so the divergence is invisible there; in dark the same race surfaced as black-on-dark text frames after tab cycling. The factory now resolves `theme.color.onSurface` (the M3 canonical text colour) through ThemeManager at build time, breaking the ambient dependency. Author-supplied `style.color` still wins via the existing `merge` path. Regression: 2 new widget cases in `test/runtime/text_color_pin_test.dart` (onSurface pinned despite light-Theme ancestor / inline style.color overrides the pin).
- `ThemeManager.flutterThemeMode` now honours `_hostBrightnessOverride` unconditionally (in lockstep with `_resolveEffectiveMode`). Previously the override only applied when the bundle declared `mode: 'system'`, so a bundle with `mode: 'dark'` would resolve `theme.color.onSurface` to the host-pinned brightness via `getColorValue` while `MaterialApp.themeMode` still picked dark — the colour-token path and the ambient `ColorScheme` came from different brightnesses, producing the "ambient onSurface flips between frames" race the tab-cycle text fix above is the second half of. Regression: 5 new cases in `test/runtime/text_color_pin_test.dart::flutterThemeMode honours host override unconditionally`. Test `theme/theme_manager_test.dart::TC-TH-03 flutterThemeMode ignores host brightness ...` was inverted to lock the new contract (renamed to `... honours host brightness ...`) — policy change 2026-05-21, AppPlayer-class hosts are themselves "the system" for embedded bundles.
- `ThemeManager._resolveEffectiveMode` now treats a non-null `_hostBrightnessOverride` as the unconditional winner — previously the override only applied when `_themeMode == 'system'`, so a bundle that hard-declared `theme.mode: 'dark'` ignored the host's light/dark toggle entirely. Worse, the toggle's apparent effect depended on race-timing between `setTheme(appDef.theme)` (driven by the bundle's manifest at mount) and `setHostBrightness(...)` (driven by the host's chrome preview-mode pin) — whichever landed last won, producing an intermittent "text widget stays dark / surrounding chrome flips light" leak in `tools/builder/vibe_studio/vibe_studio_workspace`. `setHostBrightness` also now notifies unconditionally (the previous `if (_themeMode == 'system') notifyListeners()` guard would swallow the brightness change when a bundle declared an explicit mode). AppPlayer-class hosts are themselves "the system" for embedded bundles — when the host pins brightness, the bundle MUST follow. The identical-override early-return guard (`_hostBrightnessOverride == brightness`) is preserved, so no spurious rebuild. Regression: 6 new cases in `test/runtime/theme_host_override_priority_test.dart` (light flips dark bundle / dark flips light bundle / clear restores declared / always-notify / identical no-op / fingerprint changes for renderer cache invalidation).
- `RuntimeEngine.initialize` now forwards `ThemeManager` mutations to engine listeners. `setTheme` / `setThemeDefinition` / `setThemeMode` / `setHostBrightness` / `applyOverride` calls already invoked `ThemeManager.notifyListeners()` (six call sites), but the engine never `addListener`ed on `_themeManager`, so the notification stopped at the manager and widgets never rebuilt on a theme mutation. Hosts worked around this by bridging through `_stateManager` as a noop forward (sentinel: `tools/builder/vibe_studio/.../dsl_workspace_view.dart`). Spec `mcp_ui_dsl/spec/1.3/05_Theme.md` §L56 ("theme.mode … changes trigger theme recomputation and re-render") makes this re-render obligatory; the engine now satisfies it natively. The listener tear-off (`_themeListener = notifyListeners`) is held on the engine and detached in `destroy()` — ThemeManager is process-singleton, so an unreleased listener would outlive a destroyed engine and fire `notifyListeners` on a disposed receiver. Multi-host theme isolation (per-runtime ThemeManager) is unrelated to this fix and remains a separate refactor track. Regression: 3 new cases in `test/runtime/theme_forward_test.dart` (theme mutation forwards / destroy detaches cleanly / host bridge workaround is no longer necessary).

## [0.5.0] - 2026-05-03 - Spec ↔ implementation alignment (1.3.3)

- Channel callbacks: `onMessage` (canonical, `onData` retained as getter alias) + new `onConnect` / `onDisconnect` dispatch.
- `chart` adds donut / polar / bubble; `codeEditor` accepts 7 themes (vsLight/vsDark/monokai/solarizedLight/solarizedDark/github/dracula) + 14 languages.
- `lazy.trigger: visible` (spec rename from `viewport`); `manual` case recognised.
- `services.kind: polling` / `subscription` accepted (mapped to existing `periodic` / `continuous`).
- `template.styles` map field; `bottomBar` / `rail` navigation canonical (legacy `bottomNavigation` / `bottom` aliases retained).
- Bumps `flutter_mcp_ui_core` to `^0.4.0`.

### Fixed
- `ThemeManager.getColorValue(slot)` — falls back to the fromSeed-derived M3 28-role palette when the slot is absent from the bundle's raw `theme.color` map (spec §5.3 expects bundles to declare only `seed` plus a handful of overrides; the missing roles must derive). Previously the lookup only consulted `_themeData = definition.toJson()` (raw, no derive), so DSL bindings like `theme.color.surfaceContainerHigh` resolved to `null` for any bundle that omitted the role — even though `toFlutterTheme().colorScheme.surfaceContainerHigh` was filled correctly. The two paths now match. Light / dark schemes are cached; cache is invalidated on every `setTheme` / `setThemeDefinition` / `resetTheme` / `reset` / `applyOverride` restore. Semantic roles (`success` / `warning` / `info` and their `on*` variants) are not on Flutter's `ColorScheme`, so the fallback returns `null` for those — bundles must declare them explicitly.
- `box` (and the shared `BoxDecorationResolver`) — `decoration: {color: ...}` is no longer silently dropped when neither top-level `color` nor `backgroundColor` is supplied. The factory previously injected `color: null` into the flat property bag, and the resolver's flat-vs-nested override pass treated the `containsKey('color')` hit as an explicit erasure of the nested value. Now: (a) the factory only overlays `color` when the merged top-level value is non-null, and (b) the resolver ignores null entries during the override pass — they cannot shadow nested fields. Same null-tolerant treatment applies to `gradient` / `image` / `border` / `borderRadius` / `boxShadow` / `shape` / `backdropBlur`. Surface-toned boxes (e.g. `decoration: {color: "surfaceContainerHigh"}`) finally render against the M3 surface tonal scale rather than transparent.

## [0.4.4] - 2026-05-02 - M3 + Responsive consumption layer (bug fix)

0.3.0 announced "Material 3 + Responsive" but the runtime side was
never actually wired up. 0.4.4 delivers the consumption surface so
the previously advertised features finally work.

### Fixed
- M3 token shorthand on `text.variant`, `box.padding`, `card.shape`,
  `card.elevation`, `button.elevation`, `icon.size` / `sizeToken` —
  resolves through the corresponding `theme.<domain>.<token>`.
- `FormFactorScope` auto-wrap on the runtime root, so
  `AppSpacing.of(context)` / `AppTypography.of` / `AppIconSizes.of` /
  `AppDensity.of` actually track the form factor.
- Per-form-factor property override map (`{compact, medium, expanded,
  large, extraLarge, embedded, default}`) resolves on every property,
  per spec § 14.2.
- Linux: `event_listen_cb` / `event_cancel_cb` return type aligned
  with `FlMethodErrorResponse*` so the plugin compiles against the
  current `flutter_linux.h`.

### Notes
- Bumps `flutter_mcp_ui_core` to `^0.3.2` for the matching schema
  additions.

## [0.4.3] - 2026-05-01 - errorBoundary / errorRecovery onError spec violation fix

### Fixed
- `errorBoundary` (spec §2.13.11) — onError child context was registering `error` (string) instead of the canonical `event` variable. Now registers `event: {error, stack}` so `{{event.error}}` and `{{event.stack}}` resolve as the spec specifies.
- `errorRecovery` (spec §2.13.12) — same variable-name violation; now registers `event: {error, stack}`. Stack trace is captured (was previously lost).
- `errorBoundary` was re-firing `onError` on every rebuild while the boundary remained in the error state. The action now dispatches exactly once per captured exception (in the post-frame callback that flips `_hasError`).

## [0.4.2] - 2026-05-01 - Tool response spec violation fix (§3.10 + §4.4.2)

### Fixed
- `§3.10` auto-merge — `ToolActionExecutor` now calls `stateManager.mergeState(response)` when the tool response is a Map and `bindResult` is not specified, instead of leaving fold to host code. Top-level keys of the response land directly on page state.
- `§4.4.2` onSuccess/onError variable — child context now exposes the canonical `event` variable. `{{event.<key>}}` resolves to the response body inside `onSuccess`; inside `onError`, `event` is `{code, message, details}` per spec. Previously the runtime registered `response` / `error` (string), so the spec patterns silently failed.

### Migration
- DSL written against the previous (non-spec) `{{response.<key>}}` / `{{error.message}}` shapes must move to `{{event.<key>}}` to keep working.

## [0.4.1] - 2026-04-30 - Template auto-registration + theme system fixes + spec alignment

### Fixed
- `RuntimeEngine` now reads the `templates` block from the application / page definition during `initialize` and registers each entry into the `TemplateRegistry` (application scope for application roots, screen scope for standalone pages). Previously the block was silently ignored, so any `{ "type": "use", "template": "<name>" }` reference in the DSL failed to resolve and the widget went unrendered.
- `ThemeManager.flutterThemeMode` now honours `setHostBrightness` for `mode: 'system'` resolution: when the embedder injects a brightness override, it returns `ThemeMode.light` / `ThemeMode.dark` accordingly instead of always emitting `ThemeMode.system` (which Flutter resolves against OS brightness only). AppPlayer-class hosts are "the system" for embedded bundles, so launcher light/dark toggles now propagate into nested `MaterialApp` instances.
- `ThemeManager.toFlutterTheme(isDark: true)` no longer falls back to the active (light) `_definition` when the bundle declares no `dark` variant — it now returns `ThemeDefinition.defaultDark()` so the M3 default dark scheme is used. Previously bundles with an empty theme block could only render light, regardless of host brightness.
- **Template / `itemTemplate` instance state binding across close → reopen cycles.** The singleton `WidgetCache` was retaining widget instances whose event-handler closures captured the prior session's destroyed `RenderContext` (`StateManager`, `ActionHandler`). After a host-driven close → reopen, the rebuilt UI tree showed cached widgets whose `onTap` mutations targeted the dead engine, so visible state never updated even though buttons appeared responsive. Fix has three parts working together:
  - `Renderer._hasEventHandlers` now recurses through `child` / `children`, so an ancestor container holding event-bound descendants is also flagged non-cacheable. Previously a `linear` / `box` wrapping an `onTap` button could be cached even though its subtree's closures captured a stale context.
  - `'use'` is added to `nonCacheableTypes`. Each `use` site is an instance — its expansion MUST be a fresh widget subtree, not a shared cached widget across invocations or sessions.
  - `MCPUIRuntime.destroy()` now calls `WidgetCache.instance.clear()` to drop all cached entries from the dying session, so the next session starts with a clean cache and cannot inherit closures bound to a destroyed engine.
  - The same fix covers the `list.itemTemplate` (spec §9.6.1) instantiation path, since per-item expansions also produce fresh subtrees and the recursive event-handler check now catches buttons nested anywhere in the row template.

### Changed (breaking — pre-launch spec alignment)
- `ExtendedTemplateDefinition` widget tree wrapper field renamed `body` → `content` to align with MCP UI DSL 1.3 §9.2.2 (the canonical key for the template's widget tree). The use-site invocation key (`params:` on the `use` widget) is unchanged.
- `TemplateRegistry.isTemplateReference` now accepts only the canonical `type: "use"`. Legacy aliases (`type: "template"` / `type: "useTemplate"`) are removed in line with the spec's no-alias-accretion policy. Bundles using the legacy types must migrate to `type: "use"`.

## [0.4.0] - 2026-04-29 - Render inspector hook

- New `MCPUIRuntime.withInspector(...)` for editor tooling — pairs each rendered widget with its source JSON node. Standard constructor unchanged; no overhead when no inspector is supplied.

## [0.3.0] - 2026-04-28 - MCP UI DSL 1.3 (Material 3 + Responsive)

### Changed (breaking)
- **`ThemeManager` rewritten** on top of strongly-typed `ThemeDefinition` from `flutter_mcp_ui_core` — drops the 1.2-era 11-slot raw map and parallel default scheme.
- Theme bindings use the new path scheme (`theme.color.<slot>`, `theme.typography.<role>`, `theme.spacing.<token>`, `theme.shape.<family>`, `theme.elevation.<level>.shadow`, `theme.motion.duration.<key>`). Legacy `theme.colorScheme.*`, `theme.borderRadius.*`, `theme.spacing.medium`, `theme.elevation.small` are removed.
- `widget_factory` semantic color slots aligned to M3 28-role + semantic family (no `background` / `divider`).
- DSL version constant now sourced from `flutter_mcp_ui_core` `MCPUIDSLVersion` (runtime's own `DSLVersion` enum removed).
- License changed from Apache-2.0 to MIT.

### Added
- **`McpUiThemeBuilder`** — converts `ThemeDefinition` into Flutter `ThemeData` (`ColorScheme`, `TextTheme`, `VisualDensity`, `CardThemeData`, `DialogThemeData`).
- HCT-seed-derived default theme (`SeedPalette.lightFromSeed` / `darkFromSeed`).
- **Page-level theme override** — `applyOverride(Map)` deep-merges 14-domain JSON, returns restore callback (spec §5.7).
- **Responsive form factor scaffold** — `FormFactor` enum (compact / medium / expanded / large / embedded), `FormFactorScope`, `ViewModeResolver` priority chain.
- Four responsive token sets with `.of(context)` accessors — `AppSpacing`, `AppIconSizes`, `AppTypography`, `AppDensity`.
- **Auto-adaptive navigation** — drawer swaps to modal drawer (compact) / NavigationRail (medium) / permanent drawer (expanded+).
- New dependency: `mcp_bundle ^0.3.0`.

## 0.2.5

### Bug Fixes
- Fixed resource subscription cleanup on runtime destroy to properly unsubscribe from all active resources

## 0.2.4

## 0.2.3

### Documentation
- Added important build instructions for dynamic icons
- Documented the need for `--no-tree-shake-icons` flag when building apps with dynamic icons

## 0.2.2

### Bug Fixes
- Fixed navigation state persistence to properly save and restore tab/navigation positions
- Added SharedPreferences support to CacheManager for actual disk persistence
- Fixed setState during build error in ApplicationShell navigation initialization

## 0.2.1

### Bug Fixes
- Fixed state initialization issue where page states were not properly loaded
- Unified state management by removing duplicate StateService and using StateManager directly
- Fixed page state initialization in routing system

## 0.2.0

### Refactoring
- Major internal refactoring for improved maintainability
- Enhanced code organization and structure
- Improved type safety and validation
- Better separation of concerns

## 0.1.0

### Initial Release

- Comprehensive runtime for building dynamic, reactive UIs through JSON specifications
- Support for 77+ Flutter widgets across 9 categories
- Built-in state management with automatic UI updates
- Expression binding system with support for nested paths and transforms
- Action system (state, tool, batch, conditional, navigation)
- Multiple instance support for different MCP servers
- Tool executor injection for external API integration
- Custom widget registration support
- Custom transform registration
- Theme management with light/dark mode support
- Navigation and routing system
- Dialog and notification services
- Background service management
- Lifecycle management
- Service registry pattern
- Based on MCP UI DSL v1.0 specification