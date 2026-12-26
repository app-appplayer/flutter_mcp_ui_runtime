/// The parts a host supplies (MCP UI DSL 06 §6.6).
///
/// The runtime processes documents and draws them. An action a document
/// fires is a call to the host, made through the types here. The runtime
/// does not weigh a call before making it, opens no window and carries no
/// words of its own: limiting, asking the person, asking the platform and
/// refusing all happen inside the host's part.
///
/// Every part is optional. A call no part takes performs nothing and fails
/// with `UNSUPPORTED` through the action's `onError`; the failure is also
/// handed to [FailureSink].
library host_parts;

import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show PermissionsConfig;

/// Error codes a part answers with (08 §8.2.5).
abstract final class HostErrorCodes {
  static const String unsupported = 'UNSUPPORTED';
  static const String permissionDenied = 'PERMISSION_DENIED';
  static const String cancelled = 'CANCELED';

  /// What asked is not waiting any more: its page, view or runtime ended, or
  /// a `cancel` named it (04 §4.15). No callback of the document runs.
  static const String withdrawn = 'CANCELLED';
  static const String notFound = 'NOT_FOUND';
  static const String timeout = 'TIMEOUT';
  static const String network = 'NETWORK_ERROR';
  static const String invalidParams = 'INVALID_PARAMS';

  /// The host tried and the operation failed for a reason no other code
  /// names (08 §8.2.5).
  static const String failed = 'FAILED';
}

/// What a part throws instead of returning a result. The runtime puts
/// [code] and [message] into the action's error unchanged.
class HostError implements Exception {
  const HostError(this.code, this.message, {this.details});

  /// The part cannot do this at all.
  const HostError.unsupported(String message)
      : this(HostErrorCodes.unsupported, message);

  /// The host refused it.
  const HostError.denied(String message)
      : this(HostErrorCodes.permissionDenied, message);

  /// What asked for it is not waiting any more.
  const HostError.withdrawn(String action)
      : this(HostErrorCodes.withdrawn,
            '"$action" is not waited for any more');

  final String code;
  final String message;
  final Map<String, Object?>? details;

  /// Whether what asked was gone before the host was reached.
  bool get isWithdrawn => code == HostErrorCodes.withdrawn;

  /// Whether the host declined the call — refused it, cannot do it, or the
  /// person said no — as against trying and failing. A declined call is not
  /// retried.
  bool get isRefusal =>
      code == HostErrorCodes.permissionDenied ||
      code == HostErrorCodes.unsupported ||
      code == HostErrorCodes.cancelled;

  @override
  String toString() => 'HostError($code): $message';
}

/// What a call reaches.
class HostTarget {
  const HostTarget({
    this.path,
    this.uri,
    this.command,
    this.arguments = const [],
    this.key,
    this.contentBytes,
  });

  static const HostTarget none = HostTarget();

  /// Resolved file or directory path.
  final String? path;

  /// Resolved address.
  final Uri? uri;

  /// Executable, with [arguments].
  final String? command;
  final List<String> arguments;

  /// Storage key, or the item a device fact or clipboard call names.
  final String? key;

  /// Size of the content a write carries, after its encoding is applied.
  final int? contentBytes;

  /// What a decision about this target alone names it by (08 §8.4.5): the
  /// path, the host of the address, or the executable. Null where a decision
  /// is about the category.
  String? get decisionScope => path ?? uri?.host ?? command;
}

/// The declaration in effect where something happened, and where that was.
class PermissionScope {
  const PermissionScope({
    this.serverId,
    this.page,
    this.declaration,
    this.enclosing = const [],
    this.embedder,
    this.origin,
    this.dslVersion,
  });

  static const PermissionScope none = PermissionScope();

  /// The DSL version the document declares, resolved (spec 01 §1.7.1): the
  /// page's where it declares one, else the application's. Null where the
  /// runtime holds no document. A host that behaves differently from one
  /// version on decides by it.
  final String? dslVersion;

  /// Server identity of the scope; null where the host named none.
  final String? serverId;

  /// Route of the page.
  final String? page;

  /// The `permissions` declaration in effect on the page: the page's
  /// categories laid over the application's. Null where neither declares.
  /// In an embedded scope it is the embedded document's own.
  final PermissionsConfig? declaration;

  /// For an embedded scope, the declaration in effect in each scope above
  /// it, outermost first. Empty at the top.
  final List<PermissionsConfig?> enclosing;

