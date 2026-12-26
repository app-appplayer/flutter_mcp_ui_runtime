/// Client resource resolver for MCP UI DSL v1.1
///
/// Resolves client:// URIs to local resources.
library client_resource_resolver;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' show DslRule;
import 'package:path/path.dart' as p;

import '../core/constants/client_action_types.dart';
import '../core/client_resource_manager.dart' show ResourceLifecycleState;
import '../host/document_scope.dart';
import '../host/host_gate.dart';
import '../host/host_parts.dart';
import '../utils/path_validator.dart';

// ---------------------------------------------------------------------------
// Custom resource provider registry
// ---------------------------------------------------------------------------

/// Handler function signature for custom resource providers.
///
/// Receives the path component after `client://<scheme>/` and should return
/// a [ResourceResult]. May also receive a config map from the provider declaration.
typedef CustomResourceHandler = Future<ResourceResult> Function(
  String path,
  Map<String, dynamic>? config,
);

/// A registered custom resource provider
class CustomResourceProvider {
  /// The scheme name (e.g., "database", "api")
  final String scheme;

  /// The handler function
  final CustomResourceHandler handler;

  /// Required permissions for this provider
  final List<String> permissions;

  /// Static configuration for the provider
  final Map<String, dynamic>? config;

  const CustomResourceProvider({
    required this.scheme,
    required this.handler,
    this.permissions = const [],
    this.config,
  });
}

/// Registry for custom client:// resource providers.
///
/// Allows applications to extend the `client://` protocol with custom schemes
/// accessed as `client://<scheme>/path`.
class CustomResourceProviderRegistry {
  final Map<String, CustomResourceProvider> _providers = {};

  /// Register a custom provider for a given scheme.
  ///
  /// After registration, `client://<scheme>/path` URIs will be dispatched
  /// to the provided [handler].
  void register(CustomResourceProvider provider) {
    _providers[provider.scheme] = provider;
  }

  /// Remove a previously registered provider
  void unregister(String scheme) {
    _providers.remove(scheme);
  }

  /// Whether a provider is registered for [scheme]
  bool has(String scheme) => _providers.containsKey(scheme);

  /// Resolve a URI via the registered provider for [scheme]
  Future<ResourceResult> resolve(String scheme, String path) async {
    final provider = _providers[scheme];
    if (provider == null) {
      return ResourceResult.error('No provider registered for scheme: $scheme');
    }
    try {
      return await provider.handler(path, provider.config);
    } catch (e) {
      // A provider is host code. Letting its failure escape turns a resource
      // read into an unhandled exception at whatever call site asked — the
      // caller expects a result envelope either way, and the error result is that envelope.
      return ResourceResult.error(
          'Resource provider "$scheme" failed for "$path": $e');
    }
  }

  /// Return all registered scheme names
  List<String> get registeredSchemes => _providers.keys.toList();
}

// ---------------------------------------------------------------------------
// Binary resource type detection
// ---------------------------------------------------------------------------

/// Content type information derived from a file extension or explicit encoding
class ResourceContentType {
  /// Whether this resource should be treated as binary (base64-encoded)
  final bool isBinary;

  /// MIME type string (e.g., "image/png", "application/pdf")
  final String mimeType;

  const ResourceContentType({required this.isBinary, required this.mimeType});

  /// Derive content type from a file extension
  static ResourceContentType fromExtension(String ext) {
    switch (ext.toLowerCase()) {
      // Text types
      case 'txt':
        return const ResourceContentType(
            isBinary: false, mimeType: 'text/plain');
      case 'json':
        return const ResourceContentType(
            isBinary: false, mimeType: 'application/json');
      case 'md':
        return const ResourceContentType(
            isBinary: false, mimeType: 'text/markdown');
      case 'csv':
        return const ResourceContentType(isBinary: false, mimeType: 'text/csv');
      case 'yaml':
      case 'yml':
        return const ResourceContentType(
            isBinary: false, mimeType: 'text/yaml');
      case 'xml':
        return const ResourceContentType(
            isBinary: false, mimeType: 'application/xml');
      case 'html':
      case 'htm':
        return const ResourceContentType(
            isBinary: false, mimeType: 'text/html');
      case 'css':
        return const ResourceContentType(isBinary: false, mimeType: 'text/css');
      case 'js':
        return const ResourceContentType(
            isBinary: false, mimeType: 'application/javascript');
      case 'dart':
        return const ResourceContentType(
            isBinary: false, mimeType: 'text/x-dart');
      // Binary image types
      case 'png':
        return const ResourceContentType(isBinary: true, mimeType: 'image/png');
      case 'jpg':
      case 'jpeg':
        return const ResourceContentType(
            isBinary: true, mimeType: 'image/jpeg');
      case 'gif':
        return const ResourceContentType(isBinary: true, mimeType: 'image/gif');
      case 'webp':
        return const ResourceContentType(
            isBinary: true, mimeType: 'image/webp');
      case 'svg':
        return const ResourceContentType(
            isBinary: false, mimeType: 'image/svg+xml');
      case 'ico':
        return const ResourceContentType(
            isBinary: true, mimeType: 'image/x-icon');
      // Binary document types
      case 'pdf':
        return const ResourceContentType(
            isBinary: true, mimeType: 'application/pdf');
      case 'zip':
        return const ResourceContentType(
            isBinary: true, mimeType: 'application/zip');
      case 'gz':
        return const ResourceContentType(
            isBinary: true, mimeType: 'application/gzip');
      case 'tar':
        return const ResourceContentType(
            isBinary: true, mimeType: 'application/x-tar');
      // Binary audio/video
      case 'mp3':
        return const ResourceContentType(
            isBinary: true, mimeType: 'audio/mpeg');
      case 'mp4':
        return const ResourceContentType(isBinary: true, mimeType: 'video/mp4');
      case 'wav':
        return const ResourceContentType(isBinary: true, mimeType: 'audio/wav');
      default:
        // The MIME type already said `application/octet-stream` while
        // `isBinary` said false, so an unknown extension was read as UTF-8
        // text and handed back under a binary content type — the two halves
        // of the same answer disagreed, and arbitrary bytes decoded as text
        // are corrupt without anything failing.
        return const ResourceContentType(
            isBinary: true, mimeType: 'application/octet-stream');
    }
  }
}

