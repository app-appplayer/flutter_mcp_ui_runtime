/// Permission binding resolver for MCP UI DSL v1.1
///
/// Resolves {{permissions.*}} bindings to permission status values.
/// Integrates with PermissionManager to check whether specific
/// permissions are configured and available.
library permission_binding_resolver;

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show PermissionCategories;

import '../host/host_parts.dart' show PermissionScope;
import '../models/ui_definition.dart';
import '../permissions/permission_checker.dart';
import '../renderer/render_context.dart';
import '../utils/mcp_logger.dart';
import 'binding_source.dart';

/// Resolves permission-related binding expressions
class PermissionBindingResolver implements PathSource {
  final MCPLogger _logger = MCPLogger('PermissionBindingResolver');

  /// The declaration the bare form answers from.
  PermissionsConfig? _config;

  /// Answers the status of a permission (spec 08 §8.4.5); set by the
  /// runtime to the permission manager in use.
  String? Function(String permission, PermissionScope scope)? statusSource;

  /// Set the permission checker
  void setChecker(PermissionChecker checker) {
    _config = checker.config;
  }

  /// Initialize with a permissions config
  void initialize(PermissionsConfig? config) {
    _config = config;
  }

  /// Check if a binding expression is a permissions binding
  ///
  /// Only a plain path is one: `{{permissions.file.read.status == 'granted'}}`
  /// is an expression that reads the path, and is evaluated as one.
  bool isPermissionBinding(String expression) =>
      extractPath(expression) != null;

  @override
  bool owns(BindingPath path, RenderContext context) => handles(path.name);

  @override
  Object? read(BindingPath path, RenderContext context) =>
      _resolvePermission(path.name, context.documentScope.permission);

  /// Whether [path] — what follows `permissions.` — names a permission. A
  /// document's own state under `permissions` (`permissions.canEdit`) is
  /// not one, and is read as state.
  bool handles(String path) {
    final name = path.endsWith('.status')
        ? path.substring(0, path.length - '.status'.length)
        : path;
    return PermissionCategories.all.contains(_canonical[name] ?? name);
  }

  /// Extract the permission path from an expression
  String? extractPath(String expression) {
    final path = BindingPath.ofBinding(expression, 'permissions')?.name;
    return path != null && handles(path) ? path : null;
  }

  /// Resolve a permissions binding expression
  ///
  /// Supported patterns:
  /// - `permissions.file.read` -> whether file read permission is configured
  /// - `permissions.file.write` -> whether file write permission is configured
  /// - `permissions.network.http` -> whether HTTP permission is configured
  /// - `permissions.shell` -> whether shell execution is configured
  /// - `permissions.clipboard` -> whether clipboard access is configured
  /// - `permissions.notification` -> whether notification is configured
  /// - `permissions.systemInfo` -> whether system info access is configured
  dynamic resolve(String expression, {PermissionScope? scope}) {
    final path = extractPath(expression);
    if (path == null) return null;

    return _resolvePermission(path, scope);
  }

  /// Resolve a permission path: `<name>.status` to the permission's status
  /// (`granted`, `denied`, `pending`, `revoked`, `unavailable`), and a bare
  /// name to whether the document declares it.
  dynamic _resolvePermission(String path, PermissionScope? scope) {
    if (path.endsWith('.status')) {
      final name = path.substring(0, path.length - '.status'.length);
      return statusSource?.call(
              _canonical[name] ?? name, scope ?? PermissionScope.none) ??
          'unavailable';
    }

    final declared = scope == null ? _config : scope.declaration;
    if (declared == null) return false;
    switch (_canonical[path] ?? path) {
      case 'file.read':
        return declared.fileRead != null;
      case 'file.write':
        return declared.fileWrite != null;
      case 'network.http':
        return declared.http != null;
      case 'network.websocket':
        return declared.websocket != null;
      case 'system.exec':
        return declared.shell != null;
      case 'system.clipboard':
        return declared.clipboard == true;
      case 'system.notification':
        return declared.notification == true;
      case 'system.info':
        return declared.systemInfo == true;
      case 'system.microphone':
        return declared.microphone == true;
      default:
        _logger.warning('Unknown permission path: $path');
        return false;
    }
  }

  /// The short names a binding may use for a category.
  static const Map<String, String> _canonical = {
    'shell': 'system.exec',
    'websocket': 'network.websocket',
    'clipboard': 'system.clipboard',
    'notification': 'system.notification',
    'systemInfo': 'system.info',
    'microphone': 'system.microphone',
  };

  /// Get all supported permission binding paths
  static List<String> get supportedPaths => [
        'file.read',
        'file.write',
        'network.http',
        'shell',
        'system.exec',
        'clipboard',
        'system.clipboard',
        'notification',
        'systemInfo',
        'system.info',
        'microphone',
        'system.microphone',
      ];
}