  /// The scope an embedded one is embedded in; null at the top. What the
  /// embedded scope may have is bounded by what this one holds (08 §8.8.2),
  /// whether it is of another [origin] or of the same one with a declaration
  /// of its own.
  final PermissionScope? embedder;

  /// The origin an embedded scope runs against, as the document named it;
  /// null for the application's own tree.
  final Map<String, Object?>? origin;

  /// Whether the scope is another origin's than the application's.
  bool get isEmbedded => origin != null;

  /// Whose decisions answer in this scope (08 §8.8.1): the server's, and in
  /// an embedded scope the origin's, told apart from every other origin and
  /// from the application that embeds it.
  String? get identity {
    final origin = this.origin;
    if (origin == null) return serverId;
    final connection = origin['connection'];
    return '${serverId ?? ''}|origin:'
        '${connection is String ? connection : jsonEncode(origin)}';
  }
}

/// What a permission part says of a document's own protected state (07
/// §7.4.1). A permission part that holds a trust level implements it; with
/// none that does, a write to such a path fails with `UNSUPPORTED`.
abstract interface class ProtectedStatePort {
  /// Whether the document of [scope] may change a path its application
  /// lists under `protectedPaths`.
  bool admitsProtectedState(PermissionScope scope);
}

/// One call from a document to the host.
class HostRequest {
  HostRequest({
    required this.action,
    this.permission,
    this.target = HostTarget.none,
    this.params = const {},
    this.scope = PermissionScope.none,
    this.userInitiated = false,
    this.context,
    Object? call,
    bool Function()? awaited,
  })  : call = call ?? Object(),
        _awaited = awaited;

  /// Identity of the document's action this request belongs to. The runtime
  /// may make several calls for one action (a stat, then a read); they carry
  /// the same value, so a host that asks the person asks once.
  final Object call;

  /// Canonical action or channel type: `client.readFile`, `client.websocket`,
  /// `openUrl`, `page.open`.
  final String action;

  /// Permission category the action falls under (08 §8.4.1); null for none.
  final String? permission;

  final HostTarget target;

  /// The action's resolved parameters, as the document wrote them.
  final Map<String, Object?> params;

  final PermissionScope scope;

  /// True when the chain of actions this call belongs to began with a
  /// person's act on a control. A chain a lifecycle hook, a timer or a
  /// channel message began is false through every callback it runs.
  final bool userInitiated;

  /// Where on screen the action came from. It may be unmounted by the time a
  /// part uses it; a part checks `context.mounted`.
  final BuildContext? context;

  final bool Function()? _awaited;

  /// Whether what asked still waits for the answer. False once its page, view
  /// or runtime ended, or a `cancel` ended the action. A host that asks the
  /// person reads it when they have answered, and before it shows a question
  /// that had to wait: an answer given too late is kept as a decision, and
  /// nothing is performed under it (04 §4.15).
  bool get isAwaited => _awaited?.call() ?? true;

  /// Throws [HostError.withdrawn] where nothing waits for the answer.
  void requireAwaited() {
    if (!isAwaited) throw HostError.withdrawn(action);
  }

  String? get serverId => scope.serverId;
  String? get page => scope.page;
  PermissionsConfig? get declaration => scope.declaration;
  List<PermissionsConfig?> get enclosing => scope.enclosing;

  HostRequest copyWith({
    String? action,
    String? permission,
    HostTarget? target,
    Map<String, Object?>? params,
  }) =>
      HostRequest(
        action: action ?? this.action,
        permission: permission ?? this.permission,
        target: target ?? this.target,
        params: params ?? this.params,
        scope: scope,
        userInitiated: userInitiated,
        context: context,
        call: call,
        awaited: _awaited,
      );
}

/// A stream the host started and the runtime ends.
class HostStream<T> {
  const HostStream(this.events, this._close, {this.ready});

  final Stream<T> events;
  final Future<void> Function() _close;

  /// Completes once the stream is delivering; null when it is from the start.
  final Future<void>? ready;

  /// Ends the stream. As for [HostSocket.close], it does not wait without
  /// end for the other side.
  Future<void> close() => _close();
}

// ---------------------------------------------------------------------------
// Files
// ---------------------------------------------------------------------------

class FileStat {
  const FileStat({
    required this.exists,
    this.isDirectory = false,
    this.size,
    this.modified,
    this.resolvedPath,
  });