/// Size limit constants for binary resources
class ResourceSizeLimits {
  /// 10 MB for text files and workspace resources
  static const int textMaxBytes = 10 * 1024 * 1024;

  /// 50 MB for binary files
  static const int binaryMaxBytes = 50 * 1024 * 1024;

  /// 100 MB for temp resources
  static const int tempMaxBytes = 100 * 1024 * 1024;

  /// 5 MB per entry for cache resources
  static const int cacheMaxBytes = 5 * 1024 * 1024;
}

/// Resolves client:// resource URIs
class ClientResourceResolver {
  /// [files] and [storage] are the host's parts: every file is read and
  /// written through [files], every cache entry through [storage]. Without
  /// the part a scheme needs, resolving it fails with `UNSUPPORTED`. [scope]
  /// is whose document asks, handed to the host with each call.
  ClientResourceResolver({
    this.files,
    this.storage,
    DocumentScope? scope,
    this.userInitiated = false,
    this.context,
    this.awaited,
  }) : scope = scope ?? DocumentScope.none;

  /// The host's files part; null where the host supplies none.
  FilePort? files;

  /// The host's storage part; null where the host supplies none.
  StoragePort? storage;

  /// Whose document asks.
  DocumentScope scope;

  /// Whether a person's act began the chain this resolver reads for, and
  /// where on screen it came from; handed to the host with each call.
  final bool userInitiated;
  final BuildContext? context;

  /// Whether the read is still waited for ([HostRequest.isAwaited]).
  final bool Function()? awaited;

  /// Current working directory for workspace resources
  String? workingDirectory;

  /// Directory for temp resources; set by the host.
  String? tempDirectory;

  static const String _invalidPath = 'INVALID_PATH';
  static const String _tooLarge = 'TOO_LARGE';

  /// Cache prefix for cache resources
  static const String _cachePrefix = 'mcp_client_cache_';

  /// The storage key holding the list of cache keys written so far.
  static const String _cacheIndexKey = '${_cachePrefix}_index';

  /// Registry for custom resource providers
  final CustomResourceProviderRegistry customProviders =
      CustomResourceProviderRegistry();

  /// Initialize the resolver
  Future<void> init() async {}

  /// Set the working directory for workspace resources
  void setWorkingDirectory(String path) {
    workingDirectory = path;
  }

  /// Resolve a client:// URI to its content
  ///
  /// Supported schemes:
  /// - client://file/path - Read file from filesystem
  /// - client://workspace/path - Read file relative to workspace
  /// - client://temp/name - Read temporary file
  /// - client://cache/key - Read cached data
  /// - client://asset/path - Read bundled app asset
  ///
  /// If [fallback] URI is provided and the primary resolution fails,
  /// the fallback URI will be resolved instead. The [fallbackBehavior]
  /// parameter controls handling when both fail: 'placeholder' (default),
  /// 'hide', or 'error'.
  Future<ResourceResult> resolve(
    String uri, {
    String? fallback,
    String? fallbackBehavior,
  }) async {
    final result = await _resolveInternal(uri);

    if (!result.success && fallback != null && fallback.isNotEmpty) {
      final fallbackResult = await _resolveInternal(fallback);
      if (fallbackResult.success) return fallbackResult;
    }

    return result;
  }

  /// Internal resolution without fallback handling
  Future<ResourceResult> _resolveInternal(String uri) async {
    if (!uri.startsWith('client://')) {
      return ResourceResult.error('Invalid client resource URI: $uri');
    }

    final parsed = ClientResourceSchemes.parse(uri);
    if (parsed == null) {
      // `parse` refuses for exactly two reasons, and they are not the same
      // problem: a malformed URI is the author's typo, a traversal segment is
      // the security rule. Reporting both as "failed to parse" sent
      // an author looking for a syntax error in a URI that had none.
      return ResourceResult.error(
        PathValidator.hasTraversalAttempt(uri)
            ? 'Path traversal not allowed: $uri'
            : 'Failed to parse URI: $uri',
        errorCode: _invalidPath,
      );
    }

    switch (parsed.scheme) {
      case 'file':
        return _reference(() => _resolveFile(parsed.path));
      case 'workspace':
        return _reference(() => _resolveWorkspace(parsed.path));
      case 'temp':
        return _reference(() => _resolveTemp(parsed.path), scratch: true);
      case 'cache':
        return _resolveCache(parsed.path);
      case 'asset':
        return _resolveAsset(parsed.path);
      default:
        // Dispatch to custom providers
        if (customProviders.has(parsed.scheme)) {
          return customProviders.resolve(parsed.scheme, parsed.path);
        }
        return ResourceResult.error('Unknown scheme: ${parsed.scheme}');
    }
  }

  /// Check if a URI is a client resource
  bool isClientResource(String uri) {
    return uri.startsWith('client://');
  }

  // -------------------------------------------------------------------------
  // The host's parts
  // -------------------------------------------------------------------------

  static final Object _callZone = Object();
  static final Object _scratchZone = Object();

  /// Runs the resolving of one reference. Every request it puts to the
  /// host belongs to one call, so the host weighs the reference once and
  /// asks the person once, however many times the file is looked at on the
  /// way. A reference into the temp directory is [scratch].
  Future<ResourceResult> _reference(Future<ResourceResult> Function() body,
          {bool scratch = false}) =>
      runZoned(body, zoneValues: {
        _callZone: Object(),
        _scratchZone: scratch,
      });

  /// The request for a file of the reference being resolved. The temp
  /// directory is the host's scratch area (08 §8.3): what a document keeps
  /// there is under no file category, and the request says so by its
  /// action (`resource.temp.read`, `resource.temp.write`) and by naming no
  /// permission.
  HostRequest _fileRequest(String path, {required bool write, int? bytes}) {
    final scratch = Zone.current[_scratchZone] == true;
    return HostGate.requestOf(HostOperation(
      scratch
          ? (write ? 'resource.temp.write' : 'resource.temp.read')
          : (write ? 'resource.write' : 'resource.read'),
      category: scratch
          ? null
          : (write ? ClientPermissions.fileWrite : ClientPermissions.fileRead),
      target: HostTarget(path: path, contentBytes: bytes),
      params: {'path': path},
      scope: scope,
      userInitiated: userInitiated,
      surface: context,
      call: Zone.current[_callZone],
      awaited: awaited,
    ));
  }

  HostRequest _storageRequest(String key, {required bool write}) =>
      HostGate.requestOf(HostOperation(
        write ? 'resource.write' : 'resource.read',
        target: HostTarget(key: key),
        params: {'key': key},
        scope: scope,
        userInitiated: userInitiated,
        surface: context,
        awaited: awaited,
      ));

  /// What a scheme answers where the host supplies no part for it.
  ResourceResult _noPart(String what) => ResourceResult.error(
      '$what is not available: the host supplies no part for it',
      errorCode: HostErrorCodes.unsupported);

  /// Runs [body] against the host. What the host threw is the result, named
  /// for the scheme it was asked for ([what]).
  Future<ResourceResult> _withHost(String what, String failed,
      Future<ResourceResult> Function() body) async {
    try {
      return await body();
    } on HostError catch (error) {
      return ResourceResult.error('$what: ${error.message}',
          errorCode: error.code);
    } catch (e) {
      return ResourceResult.error('$failed: $e',
          errorCode: DslRule.failureCodes.holds(scope.dslVersion)
              ? HostErrorCodes.failed
              : null);
    }
  }

  /// Whether [resolved] — a path with its links followed — lies under
  /// [root]. The root is followed too where the host can say where it leads:
  /// a root reached through a link would otherwise reject every file in it.
  ///
  /// A look on the way to a write ([bytes] long) is part of the write.
  Future<bool> _contains(FilePort files, String root, String resolved,
      {int? bytes}) async {
    final normalizedRoot = p.normalize(root);
    if (p.equals(normalizedRoot, resolved) ||
        p.isWithin(normalizedRoot, resolved)) {
      return true;
    }
    final rootStat = await files
        .stat(_fileRequest(root, write: bytes != null, bytes: bytes));
    final resolvedRoot = rootStat.resolvedPath;
    if (resolvedRoot == null) return false;
    final followed = p.normalize(resolvedRoot);
    return p.equals(followed, resolved) || p.isWithin(followed, resolved);
  }

  /// Whether writing [path] would land outside [root]: through a link that
  /// stands at the path, or, where nothing is there yet, through one that
  /// leads its directory away.
  Future<bool> _leadsOut(
      FilePort files, String root, String path, int bytes) async {
    final normalizedRoot = p.normalize(root);
    var at = p.normalize(path);
    while (true) {
      final stat =
          await files.stat(_fileRequest(at, write: true, bytes: bytes));
      final resolved = stat.resolvedPath;
      if (resolved != null) {
        return !await _contains(files, root, p.normalize(resolved),
            bytes: bytes);
      }
      if (stat.exists || !p.isWithin(normalizedRoot, at)) return false;
      at = p.dirname(at);
    }
  }