  final bool exists;
  final bool isDirectory;
  final int? size;
  final DateTime? modified;

  /// The path with its links followed, where the host can say. The runtime
  /// uses it to keep a workspace or temp resource inside its directory.
  final String? resolvedPath;
}

class FileEntry {
  const FileEntry({
    required this.name,
    required this.path,
    this.isDirectory = false,
    this.size,
    this.modified,
  });

  final String name;
  final String path;
  final bool isDirectory;
  final int? size;
  final DateTime? modified;
}

class PickedFile {
  const PickedFile({
    required this.name,
    this.path,
    this.size,
    this.bytes,
    this.mimeType,
  });

  final String name;

  /// Null where the platform hands out no path (a browser).
  final String? path;
  final int? size;

  /// The content, where the platform hands it out with the choice.
  final Uint8List? bytes;
  final String? mimeType;
}

/// Files dropped onto a `fileInput` (02 §2.6.24). The person's drop is the
/// consent, as their choice in a picker is.
abstract interface class FileDropPort {
  /// [child] as a place files can be dropped on. [onDrop] takes them with
  /// their bytes; the runtime applies what the document declares.
  Widget target(
    BuildContext context, {
    required Widget child,
    required void Function(List<PickedFile> files) onDrop,
  });
}

/// The crop step of a `fileInput` with `crop: true` (02 §2.6.24).
abstract interface class ImageCropPort {
  /// The cropped [image]; null where the person closed the step, which
  /// leaves the image out. [aspectRatio] is width over height.
  Future<PickedFile?> crop(HostRequest request, PickedFile image,
      {double? aspectRatio});
}

/// Holds the screen in the orientation a page asks for (14 §14.4.2).
abstract interface class OrientationLockPort {
  /// [orientation] is `portrait`, `landscape`, or `any` for no lock.
  Future<void> lock(String orientation);
}

class FilePickOptions {
  const FilePickOptions({
    this.multiple = false,
    this.directory = false,
    this.extensions,
    this.title,
    this.defaultPath,
    this.withBytes = false,
  });

  final bool multiple;

  /// Choose a directory instead of files.
  final bool directory;

  /// The extensions to offer, without a dot. Null offers every file.
  final List<String>? extensions;

  /// A title the document supplied for the picker.
  final String? title;

  /// Where the document asks the picker to open.
  final String? defaultPath;
  final bool withBytes;
}

/// Where the person chose to save, and whether it is saved there already.
class SaveLocation {
  /// A place the runtime writes to, through [FilePort.write].
  const SaveLocation(String this.path)
      : isWritten = false,
        name = null;

  /// The chooser saved the file itself: on a phone and in a browser choosing
  /// and saving are one act. [path] is null where the platform names none.
  const SaveLocation.written({this.path, this.name}) : isWritten = true;

  final String? path;

  /// The name it was saved under, where the platform names no path.
  final String? name;
  final bool isWritten;
}

class FileChange {
  const FileChange({required this.type, required this.path, this.isDirectory});

  /// `create`, `modify`, `delete` or `move`.
  final String type;
  final String path;
  final bool? isDirectory;
}

/// File bytes and the platform's file choosers. The runtime applies
/// encodings and ranges; a part deals in bytes.
abstract class FilePort {
  Future<FileStat> stat(HostRequest request);

  /// Bytes of the file at `request.target.path`. [offset] and [length]
  /// select a range.
  Future<Uint8List> read(HostRequest request, {int offset = 0, int? length});

  /// Writes [bytes] to `request.target.path`, creating missing parent
  /// directories when [createDirectory] is set.
  Future<void> write(HostRequest request, Uint8List bytes,
      {bool append = false, bool createDirectory = true});

  Future<List<FileEntry>> list(HostRequest request, {bool recursive = false});

  /// Lets the person choose. Empty when they chose nothing.
  Future<List<PickedFile>> pick(HostRequest request, FilePickOptions options);

  /// Lets the person choose where to save [bytes]. A part whose chooser only
  /// names a place answers `SaveLocation(path)`, and the runtime writes
  /// there; one whose chooser saves them answers `SaveLocation.written()`.
  /// Null when they chose nothing.
  Future<SaveLocation?> pickSaveLocation(HostRequest request, Uint8List bytes,
      {String? suggestedName, List<String>? extensions, String? title});