  /// Resolve file:// resource
  Future<ResourceResult> _resolveFile(String path,
      {String? encodingHint}) async {
    final files = this.files;
    if (files == null) return _noPart('File access');

    return _withHost('File access', 'Failed to read file', () async {
      // No traversal check here: `ClientResourceSchemes.parse` applied the
      // same check to the same string before this was called, and refuses the
      // whole URI when it matches.
      final normalizedPath = PathValidator.normalize(path);
      final stat = await files.stat(_fileRequest(normalizedPath, write: false));
      if (!stat.exists) {
        return ResourceResult.error('File not found: $normalizedPath',
            errorCode: HostErrorCodes.notFound);
      }

      // Links are followed to the real path for the read.
      final resolvedPath = stat.resolvedPath ?? normalizedPath;

      final ext = p.extension(resolvedPath).replaceFirst('.', '');
      final contentType = ResourceContentType.fromExtension(ext);
      final isBinary = encodingHint == 'base64' ||
          (encodingHint == null && contentType.isBinary);
      final maxBytes = isBinary
          ? ResourceSizeLimits.binaryMaxBytes
          : ResourceSizeLimits.textMaxBytes;

      final size = stat.size ?? 0;
      if (size > maxBytes) {
        return ResourceResult.error(
          'File exceeds size limit ($size bytes > $maxBytes bytes): $normalizedPath',
          errorCode: _tooLarge,
        );
      }

      final bytes = await files.read(_fileRequest(resolvedPath, write: false));
      if (isBinary) {
        return ResourceResult.success(
          content: base64Encode(bytes),
          path: normalizedPath,
          type: 'file',
          mimeType: contentType.mimeType,
          encoding: 'base64',
        );
      }

      return ResourceResult.success(
        content: utf8.decode(bytes),
        path: normalizedPath,
        type: 'file',
        mimeType: contentType.mimeType,
      );
    });
  }

  /// Resolve workspace:// resource
  Future<ResourceResult> _resolveWorkspace(String relativePath) async {
    final files = this.files;
    if (files == null) return _noPart('Workspace access');

    if (workingDirectory == null) {
      return ResourceResult.error('Working directory not set',
          errorCode: HostErrorCodes.unsupported);
    }

    return _withHost('Workspace access', 'Failed to read workspace file',
        () async {
      // See `_resolveFile`: `parse` already refused any `..` in this string.
      final sanitizedRelative = PathValidator.normalize(relativePath);
      final fullPath = p.join(workingDirectory!, sanitizedRelative);

      // Security: ensure resolved path stays within workspace
      final normalizedPath = p.normalize(fullPath);
      final normalizedWorkspace = p.normalize(workingDirectory!);

      if (!p.equals(normalizedWorkspace, normalizedPath) &&
          !p.isWithin(normalizedWorkspace, normalizedPath)) {
        return ResourceResult.error('Path traversal not allowed',
            errorCode: _invalidPath);
      }

      final stat = await files.stat(_fileRequest(fullPath, write: false));
      if (!stat.exists) {
        return ResourceResult.error('File not found: $relativePath',
            errorCode: HostErrorCodes.notFound);
      }

      // Size limit check: workspace resources capped at 10MB
      final size = stat.size ?? 0;
      if (size > ResourceSizeLimits.textMaxBytes) {
        return ResourceResult.error(
          'Workspace file exceeds size limit '
          '($size bytes > ${ResourceSizeLimits.textMaxBytes} bytes): '
          '$relativePath',
          errorCode: _tooLarge,
        );
      }

      // A link inside the workspace must not lead out of it.
      final resolvedPath = p.normalize(stat.resolvedPath ?? normalizedPath);
      if (!await _contains(files, workingDirectory!, resolvedPath)) {
        return ResourceResult.error(
          'Symlink target escapes workspace directory',
          errorCode: _invalidPath,
        );
      }

      final bytes = await files.read(_fileRequest(resolvedPath, write: false));

      // Binary detection: base64-encode binary files
      final ext = p.extension(fullPath).replaceFirst('.', '');
      final contentType = ResourceContentType.fromExtension(ext);
      if (contentType.isBinary) {
        return ResourceResult.success(
          content: base64Encode(bytes),
          path: fullPath,
          type: 'workspace',
          mimeType: contentType.mimeType,
          encoding: 'base64',
        );
      }

      return ResourceResult.success(
        content: utf8.decode(bytes),
        path: fullPath,
        type: 'workspace',
        mimeType: contentType.mimeType,
      );
    });
  }

  /// Where `client://temp/[name]` lives: under the scratch root, with the
  /// directories the name writes, so two names are two files. The first
  /// segment is marked as the runtime's own among what else is there.
  String _tempPath(String name) =>
      p.join(tempDirectory!, 'mcp_${PathValidator.normalize(name)}');

  /// Resolve temp:// resource
  Future<ResourceResult> _resolveTemp(String name) async {
    final files = this.files;
    if (files == null) return _noPart('Temp access');

    if (tempDirectory == null) {
      return ResourceResult.error('Temp directory not available',
          errorCode: HostErrorCodes.unsupported);
    }

    return _withHost('Temp access', 'Failed to read temp file', () async {
      final fullPath = _tempPath(name);

      final stat = await files.stat(_fileRequest(fullPath, write: false));
      if (!stat.exists) {
        return ResourceResult.error('Temp file not found: $name',
            errorCode: HostErrorCodes.notFound);
      }

      // Size limit check: temp resources capped at 100MB
      final size = stat.size ?? 0;
      if (size > ResourceSizeLimits.tempMaxBytes) {
        return ResourceResult.error(
          'Temp file exceeds size limit '
          '($size bytes > ${ResourceSizeLimits.tempMaxBytes} bytes): '
          '$name',
          errorCode: _tooLarge,
        );
      }

      // A link inside the temp directory must not lead out of it.
      final resolvedPath = p.normalize(stat.resolvedPath ?? fullPath);
      if (!await _contains(files, tempDirectory!, resolvedPath)) {
        return ResourceResult.error(
          'Symlink target escapes temp directory',
          errorCode: _invalidPath,
        );
      }

      final bytes = await files.read(_fileRequest(resolvedPath, write: false));
      return _decoded(bytes, name, path: fullPath, type: 'temp');
    });
  }

  /// Resolve cache:// resource
  Future<ResourceResult> _resolveCache(String key) async {
    final storage = this.storage;
    if (storage == null) return _noPart('Cache access');

    return _withHost('Cache access', 'Failed to read cache', () async {
      final request = _storageRequest('$_cachePrefix$key', write: false);
      final cached =
          await storage.contains(request) ? await storage.get(request) : null;

      if (cached is! String) {
        return ResourceResult.error('Cache key not found: $key',
            errorCode: HostErrorCodes.notFound);
      }

      // Size limit check: cache entries capped at 5MB
      if (cached.length > ResourceSizeLimits.cacheMaxBytes) {
        return ResourceResult.error(
          'Cache entry exceeds size limit '
          '(${cached.length} bytes > ${ResourceSizeLimits.cacheMaxBytes} bytes): '
          '$key',
          errorCode: _tooLarge,
        );
      }

      return ResourceResult.success(
        content: cached,
        path: key,
        type: 'cache',
      );
    });
  }

  /// Resolve asset:// resource
  Future<ResourceResult> _resolveAsset(String assetPath) async {
    try {
      // Assets are bundled with the app and loaded via rootBundle
      final data = await rootBundle.load('assets/$assetPath');
      return _decoded(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          assetPath,
          path: assetPath,
          type: 'asset');
    } catch (e) {
      return ResourceResult.error('Failed to load asset: $e',
          errorCode: HostErrorCodes.notFound);
    }
  }

  /// [bytes] as the content of a resource named [name]: base64 for a type
  /// known to be binary, text for a type known to be text. A name whose
  /// extension says neither is text where its bytes are, and base64 where
  /// they are not. One with no extension is text.
  static ResourceResult _decoded(List<int> bytes, String name,
      {required String path, required String type}) {
    final extension = p.extension(name).replaceFirst('.', '');
    final known = ResourceContentType.fromExtension(extension);
    final unnamed = known.mimeType == 'application/octet-stream';

    ResourceResult asBase64() => ResourceResult.success(
          content: base64Encode(bytes),
          path: path,
          type: type,
          mimeType: known.mimeType,
          encoding: 'base64',
        );

    if (known.isBinary && !unnamed) return asBase64();
    try {
      return ResourceResult.success(
        content: utf8.decode(bytes),
        path: path,
        type: type,
        mimeType: unnamed ? null : known.mimeType,
      );
    } on FormatException {
      if (extension.isEmpty || !unnamed) rethrow;
      return asBase64();
    }
  }

  /// Write to a client resource
  Future<ResourceResult> write(String uri, String content) async {
    if (!uri.startsWith('client://')) {
      return ResourceResult.error('Invalid client resource URI: $uri');
    }

    final parsed = ClientResourceSchemes.parse(uri);
    if (parsed == null) {
      // `parse` refuses for exactly two reasons, and they are not the same
      // problem: a malformed URI is the author's typo, a traversal segment is
      // the security rule. Reporting both as "failed to parse" sent
      // an author looking for a syntax error in a URI that had none.
      return ResourceResult.error(
        PathValidator.hasTraversalAttempt(uri)
            ? 'Path traversal not allowed: $uri'
            : 'Failed to parse URI: $uri',
        errorCode: _invalidPath,
      );
    }

    switch (parsed.scheme) {
      case 'file':
        return _reference(() => _writeFile(parsed.path, content));
      case 'workspace':
        return _reference(() => _writeWorkspace(parsed.path, content));
      case 'temp':
        return _reference(() => _writeTemp(parsed.path, content),
            scratch: true);
      case 'cache':
        return _writeCache(parsed.path, content);
      default:
        return ResourceResult.error('Unknown scheme: ${parsed.scheme}');
    }
  }

  Future<void> _writeText(FilePort files, String path, String content) {
    final bytes = Uint8List.fromList(utf8.encode(content));
    return files.write(
        _fileRequest(path, write: true, bytes: bytes.length), bytes);
  }

  /// Write to file:// resource
  Future<ResourceResult> _writeFile(String path, String content) async {
    final files = this.files;
    if (files == null) return _noPart('File write');

    return _withHost('File write', 'Failed to write file', () async {
      // See `_resolveFile`: `parse` already refused any `..` in this string.
      await _writeText(files, PathValidator.normalize(path), content);
      return ResourceResult.success(
        content: content,
        path: path,
        type: 'file',
      );
    });
  }