  /// Starts watching `request.target.path`; `request.action` is
  /// `client.watchFile` or `client.watchDirectory`.
  Future<HostStream<FileChange>> watch(HostRequest request,
      {bool recursive = false});
}

// ---------------------------------------------------------------------------
// Network
// ---------------------------------------------------------------------------

class HttpExchange {
  const HttpExchange({
    required this.method,
    this.headers = const {},
    this.body,
    this.timeout,
    this.followRedirects = true,
  });

  final String method;
  final Map<String, String> headers;
  final Uint8List? body;
  final Duration? timeout;
  final bool followRedirects;
}

class HttpAnswer {
  const HttpAnswer({
    required this.status,
    this.statusText,
    this.headers = const {},
    required this.body,
    this.finalUri,
  });

  final int status;
  final String? statusText;
  final Map<String, String> headers;
  final Uint8List body;

  /// The address that answered, after the redirects that were followed: the
  /// declaration is held to it (07 §7.3.3), so a part names the last address
  /// and not the one it was asked for.
  final Uri? finalUri;
}

/// One HTTP exchange with `request.target.uri`. A part that does not follow
/// redirects returns the 3xx answer as it is.
abstract class HttpPort {
  Future<HttpAnswer> send(HostRequest request, HttpExchange exchange);
}

/// One open socket.
abstract class HostSocket {
  /// Text (`String`) and binary (`List<int>`) messages. The stream ends when
  /// the socket closes.
  Stream<Object?> get messages;

  void add(Object? message);

  /// Closes the socket. It completes when the socket is closed, and does not
  /// wait without end for a peer that does not answer: the runtime opens the
  /// next connection after it, or after five seconds.
  Future<void> close([int? code, String? reason]);

  /// Why the socket closed, once it has.
  int? get closeCode;
  String? get closeReason;
}

/// Opens one socket to `request.target.uri`. Reconnection is the runtime's.
abstract class SocketPort {
  Future<HostSocket> open(HostRequest request,
      {List<String>? protocols, Map<String, String>? headers});
}

/// Opens an address outside the runtime (`openUrl`).
abstract class LinkPort {
  Future<void> open(HostRequest request, {String target = 'new'});
}

/// A resource and the server it is on.
class ResourceAddress {
  const ResourceAddress(this.uri, {this.serverId, this.origin});

  final String uri;

  /// The server the document came from, as the host named it.
  final String? serverId;

  /// The origin an embedded definition is served by (06 §6.11); null in
  /// the document's own tree.
  final Map<String, Object?>? origin;

  /// The server this resource is on.
  ResourceServer get server => ResourceServer(serverId: serverId, origin: origin);

  /// Equal for the same resource on the same server.
  String get key => '${serverId ?? ''}|${origin == null ? '' : jsonEncode(origin)}|$uri';

  @override
  bool operator ==(Object other) =>
      other is ResourceAddress && other.key == key;

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() => 'ResourceAddress($key)';
}

/// A server resources are read from: the one the document came from, or
/// the one an embedded definition is served by. A host names its
/// connections with it the way it reads them from a [ResourceAddress].
class ResourceServer {
  const ResourceServer({this.serverId, this.origin});

  /// The server the document came from, as the host named it.
  final String? serverId;

  /// The origin an embedded definition is served by (06 §6.11); null for
  /// the document's own server.
  final Map<String, Object?>? origin;

  String get _key => '${serverId ?? ''}|${origin == null ? '' : jsonEncode(origin)}';

  @override
  bool operator ==(Object other) =>
      other is ResourceServer && other._key == _key;

  @override
  int get hashCode => _key.hashCode;

  @override
  String toString() => 'ResourceServer($_key)';
}

/// A change of a resource the server announced.
class ResourceChange {
  /// The server said the resource changed and sent nothing with it.
  const ResourceChange(this.address)
      : content = null,
        hasContent = false;

  /// The server sent the new [content] with the change.
  const ResourceChange.withContent(this.address, this.content)
      : hasContent = true;

  final ResourceAddress address;
  final Object? content;
  final bool hasContent;
}