  /// Write to workspace:// resource
  Future<ResourceResult> _writeWorkspace(
      String relativePath, String content) async {
    final files = this.files;
    if (files == null) return _noPart('Workspace write');

    if (workingDirectory == null) {
      return ResourceResult.error('Working directory not set',
          errorCode: HostErrorCodes.unsupported);
    }

    return _withHost('Workspace write', 'Failed to write workspace file',
        () async {
      // See `_resolveFile`: `parse` already refused any `..` in this string.
      final sanitizedRelative = PathValidator.normalize(relativePath);
      final fullPath = p.join(workingDirectory!, sanitizedRelative);

      // Security: ensure resolved path stays within workspace
      final normalizedPath = p.normalize(fullPath);
      final normalizedWorkspace = p.normalize(workingDirectory!);

      if (!p.equals(normalizedWorkspace, normalizedPath) &&
          !p.isWithin(normalizedWorkspace, normalizedPath)) {
        return ResourceResult.error('Path traversal not allowed',
            errorCode: _invalidPath);
      }

      if (await _leadsOut(files, workingDirectory!, fullPath,
          utf8.encode(content).length)) {
        return ResourceResult.error(
          'Symlink target escapes workspace directory',
          errorCode: _invalidPath,
        );
      }
      await _writeText(files, fullPath, content);
      return ResourceResult.success(
        content: content,
        path: fullPath,
        type: 'workspace',
      );
    });
  }

  /// Write to temp:// resource
  Future<ResourceResult> _writeTemp(String name, String content) async {
    final files = this.files;
    if (files == null) return _noPart('Temp write');

    if (tempDirectory == null) {
      return ResourceResult.error('Temp directory not available',
          errorCode: HostErrorCodes.unsupported);
    }

    return _withHost('Temp write', 'Failed to write temp file', () async {
      final fullPath = _tempPath(name);

      if (await _leadsOut(
          files, tempDirectory!, fullPath, utf8.encode(content).length)) {
        return ResourceResult.error(
          'Symlink target escapes temp directory',
          errorCode: _invalidPath,
        );
      }
      await _writeText(files, fullPath, content);
      return ResourceResult.success(
        content: content,
        path: fullPath,
        type: 'temp',
      );
    });
  }

  Future<List<String>> _cacheKeys(StoragePort storage) async {
    final request = _storageRequest(_cacheIndexKey, write: false);
    if (!await storage.contains(request)) return <String>[];
    final held = await storage.get(request);
    return held is List ? held.whereType<String>().toList() : <String>[];
  }

  Future<void> _setCacheKeys(StoragePort storage, List<String> keys) =>
      storage.set(_storageRequest(_cacheIndexKey, write: true), keys);

  /// Write to cache:// resource
  Future<ResourceResult> _writeCache(String key, String content) async {
    final storage = this.storage;
    if (storage == null) return _noPart('Cache write');

    return _withHost('Cache write', 'Failed to write cache', () async {
      await storage.set(
          _storageRequest('$_cachePrefix$key', write: true), content);
      final keys = await _cacheKeys(storage);
      if (!keys.contains(key)) await _setCacheKeys(storage, [...keys, key]);

      return ResourceResult.success(
        content: content,
        path: key,
        type: 'cache',
      );
    });
  }

  /// Delete a cache entry
  Future<bool> deleteCache(String key) async {
    final storage = this.storage;
    if (storage == null) return false;
    try {
      final request = _storageRequest('$_cachePrefix$key', write: true);
      final existed = await storage.contains(request);
      await storage.remove(request);
      final keys = await _cacheKeys(storage);
      if (keys.remove(key)) await _setCacheKeys(storage, keys);
      return existed;
    } catch (_) {
      return false;
    }
  }

  /// Clear all cache entries
  Future<void> clearCache() async {
    final storage = this.storage;
    if (storage == null) return;
    try {
      for (final key in await _cacheKeys(storage)) {
        await storage.remove(_storageRequest('$_cachePrefix$key', write: true));
      }
      await storage.remove(_storageRequest(_cacheIndexKey, write: true));
    } catch (_) {
      // Nothing to report: clearing has no result to answer with.
    }
  }
}

/// Result of a resource resolution
class ResourceResult {
  /// Whether the resolution was successful
  final bool success;

  /// The content of the resource (base64-encoded if encoding == 'base64')
  final String? content;

  /// The resolved path
  final String? path;

  /// The type of resource (file, workspace, temp, cache, asset)
  final String? type;

  /// MIME type derived from file extension
  final String? mimeType;

  /// Encoding used for content: null/'utf-8' for text, 'base64' for binary
  final String? encoding;

  /// Error message if failed
  final String? error;

  /// The error code of a failed read or write, as the client actions name
  /// them (spec 08 §8.2.5) — `UNSUPPORTED` where this host has no such
  /// resource. Null when the failure carries a message only.
  final String? errorCode;

  const ResourceResult._({
    required this.success,
    this.content,
    this.path,
    this.type,
    this.mimeType,
    this.encoding,
    this.error,
    this.errorCode,
  });

  /// Create a successful result
  factory ResourceResult.success({
    required String content,
    required String path,
    required String type,
    String? mimeType,
    String? encoding,
  }) {
    return ResourceResult._(
      success: true,
      content: content,
      path: path,
      type: type,
      mimeType: mimeType,
      encoding: encoding,
    );
  }

  /// Create an error result
  factory ResourceResult.error(String message, {String? errorCode}) {
    return ResourceResult._(
      success: false,
      error: message,
      errorCode: errorCode,
    );
  }

  /// Whether this result contains binary (base64-encoded) data
  bool get isBinary => encoding == 'base64';

  /// Convert content to JSON if possible
  dynamic get jsonContent {
    if (content == null) return null;
    try {
      return jsonDecode(content!);
    } catch (_) {
      return content;
    }
  }

  @override
  String toString() {
    if (success) {
      return 'ResourceResult.success($type: $path)';
    }
    return 'ResourceResult.error($error)';
  }
}