/// The MCP resources a document declares (03 §3.5.6). The runtime decides
/// when a resource is read and how long it is subscribed; the host carries
/// each out against its server, by whichever MCP mechanism that server
/// speaks. With no ResourcePort a declared resource is `failed` with
/// `UNSUPPORTED`.
abstract class ResourcePort {
  /// The content of the resource: the value its JSON text holds, the text
  /// where it does not parse as JSON, `{blob, mimeType}` for binary. A
  /// failure is a [HostError]; text the server names JSON that does not
  /// parse is one (spec 04 §4.5).
  Future<Object?> read(ResourceAddress resource);

  /// Has the server report the changes of the resource on [changes].
  Future<void> subscribe(ResourceAddress resource);

  /// Has the server stop reporting the changes of the resource.
  Future<void> unsubscribe(ResourceAddress resource);

  /// Each change a server announces for a subscribed resource.
  Stream<ResourceChange> get changes;

  /// A subscribed resource whose subscription is no longer carried: the
  /// connection to its server dropped, or the stream that carried it ended.
  /// The runtime keeps the value and shows the resource as not subscribed
  /// (03 §3.5.6) until a change arrives for it or [restored] fires.
  Stream<ResourceAddress> get lost;

  /// The server a connection is restored to: the runtime reads the declared
  /// resources of that server again and subscribes to them again. Resources
  /// of other servers are left as they are.
  Stream<ResourceServer> get restored;
}

/// Bytes of something the runtime draws. With no FetchPort the runtime loads
/// it itself. With one, a thrown [HostError] is final: the runtime does not
/// load directly what the host refused.
abstract class FetchPort {
  Future<Uint8List> fetch(Uri address, {String? serverId});
}

class ConnectivityState {
  const ConnectivityState(
      {required this.online, this.slow = false, this.networkType});

  static const ConnectivityState unknown = ConnectivityState(online: true);

  final bool online;

  /// Whether it is online over a connection too poor to rely on.
  final bool slow;

  /// `wifi`, `cellular`, `ethernet`, `vpn`, `none`; null when unknown.
  final String? networkType;
}

/// Whether the device has a network, and of what kind (15 §15.1).
abstract class ConnectivityPort {
  ValueListenable<ConnectivityState> get state;
}

// ---------------------------------------------------------------------------
// Device
// ---------------------------------------------------------------------------

abstract class ClipboardPort {
  Future<String?> read(HostRequest request);
  Future<void> write(HostRequest request, String text);
}

/// Facts about the device and its processes.
abstract class DeviceFactsPort {
  /// The items of `client.getSystemInfo`; all the part hands out when
  /// [items] is null.
  Future<Map<String, Object?>> info(HostRequest request, List<String>? items);

  /// A fact for a `client.*` binding, read while a frame is built. Null
  /// when unknown or when the host does not hand the item out under
  /// [scope]'s declaration.
  ///
  /// `workingDirectory` and `tempDirectory` are also the roots of
  /// `client://workspace` and `client://temp` (08 §8.3.2); a host that
  /// answers null for one has no such root.
  Object? fact(String name, PermissionScope scope);

  /// Notifies when a [fact] may have changed.
  Listenable? get changes;

  /// Metrics for `client.systemMonitor`.
  Future<HostStream<Map<String, Object?>>> monitor(
      HostRequest request, List<String> metrics, Duration interval);
}