/// Caching strategies for client resources
class ResourceCacheManager {
  final Map<String, ResolverCachedEntry> _cache = {};

  /// Resolve a resource with caching strategy
  Future<ResourceResult> resolveWithCache(
    String uri,
    String strategy,
    Future<ResourceResult> Function() fetcher,
  ) async {
    // Normalize strategy name: accept both kebab-case and camelCase
    final normalizedStrategy = _normalizeStrategy(strategy);
    switch (normalizedStrategy) {
      case 'cacheFirst':
        final cached = _cache[uri];
        if (cached != null && !cached.isExpired) {
          return ResourceResult.success(
            content: cached.content,
            path: cached.path,
            type: cached.type,
          );
        }
        final result = await fetcher();
        if (result.success) _cacheResult(uri, result);
        return result;

      case 'networkFirst':
        try {
          final result = await fetcher();
          if (result.success) _cacheResult(uri, result);
          return result;
        } catch (_) {
          final cached = _cache[uri];
          if (cached != null) {
            return ResourceResult.success(
              content: cached.content,
              path: cached.path,
              type: cached.type,
            );
          }
          rethrow;
        }

      case 'staleWhileRevalidate':
        final cached = _cache[uri];
        if (cached != null) {
          // Return stale cache immediately, revalidate in background
          fetcher().then((result) {
            if (result.success) _cacheResult(uri, result);
          });
          return ResourceResult.success(
            content: cached.content,
            path: cached.path,
            type: cached.type,
          );
        }
        final result = await fetcher();
        if (result.success) _cacheResult(uri, result);
        return result;

      case 'cacheOnly':
        final cached = _cache[uri];
        if (cached != null) {
          return ResourceResult.success(
            content: cached.content,
            path: cached.path,
            type: cached.type,
          );
        }
        return ResourceResult.error('Resource not in cache: $uri');

      case 'networkOnly':
      default:
        return fetcher();
    }
  }

  void _cacheResult(String uri, ResourceResult result) {
    _cache[uri] = ResolverCachedEntry(
      content: result.content ?? '',
      path: result.path ?? '',
      type: result.type ?? '',
      cachedAt: DateTime.now(),
    );
  }

  /// Normalize cache strategy name from kebab-case to camelCase
  String _normalizeStrategy(String strategy) {
    switch (strategy) {
      case 'cache-first':
        return 'cacheFirst';
      case 'network-first':
        return 'networkFirst';
      case 'stale-while-revalidate':
        return 'staleWhileRevalidate';
      case 'cache-only':
        return 'cacheOnly';
      case 'network-only':
        return 'networkOnly';
      default:
        return strategy;
    }
  }

  /// Clear all cached resources
  void clear() => _cache.clear();

  /// Remove a specific cached resource
  void remove(String uri) => _cache.remove(uri);
}

/// A simple cached resource entry for the resolver's internal cache.
/// For the richer lifecycle-aware version, see [CachedResource] in
/// `core/client_resource_manager.dart`.
class ResolverCachedEntry {
  final String content;
  final String path;
  final String type;
  final DateTime cachedAt;
  final Duration ttl;

  ResolverCachedEntry({
    required this.content,
    required this.path,
    required this.type,
    required this.cachedAt,
    this.ttl = const Duration(minutes: 5),
  });

  bool get isExpired => DateTime.now().difference(cachedAt) > ttl;
}

/// Resource transformation pipeline
class ResourceTransformer {
  /// Apply a chain of transformations to resource data
  static dynamic applyTransforms(
    dynamic data,
    List<Map<String, dynamic>> transforms,
  ) {
    dynamic result = data;
    for (final transform in transforms) {
      final type = transform['type'] as String?;
      switch (type) {
        case 'parse':
          if (result is String) {
            final format =
                (transform['format'] as String?)?.toLowerCase() ?? 'json';
            switch (format) {
              case 'json':
                try {
                  result = jsonDecode(result);
                } catch (_) {
                  // Keep as string if not valid JSON
                }
                break;
              case 'yaml':
                // TODO: Requires 'package:yaml' — add to pubspec when available
                throw UnsupportedError(
                  'Parse format "yaml" requires the "yaml" package',
                );
              case 'csv':
                // TODO: Requires 'package:csv' — add to pubspec when available
                throw UnsupportedError(
                  'Parse format "csv" requires the "csv" package',
                );
              case 'xml':
                // TODO: Requires 'package:xml' — add to pubspec when available
                throw UnsupportedError(
                  'Parse format "xml" requires the "xml" package',
                );
              default:
                throw UnsupportedError(
                  'Unsupported parse format: "$format". '
                  'Supported formats: json, yaml, csv, xml',
                );
            }
          }
          break;
        case 'select':
          final path = transform['path'] as String?;
          if (path != null && result is Map<String, dynamic>) {
            result = _selectPath(result, path);
          }
          break;
        case 'defaults':
          final defaults = transform['value'] as Map<String, dynamic>?;
          if (defaults != null && result is Map<String, dynamic>) {
            result = {...defaults, ...result};
          }
          break;
        case 'rename':
          // Key remapping on a Map (formerly 'map' behavior)
          final mapping = transform['mapping'] as Map<String, dynamic>?;
          if (mapping != null && result is Map<String, dynamic>) {
            final mapped = <String, dynamic>{};
            for (final entry in mapping.entries) {
              mapped[entry.key] = result[entry.value] ?? entry.value;
            }
            result = mapped;
          }
          break;
        case 'map':
          // List element mapping: applies an expression to each item
          final expression = transform['expression'] as String?;
          if (expression != null && result is List) {
            result = result.map((item) {
              if (item is Map<String, dynamic>) {
                // Evaluate simple dot-path expression (e.g., "item.name")
                final path = expression.startsWith('item.')
                    ? expression.substring(5)
                    : expression;
                return _selectPath(item, path) ?? item;
              }
              return item;
            }).toList();
          }
          break;
        case 'hasKey':
          // Simple key-exists filter on a list (formerly 'filter' behavior)
          final condition = transform['condition'] as String?;
          if (condition != null && result is List) {
            result = result.where((item) {
              if (item is Map<String, dynamic>) {
                return item.containsKey(condition);
              }
              return true;
            }).toList();
          }
          break;
        case 'filter':
          // Evaluate a binding expression condition on each list item
          final condition = transform['condition'] as String?;
          if (condition != null && result is List) {
            result = result.where((item) {
              if (item is Map<String, dynamic>) {
                return _evaluateFilterCondition(item, condition);
              }
              return true;
            }).toList();
          }
          break;
        case 'sort':
          final by = transform['by'] as String?;
          final order = transform['order'] as String? ?? 'asc';
          if (by != null && result is List) {
            result = List.from(result)
              ..sort((a, b) {
                final aVal = a is Map ? a[by] : a;
                final bVal = b is Map ? b[by] : b;
                final cmp =
                    Comparable.compare(aVal as Comparable, bVal as Comparable);
                return order == 'desc' ? -cmp : cmp;
              });
          }
          break;
        case 'resize':
          // Image resize placeholder - would need image processing library
          break;
        case 'format':
          final fmt = transform['format'] as String?;
          if (fmt == 'string' && result != null) {
            result = result.toString();
          }
          break;
      }
    }
    return result;
  }

  /// Evaluate a simple filter condition against a map item.
  ///
  /// Supports expressions like:
  /// - "field == value" — equality check
  /// - "field != value" — inequality check
  /// - "field" — truthy check (non-null, non-false, non-empty)
  static bool _evaluateFilterCondition(
      Map<String, dynamic> item, String condition) {
    // Equality / inequality operators
    for (final op in ['!=', '==']) {
      final idx = condition.indexOf(op);
      if (idx > 0) {
        final field = condition.substring(0, idx).trim();
        final expected = condition.substring(idx + op.length).trim();
        final actual = _selectPath(item, field);
        final actualStr = actual?.toString() ?? '';
        if (op == '==') return actualStr == expected;
        if (op == '!=') return actualStr != expected;
      }
    }

    // Truthy check: field exists and is non-null / non-false / non-empty
    final value = _selectPath(item, condition.trim());
    if (value == null) return false;
    if (value is bool) return value;
    if (value is String) return value.isNotEmpty;
    if (value is List) return value.isNotEmpty;
    return true;
  }

  /// Select a nested value from a map using dot-notation path
  static dynamic _selectPath(Map<String, dynamic> data, String path) {
    final parts = path.split('.');
    dynamic current = data;
    for (final part in parts) {
      if (current is Map<String, dynamic>) {
        current = current[part];
      } else {
        return null;
      }
    }
    return current;
  }
}

// ResourceLifecycleState is imported from core/client_resource_manager.dart
// to avoid duplicate enum definitions.

/// Tracks a resource through its lifecycle
class ResourceEntry {
  /// Current lifecycle state
  ResourceLifecycleState state;

  /// The resource URI
  final String uri;

  /// The resolved content
  String? content;

  /// Error message if in error state
  String? error;

  /// When the resource was last loaded
  DateTime? loadedAt;

  /// Time-to-live before becoming stale
  final Duration staleDuration;

  /// Time-to-live before expiring
  final Duration expireDuration;

  ResourceEntry({
    required this.uri,
    this.state = ResourceLifecycleState.loading,
    this.staleDuration = const Duration(minutes: 5),
    this.expireDuration = const Duration(minutes: 30),
  });

  /// Update state based on age
  void updateState() {
    if (state == ResourceLifecycleState.disposed) return;
    if (state == ResourceLifecycleState.error) return;
    if (loadedAt == null) return;

    final age = DateTime.now().difference(loadedAt!);
    // Inclusive: `Duration.zero` means "already stale/expired on load", and a
    // strict `>` made that depend on whether the clock had ticked between
    // markReady and this call — the same assertion passed or failed by
    // scheduling. Non-zero durations are unaffected, since age crosses them
    // between ticks either way.
    if (age >= expireDuration) {
      state = ResourceLifecycleState.expired;
    } else if (age >= staleDuration) {
      state = ResourceLifecycleState.stale;
    }
  }

  /// Mark as successfully loaded
  void markReady(String content) {
    this.content = content;
    error = null;
    state = ResourceLifecycleState.ready;
    loadedAt = DateTime.now();
  }

  /// Mark as failed
  void markError(String error) {
    this.error = error;
    state = ResourceLifecycleState.error;
  }

  /// Mark as disposed
  void dispose() {
    state = ResourceLifecycleState.disposed;
    content = null;
    error = null;
  }
}