class ProcessAnswer {
  const ProcessAnswer({
    required this.exitCode,
    this.stdout = '',
    this.stderr = '',
    this.timedOut = false,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
  final bool timedOut;
}

/// Runs `request.target.command` with its arguments.
abstract class ProcessPort {
  Future<ProcessAnswer> run(HostRequest request,
      {String? workingDirectory,
      Map<String, String>? environment,
      Duration? timeout});
}

/// Keeps values for `client.storage` and for definitions the runtime caches.
/// The key is `request.target.key`.
abstract class StoragePort {
  Future<bool> contains(HostRequest request);
  Future<Object?> get(HostRequest request);
  Future<void> set(HostRequest request, Object? value);
  Future<void> remove(HostRequest request);
}

// ---------------------------------------------------------------------------
// The person
// ---------------------------------------------------------------------------

/// Permission state as the host holds it. The runtime reads it for
/// `{{permissions.<name>.status}}` and passes the document's requests on.
abstract class PermissionPort {
  /// The status word of [permission] (08 §8.4.5). Synchronous: it is read
  /// while a frame is built.
  String statusOf(String permission, PermissionScope scope);

  /// Notifies when any status may have changed.
  Listenable get changes;

  /// Each permission as it is revoked (08 §8.7), whoever revoked it — the
  /// document's `permission` action, the host's own settings, another
  /// runtime of the same server. The runtime stops the channels that run
  /// under it. A host whose permissions are never revoked returns an empty
  /// stream.
  Stream<PermissionRevoked> get revocations;

  /// A `permission` revoke action (08 §8.7).
  Future<void> revoke(HostRequest request, List<String> permissions);

  /// A `permissionPrompt` asking for [permissions]. Completes when the host
  /// has finished asking; the result is read through [statusOf].
  Future<void> request(HostRequest request, List<String> permissions);

  /// A page opened. [request] carries its declaration in effect and the
  /// surface; `request.action` is `page.open`. A host applying the standard
  /// policy asks here for what the declaration marks `upfront` (08 §8.4.4).
  void pageOpened(HostRequest request);
}

/// A permission that was revoked, or whose grant was forgotten, and the
/// server that was for: what runs under it ends either way.
class PermissionRevoked {
  const PermissionRevoked(this.permission,
      {this.serverId, this.scope, this.forUnnamed = true});

  /// The canonical name of the category (`file.read`).
  final String permission;

  /// The MCP server identity the revocation stands for; null for a host
  /// that names none.
  final String? serverId;

  /// The one target it was revoked for — a path, a host — as a decision
  /// names it; null where the category was revoked whole.
  final String? scope;

  /// Whether it also stands for a runtime that names no server.
  final bool forUnnamed;
}

/// Asks the person to confirm an action (04 §4.12).
abstract class ConfirmPort {
  /// [message] is the document's `confirmMessage`; null where the document
  /// asked for confirmation without words of its own.
  Future<bool> confirm(HostRequest request, {String? message});
}

class HostFailure {
  const HostFailure({
    required this.message,
    this.code,
    this.action,
    this.scope = PermissionScope.none,
    this.handledByDocument = false,
    this.error,
    this.stackTrace,
  });

  final String message;
  final String? code;

  /// The action or widget type that failed.
  final String? action;
  final PermissionScope scope;

  /// Whether the document declared an `onError` or a fallback for it.
  final bool handledByDocument;
  final Object? error;
  final StackTrace? stackTrace;
}

/// Receives every failure, whether or not the document handled it. A host
/// ignores it or acts on it; the runtime shows nothing.
abstract class FailureSink {
  void report(HostFailure failure);
}

/// How `voiceInput` is to be captured (02 §2.6.29).
class SpeechOptions {
  const SpeechOptions({
    this.language,
    this.continuous = false,
    this.interimResults = false,
  });

  /// BCP 47 tag; null for the host's locale.
  final String? language;

  /// Whether to go on listening after a pause.
  final bool continuous;

  /// Whether partial transcripts are wanted.
  final bool interimResults;
}

/// What a running capture tells: words, the input level, or both.
class SpeechUpdate {
  const SpeechUpdate({this.text, this.isFinal = false, this.level});

  /// The transcript so far; null where only the level changed.
  final String? text;

  /// Whether [text] will not change any more.
  final bool isFinal;

  /// The input level, from 0 to 1; null where the host does not measure it.
  final double? level;
}

/// Speech from the microphone for `voiceInput`.
///
/// The grant is the host's to ask for, the operating system's among it. For a
/// document that declares 1.5 the request is under `system.microphone`.
abstract class SpeechPort {
  /// Starts a capture and completes once it runs, after any grant it needs;
  /// a refusal is a [HostError]. An error on the stream ends the capture,
  /// as the end of the stream does. Closing it stops the microphone, and
  /// completes once what was heard until then is on the stream.
  Future<HostStream<SpeechUpdate>> listen(
      HostRequest request, SpeechOptions options);
}

/// Words the document did not supply (12 §12.11).
abstract class WordsPort {
  /// The string for [key] in [locale]; null where the host has none.
  String? word(String key, Locale locale);
}

/// Takes a client action whole. Returns the result the action answers with,
/// or null to leave the action to the primitive parts.
typedef ClientActionTaker = Future<Map<String, Object?>?> Function(
    HostRequest request);

/// Takes a channel whole. Returns the stream whose events are the channel's
/// payloads, or null to leave the channel to the primitive parts. The type
/// may be one the DSL does not define.
typedef ClientChannelTaker = Future<HostStream<Object?>?> Function(
    HostRequest request);
